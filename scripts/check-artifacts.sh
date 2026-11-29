#!/usr/bin/env bash
# Validate the pure-Lua plugin and its optional kernel-module packs.
#
#   * every Lua source parses with luac
#   * every lib/modules/<profile>/SHA256SUMS matches its .ko files
#   * no native .so helper has crept back into the plugin
#   * all runtime modules required by the release exist
#
# Usage: scripts/check-artifacts.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly SCRIPT_DIR PLUGIN_DIR

ok() { echo "ok: $*"; }
fail() { echo "error: $*" >&2; exit 1; }

if command -v shasum >/dev/null 2>&1; then
    SHA256=(shasum -a 256)
elif command -v sha256sum >/dev/null 2>&1; then
    SHA256=(sha256sum)
else
    fail "shasum or sha256sum is required"
fi
readonly SHA256

LUAC="${LUAC:-$(command -v luac 2>/dev/null || true)}"
[[ -n "${LUAC}" ]] || fail "luac is required to validate Lua sources"

runtime_files=(
    "main.lua"
    "keymap.lua"
    "keynames.lua"
    "koreader_actions.lua"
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
)
for path in "${runtime_files[@]}"; do
    [[ -f "${PLUGIN_DIR}/${path}" ]] || fail "missing runtime file: ${path}"
done

lua_count=0
while IFS= read -r file; do
    "${LUAC}" -p "${file}" || fail "Lua syntax error: ${file#"${PLUGIN_DIR}"/}"
    lua_count=$((lua_count + 1))
done < <(find "${PLUGIN_DIR}" -type f -name '*.lua' \
    ! -path "${PLUGIN_DIR}/.git/*" \
    ! -path "${PLUGIN_DIR}/dist/*" \
    ! -path "${PLUGIN_DIR}/librime_koreader/*" | LC_ALL=C sort)
ok "parsed ${lua_count} Lua source file(s)"

module_manifests=0
while IFS= read -r checksums; do
    module_dir="$(dirname "${checksums}")"
    [[ -f "${module_dir}/manifest.lua" ]] || fail "missing module manifest: ${module_dir}"
    (cd "${module_dir}" && "${SHA256[@]}" -c SHA256SUMS >/dev/null) \
        || fail "module checksum mismatch: ${module_dir}"
    module_manifests=$((module_manifests + 1))
done < <(find "${PLUGIN_DIR}/lib/modules" -type f -name SHA256SUMS | LC_ALL=C sort)
(( module_manifests > 0 )) || fail "no kernel-module profiles found"
ok "verified ${module_manifests} kernel-module profile(s)"

if find "${PLUGIN_DIR}/lib" -type f -name '*.so' | grep -q .; then
    fail "lib/*.so is no longer allowed; the module manager is pure Lua"
fi
ok "no native helper in lib/"

"${LUAC}" -p "${PLUGIN_DIR}/lib/modules/3.0.35-lab126/manifest.lua"

LUA="${LUA:-$(command -v lua 2>/dev/null || true)}"
if [[ -n "${LUA}" ]]; then
    "${LUA}" "${PLUGIN_DIR}/tests/run.lua"
else
    echo "skip: lua interpreter not found; runtime tests were not executed"
fi
ok "artifacts verified"
