-- SPDX-License-Identifier: MIT
local script = arg and arg[0] or "tests/run.lua"
local root = script:gsub("[/\\]tests[/\\]run%.lua$", "")
if root == script then
    root = "."
end
package.path = root .. "/?.lua;" .. root .. "/?/init.lua;" .. package.path

local helpers = require("lib.ckm_helpers")
local system = require("lib.ckm_system")

local function check(condition, message)
    if not condition then
        error(message, 2)
    end
end

local fixture = [[
I: Bus=0003 Vendor=4e01 Product=2311 Version=0200
N: Name="TianCP LaserPen"
P: Phys=usb-fsl-ehci.0-1/input0
H: Handlers=kbd event2
B: EV=120013
B: KEY=10000 7 ff9f207a

I: Bus=0003 Vendor=4e01 Product=2311 Version=0200
N: Name="TianCP LaserPen"
P: Phys=usb-fsl-ehci.0-1/input1
H: Handlers=kbd mouse0 event3
B: EV=1f
B: KEY=4c37fff 72ff32d
B: REL=1c3

I: Bus=0005 Vendor=1234 Product=5678 Version=0001
N: Name="Bluetooth Page Turner"
P: Phys=aa:bb:cc:dd:ee:ff
H: Handlers=event5
B: EV=3
B: KEY=10000

I: Bus=0003 Vendor=1111 Product=2222 Version=0001
N: Name="USB Mouse"
H: Handlers=mouse0 event4
B: EV=17
B: KEY=70000 0 0 0 0
B: REL=1c3

I: Bus=0000 Vendor=0000 Product=0000 Version=0000
N: Name="cyttsp4_mt"
P: Phys=cyttsp4_mt.main_ttsp_core
H: Handlers=event1
B: EV=f
B: KEY=6420 0 0 0 0
B: ABS=2608000 0

I: Bus=0000 Vendor=0000 Product=0000 Version=0000
N: Name="max77696-onkey"
H: Handlers=kbd event0
B: EV=3
B: KEY=100000

I: Bus=0002 Vendor=0000 Product=0000 Version=0000
N: Name="Internal Event Device"
H: Handlers=event6
B: EV=1
]]

local devs = helpers.parse_input_devices(fixture)
check(#devs == 7, "expected 7 parsed devices, got " .. #devs)
check(devs[1].path == "/dev/input/event2", "keyboard path")
check(devs[1].usb and not devs[1].bluetooth, "USB classification")
check(helpers.is_button_device(devs[1]), "keyboard should be a candidate")
check(not helpers.is_button_device(devs[2]), "composite keyboard/mouse node must be skipped (v1 rule)")
check(devs[3].bluetooth, "Bluetooth classification")
check(helpers.is_button_device(devs[3]), "eventN-only remote should be a candidate")
check(not helpers.is_button_device(devs[4]), "mouse-only node must not be a candidate")
check(not helpers.is_button_device(devs[5]), "touchscreen must not be a candidate")
check(not helpers.is_button_device(devs[6]), "power button must not be a candidate")
check(not helpers.is_button_device(devs[7]), "device without EV_KEY must not be a candidate")

local path = os.tmpname()
local file = assert(io.open(path, "w"))
file:write("#!/bin/sh\nexit 0\n")
file:close()

assert(os.execute("chmod 0644 " .. system.shell_quote(path)) ~= nil)
check(system.is_executable(path) == false, "0644 file must not be executable")
assert(os.execute("chmod 0755 " .. system.shell_quote(path)) ~= nil)
check(system.is_executable(path) == true, "0755 file must be executable")

local dir = path .. ".d"
assert(os.execute("mkdir -p " .. system.shell_quote(dir)) ~= nil)
local named = dir .. "/ckm-test-exec"
assert(os.execute("cp " .. system.shell_quote(path) .. " " .. system.shell_quote(named)) ~= nil)
assert(os.execute("chmod 0755 " .. system.shell_quote(named)) ~= nil)
check(system.find_executable("ckm-test-exec", { dir }) == named, "find_executable must honor +x")

local non_exec = dir .. "/ckm-test-noexec"
assert(os.execute("cp " .. system.shell_quote(path) .. " " .. system.shell_quote(non_exec)) ~= nil)
assert(os.execute("chmod 0644 " .. system.shell_quote(non_exec)) ~= nil)
check(system.find_executable("ckm-test-noexec", { dir }) == nil,
    "find_executable must reject non-executable files")

os.remove(path)
os.remove(named)
os.remove(non_exec)
os.remove(dir)

print("ok: helpers and system checks")
