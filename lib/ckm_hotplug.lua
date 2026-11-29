-- SPDX-License-Identifier: MIT
-- Kindle USB HID support and input hotplug for customkeymapper.
--
-- KOReader opens input devices only during startup, and its default Kindle
-- scan mask omits INPUT_KEYBOARD. This module installs the matching HID
-- modules (when the kernel needs them), opens button-like external devices,
-- and keeps the set in sync after plug/unplug or suspend/resume.
--
-- Hotplug policy:
--   * EvdevInputInsert/Remove is the fast path.
--   * /proc/bus/input/devices is a fallback, not a 2-second busy loop.
--   * A short fast-scan window follows boot/insert/resume; afterwards polling
--     backs off to 10s with a device and 30s while idle.
--   * Suspend stops all scheduled work; resume starts a fresh generation.

local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local helpers = require("lib/ckm_helpers")
local modules = require("lib/ckm_modules")
local otg = require("lib/ckm_otg")
local profile_mod = require("lib/ckm_profile")
local usb = require("lib/ckm_usb")

local M = {}
local shared

local FAST_WINDOW_SECONDS = 30
local FAST_INTERVAL = 1
local ACTIVE_INTERVAL = 4
local IDLE_INTERVAL = 15
local OTG_SETTING = "custom_key_mapper_otg_host"

local state = {
    generation = 0,
    timer = nil,
    suspended = false,
    scanning = false,
    fast_until = 0,
    plugin_path = nil,
    usb_sig = nil,
    last_usb_reset = 0,
}

local function now()
    return os.time()
end

local function is_kindle()
    return Device:isKindle() and Device.input ~= nil
end

local function device_exists(path)
    if not path or path == "" then return false end
    local ok, mode = pcall(lfs.attributes, path, "mode")
    return ok and mode ~= nil
end

-- devtmpfs allocates a fresh inode when the kernel destroys and recreates an
-- event node. That makes the inode the cheapest way to notice a replug that
-- reused the same /dev/input/eventN path between two polls: the path and
-- character-device number stay identical, but the fd we cache points at the
-- old, dead node.
local function node_inode(path)
    local ok, ino = pcall(lfs.attributes, path, "ino")
    if ok and type(ino) == "number" then return ino end
    return nil
end

local function update_owned_count()
    local count = 0
    for _, rec in pairs(shared.owned_devices or {}) do
        if rec and rec.owned then count = count + 1 end
    end
    shared.owned_count = count
end

-- Close whatever fd KOReader holds for `path` and drop the bookkeeping.
--
-- Always go through Device.input:close(): on the native backend that both
-- closes the fd and clears Input.opened_devices. Clearing the Lua table alone
-- (which v2.1.1 did) leaks the fd and leaves the kernel node open, so the next
-- open() duplicates it and the stale copy keeps a dead device "alive".
local function close_path(path, reason)
    -- KOReader also tracks pseudo-devices in opened_devices; the Kindle
    -- "fake_events" pipe (power/suspend events) is one of them. It is not an
    -- evdev node and closing it silently breaks suspend/resume and the
    -- screensaver for the rest of the session.
    if type(path) ~= "string" or not path:match("^/dev/input/") then
        shared.owned_devices[path] = nil
        update_owned_count()
        logger.dbg("[CKM] not closing non-evdev entry", path,
            reason and ("(" .. reason .. ")") or "")
        return false
    end
    local opened = Device.input.opened_devices or {}
    if opened[path] ~= nil then
        local ok, err = pcall(Device.input.close, Device.input, path)
        if not ok then
            logger.warn("[CKM] close failed for", path, "-", tostring(err))
        end
        -- FFI backends return early without touching this cache. If the node is
        -- gone there is nothing left to protect, so clear it either way.
        if not device_exists(path) and opened[path] ~= nil then
            opened[path] = nil
        end
    end
    shared.owned_devices[path] = nil
    update_owned_count()
    logger.dbg("[CKM] closed input device", path, reason and ("(" .. reason .. ")") or "")
    return true
end

