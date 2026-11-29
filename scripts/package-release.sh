#!/usr/bin/env bash
# Package one KOReader-installable release for every supported Kindle profile.
#
# The archive has a single top-level customkeymapper.koplugin/ directory and
# contains the plugin code, optional kernel-module packs, docs and locales.
# There is no target-specific native library anymore.
#
# Usage: scripts/package-release.sh
#
# Environment:
#   CKM_VERSION   override the version in _meta.lua
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SCRIPT_DIR ROOT_DIR

fail() { echo "error: $*" >&2; exit 1; }

for arg in "$@"; do
    case "${arg}" in
        -h|--help) sed -n '2,11p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) fail "unknown argument: ${arg}" ;;
    esac
done

if command -v sha256sum >/dev/null 2>&1; then
    SHA256=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then
    SHA256=(shasum -a 256)
else
    fail "sha256sum or shasum is required"
fi
readonly SHA256

VERSION="${CKM_VERSION:-$(sed -n 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
    "${ROOT_DIR}/_meta.lua" | head -1)}"
[[ -n "${VERSION}" ]] || fail "cannot parse version from _meta.lua"

readonly OUTPUT_DIR="${ROOT_DIR}/dist/release"
readonly ARCHIVE="${OUTPUT_DIR}/customkeymapper-v${VERSION}.tar.gz"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ckm-release.XXXXXX")"
readonly STAGE_DIR
trap 'rm -rf "${STAGE_DIR}"' EXIT

required=(
    "_meta.lua"
    "main.lua"
    "keymap.lua"
    "keynames.lua"
    "koreader_actions.lua"
    "README.md"
    "docs/multi-device-usb-support.md"
    "lib/ckm_system.lua"
    "lib/ckm_profile.lua"
    "lib/ckm_modules.lua"
    "lib/ckm_otg.lua"
    "lib/ckm_helpers.lua"
    "lib/ckm_hotplug.lua"
    "lib/ckm_diagnostics.lua"
    "lib/ckm_ui.lua"
    "lib/ckm_usb.lua"
    "lib/customkeymapper_i18n.lua"
    "lib/modules/README.md"
    "lib/modules/3.0.35-lab126/manifest.lua"
    "lib/modules/3.0.35-lab126/SHA256SUMS"
    "lib/modules/3.0.35-lab126/hid.ko"
    "lib/modules/3.0.35-lab126/usbhid.ko"
    "lib/modules/3.0.35-lab126/mousedev.ko"
    "locale/en.po"
    "locale/zh_CN.po"
)
for path in "${required[@]}"; do
    [[ -f "${ROOT_DIR}/${path}" ]] || fail "missing release file: ${path}"
done

"${SCRIPT_DIR}/check-artifacts.sh"

mkdir -p "${STAGE_DIR}/customkeymapper.koplugin" "${OUTPUT_DIR}"
tar -C "${ROOT_DIR}" \
    --exclude='./.git' --exclude='./.gitignore' --exclude='./.gitmodules' \
    --exclude='./dist' --exclude='./librime_koreader' --exclude='./scripts' \
    --exclude='./tests' \
    --exclude='./src' --exclude='./ckm.map' --exclude='./lib/ckm_h.lua' \
    --exclude='*.so' --exclude='MANIFEST.sha256' \
    --exclude='.DS_Store' --exclude='*.bak' --exclude='*.orig' \
    -cf - . \
    | tar -C "${STAGE_DIR}/customkeymapper.koplugin" -xf -

if find "${STAGE_DIR}" -type d \( -name .git -o -name librime_koreader \
        -o -name dist -o -name __pycache__ -o -name src \) | grep -q .; then
    fail "release contains a build-only or VCS directory"
fi
if find "${STAGE_DIR}" -type f \( -name '*.so' -o -name '.gitignore' \
        -o -name '.gitmodules' -o -name '.DS_Store' -o -name '*.log' \
        -o -name '*.tmp' -o -name '*.bak' -o -name '*.orig' \) | grep -q .; then
    fail "release contains native libraries, VCS metadata, or generated files"
fi

manifest_list="${STAGE_DIR}/manifest.files"
find "${STAGE_DIR}/customkeymapper.koplugin" -type f ! -name MANIFEST.sha256 \
    | sed "s|^${STAGE_DIR}/customkeymapper.koplugin/||" | LC_ALL=C sort > "${manifest_list}"
(
    cd "${STAGE_DIR}/customkeymapper.koplugin"
    while IFS= read -r file; do "${SHA256[@]}" "${file}"; done < "${manifest_list}"
) > "${STAGE_DIR}/customkeymapper.koplugin/MANIFEST.sha256"
unlink "${manifest_list}"

tar -C "${STAGE_DIR}" -czf "${ARCHIVE}" customkeymapper.koplugin
(
    cd "${OUTPUT_DIR}"
    "${SHA256[@]}" "$(basename "${ARCHIVE}")" > "$(basename "${ARCHIVE}").sha256"
)

echo "created ${ARCHIVE}"
cat "${ARCHIVE}.sha256"
echo
echo "install: unpack into /mnt/us/koreader/plugins/ (top level is customkeymapper.koplugin/)"
