-- SPDX-License-Identifier: MIT
return {
    kernel = "3.0.35-lab126",
    vermagic = "3.0.35-lab126 preempt mod_unload ARMv7 p2v8",
    models = {
        "Kindle Paperwhite 3 (PW3)",
        "Kindle Oasis 1",
    },
    required = { "hid.ko", "usbhid.ko" },
    optional = { "mousedev.ko" },
    hid_builtin = false,
    provenance = "llakssz/KindleLazy bin/ (stock Amazon GPL modules)",
}
