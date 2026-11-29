-- SPDX-License-Identifier: MIT
-- Small, dependency-light system helpers.
--
-- This module deliberately has no KOReader UI dependencies. It is safe to
-- require from diagnostics and unit-style checks outside a running KOReader.

local M = {}

local has_lfs, lfs = pcall(require, "libs/libkoreader-lfs")
if not has_lfs then
    lfs = nil
end

function M.trim(value)
    if value == nil then return "" end
    return tostring(value):match("^%s*(.-)%s*$")
end

function M.read_file(path, max_bytes)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data
    if max_bytes and max_bytes > 0 then
        data = file:read(max_bytes)
    else
        data = file:read("*a")
    end
    file:close()
    return data
end

function M.first_line(path, max_bytes)
    local data = M.read_file(path, max_bytes or 4096)
    if not data then return nil end
    return M.trim(data:match("^([^\r\n]*)"))
end

function M.path_exists(path)
    if not path or path == "" then return false end
    if lfs then
        local ok, mode = pcall(lfs.attributes, path, "mode")
        if ok and mode then return true end
    end
    local file = io.open(path, "rb")
    if file then
        file:close()
        return true
    end
    return false
end

function M.is_dir(path)
    if not lfs or not path or path == "" then return false end
    local ok, mode = pcall(lfs.attributes, path, "mode")
    return ok and mode == "directory"
end

function M.list_dir(path)
    if not lfs or not M.is_dir(path) then return {} end
    local ok, iter, dir_obj = pcall(lfs.dir, path)
    if not ok or not iter then return {} end
    local entries = {}
    local function safe_iter()
        local ok_entry, name = pcall(iter, dir_obj)
        if not ok_entry or name == nil then return nil end
        return name
    end
    for name in safe_iter do
        if name ~= "." and name ~= ".." then
            entries[#entries + 1] = name
        end
    end
    pcall(dir_obj.close, dir_obj)
    table.sort(entries)
    return entries
end

function M.shell_quote(value)
    local text = tostring(value or "")
    return "'" .. text:gsub("'", "'\\''") .. "'"
end

function M.is_executable(path)
    if not M.path_exists(path) then return false end
    if lfs then
        local ok, permissions = pcall(lfs.attributes, path, "permissions")
        if ok and type(permissions) == "string" and permissions ~= "" then
            return permissions:find("x", 1, true) ~= nil
        end
    end
    local rc = M.run_shell("test -x " .. M.shell_quote(path))
    return rc == 0
end

function M.find_executable(name, extra_dirs)
    if not name or name == "" then return nil end
    local dirs = {
        "/sbin", "/bin", "/usr/sbin", "/usr/bin", "/usr/local/sbin", "/usr/local/bin",
    }
    for _, dir in ipairs(extra_dirs or {}) do
        dirs[#dirs + 1] = dir
    end
    for _, dir in ipairs(dirs) do
        local path = dir .. "/" .. name
        if M.is_executable(path) then return path end
    end
    return nil
end

-- Run an argv array and capture combined stdout/stderr plus the exit status.
-- Every argument is shell-quoted; callers should still only pass trusted paths.
function M.run(argv)
    if type(argv) ~= "table" or #argv == 0 then
        return -1, "empty command"
    end
    local parts = {}
    for i, arg in ipairs(argv) do
        parts[i] = M.shell_quote(arg)
    end
    return M.run_shell(table.concat(parts, " "))
end

-- Internal helper. The command is constructed by this plugin, never by the UI.
function M.run_shell(command)
    if not command or command == "" then return -1, "empty command" end
    local marker = "__CKM_STATUS__"
    local wrapped = command .. ' 2>&1; printf "\\n' .. marker .. '%d\\n" "$?"'
    local handle = io.popen(wrapped, "r")
    if not handle then return -1, "io.popen failed" end
    local output = handle:read("*a") or ""
    local ok_close, close_reason, close_code = handle:close()

    local body, rc_text = output:match("^(.-)\n?" .. marker .. "([%-%d]+)%s*$")
    local rc
    if rc_text then
        rc = tonumber(rc_text)
    elseif ok_close == true then
        rc = close_code or 0
    elseif type(ok_close) == "number" then
        rc = ok_close
    else
        rc = -1
    end

    if not body then
        body = output
        if close_reason and close_reason ~= "" then
            body = body .. (body ~= "" and "\n" or "") .. tostring(close_reason)
        end
    end
    return rc or -1, M.trim(body)
end

function M.kernel_release()
    local release = M.first_line("/proc/sys/kernel/osrelease", 256)
    if release and release ~= "" then return release end
    local rc, output = M.run({ "uname", "-r" })
    if rc == 0 and output and output ~= "" then
        return M.trim(output:match("^([^\r\n]*)"))
    end
    return "unknown"
end

function M.kernel_version()
    return M.first_line("/proc/version", 1024) or "unknown"
end

function M.kindle_build()
    return M.first_line("/etc/version.txt", 1024)
        or M.first_line("/etc/system/version.txt", 1024)
        or "unknown"
end

function M.kindle_codename()
    local build = M.first_line("/etc/version.txt", 1024) or ""
    local codename = build:match("[_-]([%a][%w]*)-%d+%s*$")
    if codename and codename ~= "" then return codename:lower() end
    local model = M.first_line("/proc/device-tree/model", 256)
    if model and model ~= "" then return model:lower():gsub("%s+", "-") end
    return nil
end

function M.kernel_thread_present(name)
    if not name or name == "" then return false end
    for _, entry in ipairs(M.list_dir("/proc")) do
        if entry:match("^%d+$") then
            local comm = M.first_line("/proc/" .. entry .. "/comm", 64)
            if comm == name then return true end
        end
    end
    return false
end

function M.now()
    return os.time()
end

return M
