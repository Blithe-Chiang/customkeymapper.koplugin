# Third-party notices

This repository is **not** entirely MIT-licensed. The MIT License in
[`LICENSE`](LICENSE) applies only to original files that are not otherwise
marked. The components below keep their own licenses.

## KOReader

- Project: <https://github.com/koreader/koreader>
- License: GNU Affero General Public License v3.0 or later
  ([`LICENSES/AGPL-3.0.txt`](LICENSES/AGPL-3.0.txt))
- Use: KOReader is the plugin host. CustomKeyMapper uses its public plugin,
  input-hook, menu and Dispatcher APIs without modifying KOReader source.
- Derived file: `koreader_actions.lua` is generated from KOReader's
  `frontend/dispatcher.lua` `settingsList` (entries with `category="none"`).
  It remains under AGPL-3.0-or-later and is marked with an SPDX header.

## Amazon Kindle kernel modules

- Files: `lib/modules/3.0.35-lab126/{hid,usbhid,mousedev}.ko`
- License: GPL-2.0 ([`LICENSES/GPL-2.0.txt`](LICENSES/GPL-2.0.txt)); all three
  modules report `license=GPL` in their `modinfo`.
- Provenance: stock Amazon kernel modules, redistributed by
  [llakssz/KindleLazy](https://github.com/llakssz/KindleLazy) and pinned by
  `lib/modules/3.0.35-lab126/SHA256SUMS`.
- Corresponding source: Amazon publishes the GPL source for Kindle firmware at
  <https://www.amazon.com/gp/help/customer/display.html?nodeId=200203720>.
  Community kernel trees used for reference:
  <https://github.com/katadelos/linux-3.0.35-lab126>.
- These binaries are separate works. They are not covered by the MIT License,
  and the plugin only loads them through the kernel's module interface.

## kindle-hid-passthrough

- Project: <https://github.com/zampierilucas/kindle-hid-passthrough>
- License: GPL-3.0
- Use: interaction-design reference only: "press one button, capture its key
  code, bind it to a KOReader action". No source files from this project are
  bundled.

## Linux input event names

`keynames.lua` lists Linux evdev key-code names and numbers. These are ABI
constants from the kernel uapi header `input-event-codes.h`; no kernel source
is included.

## Community references

The USB/OTG notes were informed by these public discussions:

- <https://www.mobileread.com/forums/showthread.php?t=333930>
- <https://www.mobileread.com/forums/showthread.php?t=276501>
- <https://www.mobileread.com/forums/showthread.php?t=353868>
