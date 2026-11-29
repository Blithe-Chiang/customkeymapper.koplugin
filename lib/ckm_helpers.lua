-- SPDX-License-Identifier: MIT
-- Pure helpers for customkeymapper: input-device enumeration and heuristics.
-- No KOReader state is required, so this file can be tested in isolation.

local M = {}

local function parse_hex(value)
    if not value then return nil end
    value = value:match("^%s*(.-)%s*$")
    if value == "" then return nil end
    return tonumber(value:gsub("%s+", ""), 16)
end

local function has_handler(handlers, name)
    return handlers ~= nil and handlers:find(name, 1, true) ~= nil
end

local function device_path(dev)
    return dev and dev.ev and ("/dev/input/" .. dev.ev) or nil
end

local function lower_name(dev)
    return tostring(dev and dev.name or ""):lower()
end

local function looks_like_touch_or_pen(dev)
    local name = lower_name(dev)
    local handlers = dev and dev.handlers or ""
    return name:find("touchscreen", 1, true) ~= nil
        or name:find("touch pad", 1, true) ~= nil
        or name:find("touchpad", 1, true) ~= nil
        or name:find("stylus", 1, true) ~= nil
        or name:find("wacom", 1, true) ~= nil
        or name:find("digitizer", 1, true) ~= nil
        or has_handler(handlers, "touchscreen")
end

local function looks_like_system_control(dev)
    local name = lower_name(dev)
    local controls = {
        "power button", "sleep cover", "lid switch", "hall sensor",
        "gpio-keys", "gpio button",
    }
    for _, control in ipairs(controls) do
        if name:find(control, 1, true) then return true end
    end
    return false
end

local function flush_device(devs, current)
    if not current.ev then return end
    current.path = device_path(current)
    current.usb = current.bus_num == 0x03
        or tostring(current.phys or ""):lower():find("usb", 1, true) ~= nil
    current.bluetooth = current.bus_num == 0x05
    current.external = current.usb or current.bluetooth
    current.has_key = current.ev_key == true
    current.touch_like = looks_like_touch_or_pen(current)
    current.system_control = looks_like_system_control(current)
    devs[#devs + 1] = current
end

-- Parse the text format of /proc/bus/input/devices. Exposed separately so
-- fixture data can be checked without touching the host's input devices.
function M.parse_input_devices(text)
    local devs = {}
    local current = {}
    if type(text) ~= "string" then return devs end

    local function flush()
        flush_device(devs, current)
        current = {}
    end

    for line in (text .. "\n"):gmatch("(.-)\n") do
        if line:match("^I: ") then
            flush()
            local bus = line:match("Bus=(%x+)")
            current.bus = bus
            current.bus_num = bus and tonumber(bus, 16) or nil
            current.vendor = line:match("Vendor=(%x+)")
            current.product = line:match("Product=(%x+)")
            current.version = line:match("Version=(%x+)")
        elseif line:match("^N: Name=") then
            current.name = line:match('Name="([^"]*)"') or line:match("Name=(.*)")
        elseif line:match("^P: Phys=") then
            current.phys = line:match("^P: Phys=(.*)")
        elseif line:match("^S: Sysfs=") then
            current.sysfs = line:match("^S: Sysfs=(.*)")
        elseif line:match("^H: Handlers=") then
            current.handlers = line:match("^H: Handlers=(.*)") or ""
            current.ev = current.handlers:match("(event%d+)")
        elseif line:match("^B: EV=") then
            current.ev_bits = line:match("^B: EV=(.*)")
            local ev = parse_hex(current.ev_bits)
            -- EV_KEY is bit 1 (EV_SYN is bit 0) in the EV capability bitmap.
            current.ev_key = ev ~= nil and (math.floor(ev / 2) % 2) == 1
        elseif line:match("^B: KEY=") then
            current.key_bits = line:match("^B: KEY=(.*)")
        elseif line:match("^B: REL=") then
            current.rel_bits = line:match("^B: REL=(.*)")
        elseif line:match("^B: ABS=") then
            current.abs_bits = line:match("^B: ABS=(.*)")
        elseif line == "" then
            flush()
        end
    end
    flush()
    return devs
end

function M.list_input_devices(path)
    path = path or "/proc/bus/input/devices"
    local file = io.open(path, "r")
    if not file then return {} end
    local data = file:read("*a") or ""
    file:close()
    return M.parse_input_devices(data)
end

-- A device is interesting when it can emit keys and is external. Composite HID
-- devices often expose a keyboard node (kbd handler) plus a mouse node. Keep
-- the keyboard/button node and reject a conventional mouse-only node.
function M.is_button_device(dev)
    if not dev or not dev.external or not dev.ev or not dev.has_key then return false end
    if dev.touch_like or dev.system_control then return false end

    local handlers = dev.handlers or ""
    -- A composite HID page-turner exposes a keyboard node (kbd only) plus a
    -- redundant mouse interface (kbd + mouse0). Track only the button node: the
    -- mouse interface starts a second interrupt endpoint, is the one that times
    -- out on marginal cables (-110), and adds nothing for key mapping. This is
    -- the v1 rule; a user can still select a mouse node explicitly.
    if has_handler(handlers, "mouse") then
        return false
    end
    if has_handler(handlers, "kbd") or has_handler(handlers, "sysrq") then
        return true
    end
    -- Remote controls and some HID page-turners expose only eventN (no kbd or
    -- mouse handler). They are valid EV_KEY devices and should not be missed.
    return true
end

function M.device_path(dev)
    return device_path(dev)
end

function M.describe(dev)
    if not dev then return "unknown" end
    local parts = { dev.name or dev.ev or "unknown" }
    if dev.ev then parts[#parts + 1] = "[" .. dev.ev .. "]" end
    if dev.usb then
        parts[#parts + 1] = "(USB)"
    elseif dev.bluetooth then
        parts[#parts + 1] = "(Bluetooth)"
    end
    return table.concat(parts, " ")
end

return M
