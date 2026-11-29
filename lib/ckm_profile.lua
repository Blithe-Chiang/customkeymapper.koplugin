-- SPDX-License-Identifier: MIT
-- Kindle kernel/profile detection.
--
-- The plugin never guesses a device model from its marketing name. It selects
-- kernel-module packs by the exact running kernel release and degrades safely
-- when no verified pack is installed.

local system = require("lib/ckm_system")

local M = {}

local function has_module_files(dir)
    return dir and system.path_exists(dir .. "/hid.ko") and system.path_exists(dir .. "/usbhid.ko")
end

local function read_manifest(dir)
    if not dir then return nil end
    local path = dir .. "/manifest.lua"
    if not system.path_exists(path) then return nil end
    local ok, manifest = pcall(dofile, path)
    if ok and type(manifest) == "table" then return manifest end
    return nil
end

local function find_module_dir(plugin_dir, release)
    if not plugin_dir or plugin_dir == "" then return nil, nil end
    local exact = plugin_dir .. "/lib/modules/" .. release
    if has_module_files(exact) then
        local manifest = read_manifest(exact)
        if not manifest or not manifest.kernel or manifest.kernel == release then
            return exact, manifest
        end
    end
    -- Compatibility with the original flat PW3 layout. Only the matching
    -- legacy kernel may use it; never load these modules on another kernel.
    if release:match("^3%.0%.35") then
        local legacy = plugin_dir .. "/lib/modules"
        if has_module_files(legacy) then
            local manifest = read_manifest(legacy)
            if not manifest or not manifest.kernel or manifest.kernel == release then
                return legacy, manifest
            end
        end
    end
    return nil, nil
end

local function classify(release)
    if release:match("^3%.0%.35") then
        return {
            generation = "3.0.35",
            label = "Kindle 3.0.35 (legacy)",
            hid_builtin = false,
            otg = "max77696 kernel otg_switch; optional proc helper",
            otg_kind = "proc_usb_otg",
            otg_write_allowed = true,
            confidence = "verified on PW3; Oasis 1 needs hardware testing",
        }
    elseif release:match("^3%.10%.53") then
        return {
            generation = "3.10.53",
            label = "Kindle 3.10.53",
            hid_builtin = true,
            otg = "automatic OTG role via ID pin; no role write",
            otg_kind = "auto",
            otg_write_allowed = false,
            confidence = "high confidence; not tested on this host",
        }
    elseif release:match("^4%.1%.15") then
        return {
            generation = "4.1.15",
            label = "Kindle 4.1.15 (hard-float)",
            hid_builtin = true,
            otg = "Chipidea debugfs host role",
            otg_kind = "chipidea",
            otg_write_allowed = true,
            confidence = "high confidence; not tested on this host",
        }
    elseif release:match("^4%.9") or release:match("^4%.14") or release:match("^5%.") then
        return {
            generation = "mediatek",
            label = "Kindle MediaTek (experimental)",
            hid_builtin = true,
            otg = "read-only detection; USB-C host unverified",
            otg_kind = "none",
            otg_write_allowed = false,
            confidence = "experimental; do not auto-write role switches",
        }
    end
    return {
        generation = "unknown",
        label = "Unknown Kindle kernel",
        hid_builtin = false,
        otg = "not probed",
        otg_kind = "none",
        otg_write_allowed = false,
        confidence = "unsupported until a profile is contributed",
    }
end

function M.detect(device, plugin_dir)
    local release = system.kernel_release()
    local profile = classify(release)
    profile.kernel = release
    profile.kernel_version = system.kernel_version()
    profile.build = system.kindle_build()
    profile.codename = system.kindle_codename()
    profile.device_model = device and device.model or "unknown"
    profile.has_otg_switch = system.kernel_thread_present("otg_switch")
    if profile.generation == "3.0.35" and profile.has_otg_switch then
        profile.otg = "max77696 kernel otg_switch (automatic)"
    end

    local module_dir, manifest = find_module_dir(plugin_dir, release)
    profile.module_dir = module_dir
    profile.manifest = manifest
    if manifest then
        profile.module_vermagic = manifest.vermagic
        profile.module_models = manifest.models
    end
    return profile
end

function M.summary(profile)
    if not profile then return "not detected" end
    local parts = {
        profile.label or "unknown",
        profile.kernel or "unknown kernel",
    }
    if profile.module_dir then
        parts[#parts + 1] = "module pack"
    elseif profile.hid_builtin then
        parts[#parts + 1] = "built-in HID"
    end
    return table.concat(parts, " / ")
end

return M
