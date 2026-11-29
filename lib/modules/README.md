# Kernel-module packs

Each subdirectory is one exact-kernel profile. The directory name must equal
the target's `uname -r`; the plugin only loads a pack after that exact match.

```text
lib/modules/
└── 3.0.35-lab126/
    ├── manifest.lua
    ├── SHA256SUMS
    ├── hid.ko
    ├── usbhid.ko
    └── mousedev.ko
```

`hid.ko` and `usbhid.ko` are required. `mousedev.ko` is optional: a keyboard or
page-turner without a mouse interface works without it.

The loader is now pure Lua (`lib/ckm_modules.lua`). It checks `/proc/modules`
and `/sys/module/<name>`, finds `insmod`, loads missing required modules in
dependency order, verifies they appeared, and backs off for 60 seconds after a
failure instead of retrying on every hotplug scan.

## 3.0.35-lab126 (PW3; experimental pack for Oasis 1)

| | |
| --- | --- |
| Device | Kindle PW3 |
| Kernel | `3.0.35-lab126 preempt mod_unload ARMv7 p2v8` |
| Source | [llakssz/KindleLazy](https://github.com/llakssz/KindleLazy) `bin/` on `master` |
| Also ships as | `/mnt/us/extensions/KindleLazy/bin/` on a KindleLazy install |
| Upstream | stock Amazon kernel modules (USB HID core/transport, GPL) |
| Toolchain | `Linaro GCC 4.8-2014.04 4.8.3 20140401 (prerelease)` |

The blobs are pinned by `3.0.35-lab126/SHA256SUMS`; `scripts/check-artifacts.sh`
verifies them for every release.

## License

The three `.ko` files are stock Amazon kernel modules and report
`license=GPL`; they are licensed under **GPL-2.0**, not MIT. The full text is
in [`LICENSES/GPL-2.0.txt`](../../LICENSES/GPL-2.0.txt). Amazon publishes the
corresponding GPL source at
<https://www.amazon.com/gp/help/customer/display.html?nodeId=200203720>;
the community kernel tree `katadelos/linux-3.0.35-lab126` is also a useful
reference. `manifest.lua`, `SHA256SUMS` and this README are original plugin
files and remain MIT.

## Adding another kernel profile

Do not copy this pack to a different kernel. The vermagic must match exactly.

1. On the target Kindle, record:

   ```sh
   uname -r
   cat /proc/version
   ls /lib/modules
   ls /sys/module | grep -E 'hid|usbhid|mousedev'
   ```

2. If HID is already built in (`/sys/module/hid` and `/sys/module/usbhid`
   exist), no module pack is needed. The plugin will detect it automatically.

3. Otherwise obtain `hid.ko`, `usbhid.ko` and optionally `mousedev.ko` from the
   matching firmware or a trusted project. Put them under
   `lib/modules/<exact-uname-r>/`.

4. Add `manifest.lua`:

   ```lua
   return {
       kernel = "4.x.y-lab126",
       build = "optional exact /etc/version.txt value",
       vermagic = "the exact vermagic from modinfo/strings",
       models = { "Kindle model" },
       required = { "hid.ko", "usbhid.ko" },
       optional = { "mousedev.ko" },
       hid_builtin = false,
       provenance = "source URL and license",
   }
   ```

5. Regenerate checksums and run the validator:

   ```sh
   (cd lib/modules/<exact-uname-r> && shasum -a 256 *.ko > SHA256SUMS)
   ./scripts/check-artifacts.sh
   ```

6. Test on the real device and update the compatibility report in
   `docs/multi-device-usb-support.md`. A profile is not “supported” until a
   real device has exercised plug, unplug, replug and suspend/resume.

## Why one pack cannot cover every Kindle

Kernel modules are tied to the running kernel's release, build configuration
and ABI. A 3.0.35 blob cannot load on 3.10.53 or 4.1.15, and a hard-float build
does not match a soft-float kernel. The universal release solves this by
carrying multiple exact-profile directories, not by merging binaries.
