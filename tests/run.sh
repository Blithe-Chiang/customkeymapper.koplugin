#!/usr/bin/env sh
# SPDX-License-Identifier: MIT
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
exec "${LUA:-lua}" "${ROOT_DIR}/tests/run.lua"
