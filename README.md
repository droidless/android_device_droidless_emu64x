# android_device_droidless_emu64x

droidless Android 15 device tree for the x86_64 Android emulator (emu64x / goldfish).

- Product: `droidless_x86_64` (lunch: `droidless_x86_64-bp2a-userdebug`)
- Static partitions (no dynamic super) for direct emulator boot
- Stripped properties, telemetry disabled, minimal package set
- fstab.ranchu included in both main and vendor ramdisk