local function open_device(path, name)
    if not path or path == "" then return false end
    -- A node that keeps failing (e.g. a HID interface the kernel refused to
    -- bind, or a permissions problem) must not spam the log every poll.
    local last_fail = shared.open_failures and shared.open_failures[path]
    if last_fail and now() - last_fail < 5 then return false end
    local opened = Device.input.opened_devices or {}
    if opened[path] ~= nil then
        return false -- KOReader or another plugin already owns this node.
    end
    local ok, fd = pcall(Device.input.open, Device.input, path, name or "customkeymapper")
    if not ok or not fd then
        -- The kernel creates the devtmpfs node a beat after usbhid registers the
        -- device. That transient ENOENT must not trigger the retry throttle:
        -- on a replug it is the difference between keys working in ~1s or ~8s.
        local reason = tostring(fd)
        local not_ready = reason:find("No such file", 1, true) ~= nil
            or reason:find("ENOENT", 1, true) ~= nil
        if not not_ready then
            shared.open_failures = shared.open_failures or {}
            shared.open_failures[path] = now()
        end
    end
    if not ok then
        if not (tostring(fd):find("No such file", 1, true)) then
            shared.last_error = string.format("open %s failed: %s", path, tostring(fd))
            logger.warn("[CKM]", shared.last_error)
        end
        return false
    end
    if not fd then return false end
    if shared.open_failures then shared.open_failures[path] = nil end
    -- Input:open() bypasses this cache on FFI backends. Record it ourselves so
    -- externalkeyboard's fdopen() cannot register the same node a second time.
    opened[path] = opened[path] or fd
    shared.owned_devices[path] = { ino = node_inode(path), owned = true }
    update_owned_count()
    logger.info("[CKM] opened input device", name or "", "@", path)
    return true
end

-- True when the OTG port has any USB device attached (e.g. 1-1 under sysfs).
local function usb_device_attached()
    local ok, iter, dir = pcall(lfs.dir, "/sys/bus/usb/devices")
    if not ok or not iter then return false end
    for name in iter, dir do
        if name:match("^%d+%-%d+$") then return true end
    end
    return false
end

-- Count USB interfaces and how many got a driver. A device that enumerates but
-- leaves an interface unbound (probe error -71/-110) is a cable/contact or
-- firmware problem, not something the input layer can fix. Surfacing the count
-- turns "keys stopped working" into an actionable message.
local function usb_interface_gap()
    local dir = "/sys/bus/usb/devices"
    local ok, iter, handle = pcall(lfs.dir, dir)
    if not ok or not iter then return nil end
    local total, bound = 0, 0
    for name in iter, handle do
        -- Skip root-hub interfaces (1-0:1.0, 2-0:1.0); only external devices
        -- are interesting here.
        if name:match("^%d+%-%d+:%d+%.%d+$") and not name:match("^%d+%-0:") then
            total = total + 1
            local ok2, mode = pcall(lfs.attributes, dir .. "/" .. name .. "/driver", "mode")
            if ok2 and mode ~= nil then bound = bound + 1 end
        end
    end
    if total > 0 and bound < total then
        return string.format(
            "%d of %d USB interface(s) have no driver; check the OTG cable/contact or try another adapter",
            total - bound, total)
    end
    return nil
end

local function ensure_modules(force)
    if not shared.profile then return false end
    local ok, err = modules.ensure(shared.profile, { force = force == true })
    shared.hid_loaded = ok == true
    if not ok and err then
        shared.last_error = tostring(err)
        logger.warn("[CKM]", shared.last_error)
    end
    return ok
end

