-- SPDX-License-Identifier: MIT
-- Human-readable USB/HID diagnostics for the settings menu and crash logs.

local helpers = require("lib/ckm_helpers")
local modules = require("lib/ckm_modules")
local otg = require("lib/ckm_otg")
local profile_mod = require("lib/ckm_profile")
local system = require("lib/ckm_system")

local M = {}

local function bool(value)
    return value and "yes" or "no"
end

local function add_role_paths(lines, profile)
    for _, line in ipairs(otg.report_lines(profile)) do
        lines[#lines + 1] = line
    end
    if profile and profile.otg_write_allowed then return end
    local candidates = {
        "/sys/kernel/debug/ci_hdrc.0/role",
    }
    for _, name in ipairs(system.list_dir("/sys/kernel/debug")) do
        if name:match("^ci_hdrc") then
            candidates[#candidates + 1] = "/sys/kernel/debug/" .. name .. "/role"
        end
    end
    local seen = {}
    for _, path in ipairs(candidates) do
        if not seen[path] and system.path_exists(path) then
            seen[path] = true
            lines[#lines + 1] = string.format("  %-34s %s", path,
                system.first_line(path, 128) or "?")
        end
    end
    if next(seen) == nil then
        lines[#lines + 1] = "  OTG role file                   not found"
    end
end

local function add_devices(lines, device, shared)
    local devs = helpers.list_input_devices()
    if #devs == 0 then
        lines[#lines + 1] = "  (none)"
        return
    end
    local opened = device and device.input and device.input.opened_devices or {}
    for _, dev in ipairs(devs) do
        local flags = {}
        if dev.external then flags[#flags + 1] = "external" end
        if dev.usb then flags[#flags + 1] = "usb" end
        if dev.bluetooth then flags[#flags + 1] = "bluetooth" end
        if dev.has_key then flags[#flags + 1] = "EV_KEY" end
        if helpers.is_button_device(dev) then flags[#flags + 1] = "candidate" end
        if shared.owned_devices and shared.owned_devices[dev.path] then
            flags[#flags + 1] = "plugin-owned"
        elseif opened[dev.path] then
            flags[#flags + 1] = "already-open"
        end
        lines[#lines + 1] = string.format("  %-28s %-10s %s",
            tostring(dev.name or "?"):sub(1, 28),
            dev.ev or "?",
            table.concat(flags, ", "))
    end
end

function M.build(shared, device)
    local profile = shared.profile or profile_mod.detect(device)
    local lines = {
        "CustomKeyMapper diagnostics",
        "",
        "Plugin",
        "  device model                    " .. tostring(profile.device_model or "unknown"),
        "  kernel                          " .. tostring(profile.kernel or "unknown"),
        "  profile                         " .. tostring(profile.generation or "unknown"),
        "  codename hint                   " .. tostring(profile.codename or "unknown"),
        "  confidence                      " .. tostring(profile.confidence or "unknown"),
        "  build                           " .. tostring(profile.build or "unknown"),
        "  OTG strategy                    " .. tostring(profile.otg or "unknown"),
        "  kernel otg_switch               " .. bool(profile.has_otg_switch),
        "",
        "Kernel HID",
    }
    for _, line in ipairs(modules.report_lines(profile)) do
        lines[#lines + 1] = line
    end
    lines[#lines + 1] = "  HID ready                      " .. bool(shared.hid_loaded)

    lines[#lines + 1] = ""
    lines[#lines + 1] = "USB OTG"
    add_role_paths(lines, profile)

    lines[#lines + 1] = ""
    lines[#lines + 1] = "Input devices"
    add_devices(lines, device, shared)

    lines[#lines + 1] = ""
    lines[#lines + 1] = "Hotplug"
    lines[#lines + 1] = "  configured path                 "
        .. tostring(shared.cfg and shared.cfg.device or "?")
    lines[#lines + 1] = "  polling active                  " .. bool(shared.poll_active)
    lines[#lines + 1] = "  host-mode setting               " .. bool(shared.otg_enabled)
    lines[#lines + 1] = "  scans this session              " .. tostring(shared.scan_count or 0)
    lines[#lines + 1] = "  plugin-owned devices            "
        .. tostring(shared.owned_count or 0)
    lines[#lines + 1] = "  fallback interval               "
        .. tostring(shared.fallback_interval or "?") .. "s"
    lines[#lines + 1] = "  USB device attached             " .. bool(shared.usb_attached)
    if shared.last_scan then
        lines[#lines + 1] = "  last scan                       " .. os.date("%Y-%m-%d %H:%M:%S", shared.last_scan)
    end
    if shared.usb_hint then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "USB hint"
        lines[#lines + 1] = "  " .. tostring(shared.usb_hint)
    end
    if shared.last_error then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "Last error"
        lines[#lines + 1] = "  " .. tostring(shared.last_error)
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Mapping note"
    lines[#lines + 1] = "  KOReader exposes only the key code to the adjust hook; mappings are"
    lines[#lines + 1] = "  global, not separate per physical USB device."
    return table.concat(lines, "\n")
end

return M
