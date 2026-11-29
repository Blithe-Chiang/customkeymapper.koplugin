-- SPDX-License-Identifier: MIT
-- Optional Chipidea OTG role control for Kindle profiles that expose the
-- debugfs role file. This is deliberately opt-in: writing a role changes which
-- side of the USB link is in charge and can interrupt a PC data connection.

local system = require("lib/ckm_system")

local M = {}

local state = {
    kind = nil,
    path = nil,
    previous = nil,
    changed = false,
    last_error = nil,
    debugfs_attempted = false,
    debugfs_ok = false,
}

local function read_role(path)
    local role = system.first_line(path, 64)
    if not role or role == "" then return nil end
    role = role:lower()
    if role == "device" then return "gadget" end
    if role == "host" or role == "gadget" then return role end
    return role
end

local function find_role_path()
    local candidates = {
        "/sys/kernel/debug/ci_hdrc.0/role",
        "/sys/kernel/debug/ci_hdrc.1/role",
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
            return path
        end
    end
    return nil
end

local function debugfs_mounted()
    local file = io.open("/proc/mounts", "r")
    if not file then return false end
    for line in file:lines() do
        if line:match("^%S+%s+/sys/kernel/debug%s+debugfs%s") then
            file:close()
            return true
        end
    end
    file:close()
    return false
end

local function ensure_debugfs()
    if debugfs_mounted() then
        state.debugfs_ok = true
        return true
    end
    if state.debugfs_attempted then return state.debugfs_ok end
    state.debugfs_attempted = true
    if not system.is_dir("/sys/kernel/debug") then return false end
    local mount = system.find_executable("mount")
    if not mount then return false end
    system.run({ mount, "-t", "debugfs", "none", "/sys/kernel/debug" })
    state.debugfs_ok = debugfs_mounted()
    return state.debugfs_ok
end

local function write_role(path, role)
    local file, open_error = io.open(path, "w")
    if not file then
        return false, tostring(open_error or "cannot open role file")
    end
    local ok, write_error = file:write(role)
    local close_ok, close_error = file:close()
    if not ok then
        return false, tostring(write_error or "role write failed")
    end
    if close_ok == nil then
        return false, tostring(close_error or "role close failed")
    end
    return true
end

local function probe_chipidea(profile)
    local result = {
        available = false,
        writable = false,
        kind = "chipidea",
        path = nil,
        role = nil,
        changed = state.changed,
        previous = state.previous,
        error = nil,
    }
    local path = find_role_path()
    if not path and ensure_debugfs() then
        path = find_role_path()
    end
    if not path then
        result.error = "no Chipidea role file (debugfs missing or unsupported)"
        return result
    end
    result.available = true
    result.writable = true
    result.path = path
    result.role = read_role(path)
    if not result.role then
        result.writable = false
        result.error = "role file is unreadable"
    end
    return result
end

local function read_proc_otg()
    local text = system.read_file("/proc/usb_otg", 4096)
    if not text then return nil, nil end
    local connected = tonumber(text:match("max77696_uic_is_otg_connected%(%)%s*([01])"))
    local audio = tonumber(text:match("audio_enumerated%s*([01])"))
    return connected, audio
end

local function probe_proc_usb_otg()
    local result = {
        available = false,
        writable = false,
        kind = "proc_usb_otg",
        path = "/proc/usb_otg",
        role = nil,
        connected = nil,
        changed = state.changed,
        previous = state.previous,
        error = nil,
    }
    if not system.path_exists(result.path) then
        result.error = "procfs helper not loaded (no /proc/usb_otg)"
        return result
    end
    local connected, audio = read_proc_otg()
    result.available = true
    result.writable = true
    result.connected = connected == 1
    result.role = connected == 1 and "otg-connected" or "idle"
    result.audio_enumerated = audio
    return result
end

function M.probe(profile)
    if not profile or not profile.otg_write_allowed then
        return {
            available = false,
            writable = false,
            kind = profile and profile.otg_kind or "none",
            changed = state.changed,
            previous = state.previous,
            error = "OTG switching is not enabled for this profile",
        }
    end
    if profile.otg_kind == "chipidea" then
        return probe_chipidea(profile)
    elseif profile.otg_kind == "proc_usb_otg" then
        return probe_proc_usb_otg()
    end
    return {
        available = false,
        writable = false,
        kind = tostring(profile.otg_kind or "none"),
        changed = state.changed,
        previous = state.previous,
        error = "unsupported OTG strategy: " .. tostring(profile.otg_kind or "none"),
    }
end

function M.is_host(profile)
    local probe = M.probe(profile)
    return probe.available and probe.role == "host"
end

function M.ensure_host(profile)
    local probe = M.probe(profile)
    if not probe.available then
        state.last_error = probe.error
        return false, probe.error
    end

    if probe.kind == "proc_usb_otg" then
        if not state.changed then
            state.previous = probe.role
        end
        local ok, err = write_role(probe.path, "1")
        if not ok then
            state.last_error = tostring(err)
            return false, state.last_error
        end
        state.kind = probe.kind
        state.path = probe.path
        state.changed = true
        state.last_error = nil
        return true, "requested-host"
    end

    if probe.role == "host" then
        state.kind = probe.kind
        state.path = probe.path
        return true, "already-host"
    end

    local previous = probe.role
    if previous ~= "gadget" then
        state.last_error = "unknown current OTG role: " .. tostring(previous)
        return false, state.last_error
    end

    if not state.changed then
        state.previous = previous
    end
    local ok, err = write_role(probe.path, "host")
    local after = ok and read_role(probe.path) or nil
    if not ok or after ~= "host" then
        state.last_error = tostring(err or ("role did not switch (now " .. tostring(after) .. ")"))
        -- If the write partially changed the role, make a best effort to put it back.
        if after and after ~= previous then
            write_role(probe.path, previous)
        end
        return false, state.last_error
    end

    state.path = probe.path
    state.kind = probe.kind
    state.changed = true
    state.last_error = nil
    return true, "switched-host"
end

function M.restore(profile)
    if not state.changed then return true, "unchanged" end
    if state.kind == "proc_usb_otg" then
        local path = state.path or "/proc/usb_otg"
        local ok, err = write_role(path, "0")
        if not ok then
            state.last_error = tostring(err)
            return false, state.last_error
        end
        state.changed = false
        state.previous = nil
        state.kind = nil
        state.last_error = nil
        return true, "host-disabled"
    end
    local path = state.path or find_role_path()
    local previous = state.previous
    if not path or not previous then
        state.changed = false
        state.previous = nil
        state.kind = nil
        return true, "no-role-to-restore"
    end

    local current = read_role(path)
    if current == previous then
        state.changed = false
        state.previous = nil
        state.kind = nil
        return true, "already-restored"
    end

    local ok, err = write_role(path, previous)
    local after = ok and read_role(path) or nil
    if not ok or after ~= previous then
        state.last_error = tostring(err or ("restore failed (now " .. tostring(after) .. ")"))
        return false, state.last_error
    end
    state.changed = false
    state.previous = nil
    state.kind = nil
    state.last_error = nil
    return true, "restored"
end

function M.status()
    return {
        kind = state.kind,
        path = state.path,
        previous = state.previous,
        changed = state.changed,
        last_error = state.last_error,
    }
end

function M.report_lines(profile)
    local probe = M.probe(profile)
    local lines = {}
    if not profile or not profile.otg_write_allowed then
        lines[#lines + 1] = "  switching                       disabled for this profile"
        return lines
    end
    if not probe.available then
        lines[#lines + 1] = "  switching                       unavailable"
        lines[#lines + 1] = "  strategy                        " .. tostring(profile.otg_kind or "none")
        lines[#lines + 1] = "  reason                          " .. tostring(probe.error)
        return lines
    end
    if probe.kind == "proc_usb_otg" then
        lines[#lines + 1] = "  strategy                        procfs helper"
        lines[#lines + 1] = "  control file                    " .. tostring(probe.path)
        lines[#lines + 1] = "  OTG connected                   " .. tostring(probe.connected and "yes" or "no")
        lines[#lines + 1] = "  audio_enumerated                " .. tostring(probe.audio_enumerated or "?")
        lines[#lines + 1] = "  changed by plugin               " .. (probe.changed and "yes" or "no")
        if state.last_error then
            lines[#lines + 1] = "  OTG error                       " .. tostring(state.last_error)
        end
        return lines
    end
    lines[#lines + 1] = "  strategy                        Chipidea debugfs"
    lines[#lines + 1] = "  role file                       " .. tostring(probe.path)
    lines[#lines + 1] = "  current role                    " .. tostring(probe.role)
    lines[#lines + 1] = "  changed by plugin               " .. (probe.changed and "yes" or "no")
    if probe.previous then
        lines[#lines + 1] = "  previous role                   " .. tostring(probe.previous)
    end
    if state.last_error then
        lines[#lines + 1] = "  OTG error                       " .. tostring(state.last_error)
    end
    return lines
end

return M