local function scan_now()
    if not is_kindle() then return 0, 0 end
    if state.scanning then
        return shared.last_scan_opened or 0, shared.present_button_count or 0
    end
    state.scanning = true
    local opened_count = 0

    local ok, err = pcall(function()
        if not shared.hid_loaded and modules.retry_allowed() then
            ensure_modules(false)
        end

        local devs = helpers.list_input_devices()
        local present = {}
        local inodes = {}
        for _, dev in ipairs(devs) do
            if dev.path then
                present[dev.path] = true
                inodes[dev.path] = node_inode(dev.path)
            end
        end

        local opened = Device.input.opened_devices or {}

        -- Drop tracked devices that vanished, or that were replaced at the same
        -- path by a new kernel node (rapid replug between two polls).
        local drop = {}
        for path, rec in pairs(shared.owned_devices or {}) do
            if not present[path] then
                drop[#drop + 1] = { path, "disappeared" }
            elseif rec.ino and inodes[path] and rec.ino ~= inodes[path] then
                drop[#drop + 1] = { path, "replaced" }
            end
        end
        for _, item in ipairs(drop) do
            close_path(item[1], item[2])
        end

        -- Purge cache entries whose node is gone. This covers devices opened by
        -- KOReader or another plugin that never made it into our own table.
        local stale = {}
        for path in pairs(opened) do
            -- Only real evdev nodes belong to this sweep. "fake_events" is a
            -- pipe, and purging it disables all Kindle powerd events.
            if type(path) == "string" and path:match("^/dev/input/") and not present[path] then
                stale[#stale + 1] = path
            end
        end
        for _, path in ipairs(stale) do
            close_path(path, "stale")
        end

        local candidates = 0
        local candidate_paths = {}
        for _, dev in ipairs(devs) do
            if helpers.is_button_device(dev) then
                candidates = candidates + 1
                candidate_paths[dev.path] = true
                if open_device(dev.path, dev.name) then
                    opened_count = opened_count + 1
                elseif opened[dev.path] ~= nil and not shared.owned_devices[dev.path] then
                    -- Someone else (KOReader scan / externalkeyboard) owns it.
                    -- Remember its inode too, so a same-path replug closes the
                    -- stale copy instead of reading from a dead node forever.
                    shared.owned_devices[dev.path] = {
                        ino = inodes[dev.path],
                        owned = false,
                    }
                end
            end
        end

        local configured = shared.cfg and shared.cfg.device
        local configured_dev
        for _, dev in ipairs(devs) do
            if dev.path == configured then
                configured_dev = dev
                break
            end
        end
        -- An explicitly selected mouse-only node is still opened, but never an
        -- onboard touchscreen, power button, or other system control device.
        if configured_dev and not candidate_paths[configured]
            and configured_dev.external and configured_dev.has_key
            and not configured_dev.touch_like and not configured_dev.system_control then
            if open_device(configured, "customkeymapper") then
                opened_count = opened_count + 1
            end
        end

        -- Surface the failure mode we saw on real hardware: the USB device
        -- enumerates (sysfs entry exists) but no HID input node is created,
        -- usually a bad cable/adapter or a wedged receiver. Without this the
        -- symptom is just "keys stopped working" with nothing in the UI.
        local attached = usb_device_attached()
        local was_attached = shared.usb_attached
        shared.usb_attached = attached
        -- Once the dongle disappears, stay in the fast window long enough to
        -- catch the replug within a second instead of the idle interval.
        if was_attached and not attached then
            state.fast_until = math.max(state.fast_until or 0, now() + 120)
        end
        if attached and candidates == 0 then
            shared.no_input_polls = (shared.no_input_polls or 0) + 1
            state.fast_until = math.max(state.fast_until or 0, now() + 30)
        else
            shared.no_input_polls = 0
        end
        if (shared.no_input_polls or 0) >= 3 then
            shared.usb_hint = "USB device attached but no input node appeared; "
                .. "replug the OTG adapter or check the cable"
        else
            shared.usb_hint = nil
        end
        if attached then
            local gap = usb_interface_gap()
            if gap then shared.usb_hint = gap end
        end

        -- A receiver that was power-cycled by a replug can enumerate cleanly
        -- and still never send a report again. A device-level USB reset
        -- re-initializes it without changing its devnum or evdev node, so an
        -- fd KOReader already holds stays valid. Only the explicitly selected
        -- device is reset, and never more than once per 8 seconds.
        local cfg_path = shared.cfg and shared.cfg.device
        local event_name = cfg_path and cfg_path:match("([^/]+)$") or nil
        local sig = event_name and usb.signature(event_name) or nil
        if sig and sig ~= state.usb_sig then
            local first_sight = state.usb_sig == nil
            state.usb_sig = sig
            if not first_sight and now() - (state.last_usb_reset or 0) >= 8 then
                local ok_reset, reset_err = usb.reset(event_name)
                state.last_usb_reset = now()
                if not ok_reset then
                    logger.warn("[CKM] USB reset failed:", reset_err)
                end
            end
        end

        shared.present_button_count = candidates
        shared.device_count = #devs
        shared.last_scan = now()
        shared.scan_count = (shared.scan_count or 0) + 1
        shared.last_scan_opened = opened_count
        shared.last_scan_result = string.format("%d candidate(s), %d opened", candidates, opened_count)
    end)

    state.scanning = false
    if not ok then
        shared.last_error = "scan failed: " .. tostring(err)
        logger.warn("[CKM]", shared.last_error)
    end
    update_owned_count()
    return opened_count, shared.present_button_count or 0
end

local function cancel_timer()
    if state.timer then
        pcall(UIManager.unschedule, UIManager, state.timer)
        state.timer = nil
    end
end

local function schedule_scan(delay, fn)
    if state.suspended then return end
    local generation = state.generation
    UIManager:scheduleIn(delay, function()
        if generation ~= state.generation or state.suspended then return end
        fn()
    end)
end

local function poll_interval()
    if now() < state.fast_until then
        return FAST_INTERVAL
    end
    if (shared.present_button_count or 0) > 0 or (shared.owned_count or 0) > 0 then
        return ACTIVE_INTERVAL
    end
    return IDLE_INTERVAL
end

local schedule_poll

schedule_poll = function(delay)
    cancel_timer()
    if state.suspended or not shared.poll_active then return end
    local generation = state.generation
    local task
    task = function()
        if state.timer == task then state.timer = nil end
        if generation ~= state.generation or state.suspended then return end
        scan_now()
        local interval = poll_interval()
        shared.fallback_interval = interval
        schedule_poll(interval)
    end
    state.timer = task
    UIManager:scheduleIn(delay, task)
end

local function start_polling(delay)
    if state.suspended or not is_kindle() then return end
    shared.poll_active = true
    shared.poll_stopped = false
    schedule_poll(delay or FAST_INTERVAL)
end

local function stop_polling()
    state.generation = state.generation + 1
    cancel_timer()
    shared.poll_active = false
    shared.poll_stopped = true
end

local function wake_fast_window(seconds)
    state.fast_until = math.max(state.fast_until or 0, now() + (seconds or FAST_WINDOW_SECONDS))
    if shared.poll_active and not state.suspended then
        schedule_poll(FAST_INTERVAL)
    end
end

local function sync_profile()
    shared.profile = profile_mod.detect(Device, state.plugin_path)
    logger.info("[CKM] profile:", profile_mod.summary(shared.profile))
    return shared.profile
end

local function otg_setting_enabled()
    if not G_reader_settings then return false end
    local ok, enabled = pcall(function()
        return G_reader_settings:isTrue(OTG_SETTING)
    end)
    return ok and enabled == true
end

local function save_otg_setting(enabled)
    if not G_reader_settings then return end
    pcall(function()
        G_reader_settings:saveSetting(OTG_SETTING, enabled == true)
    end)
end

local function refresh_otg_status()
    shared.otg_state = otg.status()
end

function M:_enableOtgHost()
    if not shared.profile then sync_profile() end
    local ok, err = otg.ensure_host(shared.profile)
    refresh_otg_status()
    if ok then
        logger.info("[CKM] USB host role enabled")
        wake_fast_window(FAST_WINDOW_SECONDS)
        schedule_scan(1.5, scan_now)
        schedule_scan(3.0, scan_now)
        return true, err
    end
    shared.last_error = "USB host switch failed: " .. tostring(err)
    logger.warn("[CKM]", shared.last_error)
    return false, err
end

function M:setUsbHostEnabled(enabled)
    if not shared.profile then sync_profile() end
    enabled = enabled == true
    if enabled and not (shared.profile and shared.profile.otg_write_allowed) then
        return false, "OTG host switching is not enabled for this kernel profile"
    end

    save_otg_setting(enabled)
    shared.otg_enabled = enabled
    if enabled then
        local ok, err = self:_enableOtgHost()
        if not ok then
            shared.otg_enabled = false
            save_otg_setting(false)
        end
        return ok, err
    end

    local ok, err = otg.restore(shared.profile)
    refresh_otg_status()
    if not ok then
        shared.last_error = "USB host role restore failed: " .. tostring(err)
        logger.warn("[CKM]", shared.last_error)
    end
    return ok, err
end

function M:setupUsbHidSupport()
    if shared.hid_setup or not is_kindle() then return end
    shared.hid_setup = true
    state.plugin_path = self.path
    shared.owned_devices = shared.owned_devices or {}

    sync_profile()
    ensure_modules(false)
    shared.otg_enabled = otg_setting_enabled()
    if shared.otg_enabled then
        local ok = self:_enableOtgHost()
        if not ok then
            shared.otg_enabled = false
            save_otg_setting(false)
        end
    else
        refresh_otg_status()
    end

    wake_fast_window(FAST_WINDOW_SECONDS)
    -- externalkeyboard schedules its keyboard setup at 0.5s. Let it claim real
    -- keyboards first; this plugin then handles remotes it does not recognize.
    schedule_scan(0.90, scan_now)
    schedule_scan(1.50, scan_now)
    start_polling(1.5)
end

function M:rescanUsbDevices()
    if not is_kindle() then return 0, 0 end
    if not state.plugin_path and self and self.path then
        state.plugin_path = self.path
    end
    sync_profile()
    ensure_modules(true)
    if shared.otg_enabled then
        local ok = self:_enableOtgHost()
        if not ok then
            shared.otg_enabled = false
            save_otg_setting(false)
        end
    end
    wake_fast_window(15)
    local opened, present = scan_now()
    if not shared.poll_active and not state.suspended then
        start_polling(FAST_INTERVAL)
    end
    return opened, present
end

-- Manually re-initialize the selected USB device. Useful when the receiver
-- enumerates but stops sending reports and the user does not want to replug.
function M:resetUsbDevice()
    if not is_kindle() then return false, "not a Kindle" end
    local cfg_path = shared.cfg and shared.cfg.device
    local event_name = cfg_path and cfg_path:match("([^/]+)$")
    if not event_name then return false, "no input device selected" end
    local ok, err = usb.reset(event_name)
    if ok then
        state.last_usb_reset = now()
        shared.last_error = nil
        wake_fast_window(10)
        schedule_scan(0.6, scan_now)
    else
        shared.last_error = "USB reset failed: " .. tostring(err)
        logger.warn("[CKM]", shared.last_error)
    end
    return ok, err
end

function M:onEvdevInputInsert(path)
    if not is_kindle() then return end
    logger.dbg("[CKM] input insert", path)
    wake_fast_window(FAST_WINDOW_SECONDS)
    schedule_scan(0.75, scan_now)
    schedule_scan(1.25, scan_now)
    if not shared.poll_active and not state.suspended then
        start_polling(FAST_INTERVAL)
    end
end

function M:onEvdevInputRemove(path)
    if not is_kindle() then return end
    logger.dbg("[CKM] input remove", path)
    wake_fast_window(10)
    schedule_scan(0.25, scan_now)
    if not shared.poll_active and not state.suspended then
        start_polling(FAST_INTERVAL)
    end
end

function M:onSuspend()
    if not shared.hid_setup then return end
    if shared.otg_enabled then
        otg.restore(shared.profile)
        refresh_otg_status()
    end
    state.suspended = true
    stop_polling()
    logger.dbg("[CKM] suspend: hotplug polling stopped")
end

function M:onResume()
    if not shared.hid_setup or not is_kindle() then return end
    state.suspended = false
    if shared.otg_enabled then
        otg.ensure_host(shared.profile)
        refresh_otg_status()
    end
    wake_fast_window(FAST_WINDOW_SECONDS)
    schedule_scan(0.85, scan_now)
    schedule_scan(1.35, scan_now)
    start_polling(FAST_INTERVAL)
    logger.dbg("[CKM] resume: hotplug polling restarted")
end

function M:onExit()
    if not shared.hid_setup then return end
    state.suspended = true
    stop_polling()
    local owned = {}
    for path in pairs(shared.owned_devices or {}) do
        owned[#owned + 1] = path
    end
    for _, path in ipairs(owned) do
        close_owned(path, "exit")
    end
    if shared.otg_enabled then
        otg.restore(shared.profile)
        refresh_otg_status()
    end
end

function M.attach(plugin_class, shared_table)
    shared = shared_table
    shared.owned_devices = shared.owned_devices or {}
    for k, v in pairs(M) do
        if type(v) == "function" and k ~= "attach" then
            plugin_class[k] = v
        end
    end
end

return M
