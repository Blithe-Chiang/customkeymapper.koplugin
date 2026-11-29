-- SPDX-License-Identifier: MIT
-- USB HID kernel-module inspection and loading without a native helper.
--
-- Modules are loaded only from a profile directory whose kernel release
-- matches /proc/sys/kernel/osrelease. A failed attempt is cached and retried
-- after a short backoff instead of running insmod on every hotplug scan.

local system = require("lib/ckm_system")

local M = {}

local REQUIRED = { "hid", "usbhid" }
local ORDER = { "hid", "usbhid", "mousedev" }
local OPTIONAL = { mousedev = true }

local state = {
    attempts = 0,
    next_retry = 0,
    last_attempt = nil,
    last_error = nil,
    last_output = nil,
    last_dir = nil,
    last_ready = false,
}

local function normalized(name)
    return tostring(name or ""):gsub("-", "_")
end

local function loaded_modules()
    local found = {}
    local file = io.open("/proc/modules", "r")
    if not file then return found end
    for line in file:lines() do
        local name = line:match("^(%S+)")
        if name then found[normalized(name)] = true end
    end
    file:close()
    return found
end

local function inspect_modules(profile)
    local loaded = loaded_modules()
    local result = {}
    for _, name in ipairs(ORDER) do
        local is_loaded = loaded[normalized(name)] == true
        local sys_present = system.is_dir("/sys/module/" .. name)
        result[name] = {
            loaded = is_loaded,
            present = is_loaded or sys_present,
            source = is_loaded and "loaded" or (sys_present and "built-in" or nil),
        }
    end
    -- Built-in drivers do not always create /sys/module entries. The usbhid
    -- driver directory is a direct proof that the HID stack is registered.
    if profile and profile.hid_builtin and system.is_dir("/sys/bus/usb/drivers/usbhid") then
        result.hid.present = true
        result.usbhid.present = true
        if not result.hid.source then result.hid.source = "built-in" end
        if not result.usbhid.source then result.usbhid.source = "built-in" end
    end
    return result
end

local function required_present(info)
    for _, name in ipairs(REQUIRED) do
        if not info[name] or not info[name].present then return false end
    end
    return true
end

local function set_error(message, output)
    state.last_error = message
    state.last_output = output
    state.next_retry = system.now() + 60
    state.last_ready = false
end

function M.inspect(profile)
    return inspect_modules(profile)
end

function M.status()
    return {
        attempts = state.attempts,
        next_retry = state.next_retry,
        last_attempt = state.last_attempt,
        last_error = state.last_error,
        last_output = state.last_output,
        last_dir = state.last_dir,
        ready = state.last_ready,
    }
end

function M.retry_allowed()
    return system.now() >= state.next_retry
end

function M.ensure(profile, opts)
    opts = opts or {}
    local now = system.now()
    if not opts.force and now < state.next_retry then
        return state.last_ready, state.last_error
    end

    local info = inspect_modules(profile)
    if required_present(info) then
        state.last_ready = true
        state.last_error = nil
        state.last_output = nil
        state.next_retry = 0
        return true
    end

    local module_dir = profile and profile.module_dir
    if not module_dir then
        set_error(string.format(
            "HID is not present and no module pack matches kernel %s",
            profile and profile.kernel or "unknown"))
        state.next_retry = now + 300
        return false, state.last_error
    end
    if profile.manifest and profile.manifest.build
        and profile.manifest.build ~= profile.build then
        set_error(string.format(
            "module pack build mismatch: pack=%s device=%s",
            tostring(profile.manifest.build), tostring(profile.build)))
        state.next_retry = now + 300
        return false, state.last_error
    end

    local insmod = system.find_executable("insmod")
    if not insmod then
        set_error("insmod utility not found")
        return false, state.last_error
    end

    state.attempts = state.attempts + 1
    state.last_attempt = now
    state.last_dir = module_dir

    for _, name in ipairs(ORDER) do
        info = inspect_modules(profile)
        if not info[name] or not info[name].present then
            local path = module_dir .. "/" .. name .. ".ko"
            if not system.path_exists(path) then
                if not OPTIONAL[name] then
                    set_error(string.format("module file missing: %s", path))
                    return false, state.last_error
                end
            else
                local rc, output = system.run({ insmod, path })
                info = inspect_modules(profile)
                if not info[name] or not info[name].present then
                    if OPTIONAL[name] then
                        state.last_output = string.format(
                            "optional %s failed (rc=%s): %s", name, tostring(rc), output or "")
                    else
                        set_error(string.format(
                            "required module %s failed (rc=%s)", name, tostring(rc)), output)
                        return false, state.last_error
                    end
                end
            end
        end
    end

    if required_present(inspect_modules(profile)) then
        state.last_ready = true
        state.last_error = nil
        state.last_output = nil
        state.next_retry = 0
        return true
    end

    set_error("HID modules still missing after insmod")
    return false, state.last_error
end

function M.report_lines(profile)
    local info = inspect_modules(profile)
    local status = M.status()
    local lines = {}
    for _, name in ipairs(ORDER) do
        local item = info[name] or {}
        local value = item.source or "missing"
        if OPTIONAL[name] then value = value .. " (optional)" end
        lines[#lines + 1] = string.format("  %-10s %s", name, value)
    end
    if profile and profile.module_dir then
        lines[#lines + 1] = "  pack       " .. profile.module_dir
    else
        lines[#lines + 1] = "  pack       none for this kernel"
    end
    lines[#lines + 1] = string.format("  attempts   %d", status.attempts or 0)
    if status.last_error then
        lines[#lines + 1] = "  error      " .. tostring(status.last_error)
    end
    if status.last_output and status.last_output ~= "" then
        local output = tostring(status.last_output):gsub("%s+", " ")
        if #output > 300 then output = output:sub(1, 300) .. "..." end
        lines[#lines + 1] = "  insmod     " .. output
    end
    return lines
end

return M
