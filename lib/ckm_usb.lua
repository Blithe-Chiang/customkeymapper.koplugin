-- SPDX-License-Identifier: MIT
-- Device-level USB reset for HID receivers that enumerate but go silent.
--
-- A 2.4 GHz presenter dongle can end up in a state where usbhid binds its
-- interfaces and creates /dev/input/eventN, but the receiver never sends a
-- report again (typically after the OTG port was power-cycled). Unplugging
-- and replugging fixes it, but that is exactly what a "wireless page turner"
-- user should not have to do.
--
-- USBDEVFS_RESET re-initializes the device in place: the bus address and the
-- evdev node stay the same, so a descriptor KOReader already holds remains
-- valid. This is deliberately scoped to one USB device (never the hub), and
-- the caller decides when it is safe to use it.

local logger = require("logger")
local system = require("lib/ckm_system")

local M = {}

-- _IO('U', 20)
local USBDEVFS_RESET = 0x5514
local O_RDWR = 2

local ffi_ok, ffi = pcall(require, "ffi")
if ffi_ok then
    pcall(ffi.cdef, [[
        int open(const char *pathname, int flags, ...);
        int ioctl(int fd, unsigned long request, ...);
        int close(int fd);
    ]])
end

-- Return the sysfs directory of the USB device that owns /dev/input/<event>.
-- Walking the interface's input/ children is dependency-free and works on the
-- old 3.0.35 sysfs layout (no /sys/class/input/eventN/device symlink walk).
function M.find_event(event_name)
    if not event_name or event_name == "" then return nil end
    for _, name in ipairs(system.list_dir("/sys/bus/usb/devices")) do
        if name:match("^%d+%-%d+$") then
            local usb_dir = "/sys/bus/usb/devices/" .. name
            for _, iface in ipairs(system.list_dir(usb_dir)) do
                if iface:match("^%d+%-%d+:%d+%.%d+$") then
                    local input_dir = usb_dir .. "/" .. iface .. "/input"
                    if system.is_dir(input_dir) then
                        for _, input in ipairs(system.list_dir(input_dir)) do
                            if input:match("^input%d+$")
                                and system.path_exists(input_dir .. "/" .. input .. "/" .. event_name) then
                                return usb_dir
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

function M.node_path(usb_dir)
    if not usb_dir then return nil end
    local bus = tonumber(system.first_line(usb_dir .. "/busnum", 16))
    local devnum = tonumber(system.first_line(usb_dir .. "/devnum", 16))
    if not bus or not devnum then return nil end
    return string.format("/dev/bus/usb/%03d/%03d", bus, devnum)
end

-- Cheap identity for "this is a new enumeration": devnum changes on replug but
-- not on a device-level reset.
function M.signature(event_name)
    local usb_dir = M.find_event(event_name)
    if not usb_dir then return nil end
    local bus = system.first_line(usb_dir .. "/busnum", 16)
    local devnum = system.first_line(usb_dir .. "/devnum", 16)
    if not bus or not devnum then return nil end
    return usb_dir .. ":" .. system.trim(bus) .. ":" .. system.trim(devnum)
end

function M.reset(event_name)
    if not ffi_ok then
        return false, "FFI is unavailable"
    end
    local usb_dir = M.find_event(event_name)
    if not usb_dir then
        return false, "no USB device for " .. tostring(event_name)
    end
    local node = M.node_path(usb_dir)
    if not node then
        return false, "cannot resolve bus/device number"
    end

    local fd = ffi.C.open(node, O_RDWR)
    if fd < 0 then
        local err = ffi.errno()
        return false, string.format("open %s failed (errno %d)", node, err)
    end
    local rc = ffi.C.ioctl(fd, USBDEVFS_RESET, 0)
    local err = ffi.errno()
    ffi.C.close(fd)
    if rc ~= 0 then
        return false, string.format("USBDEVFS_RESET on %s failed (errno %d)", node, err)
    end
    logger.info("[CKM] USB device reset", node)
    return true, node
end

return M
