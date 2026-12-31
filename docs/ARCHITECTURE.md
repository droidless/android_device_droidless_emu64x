# Droidless Android 15 on Cuttlefish

`device/droidless` defines `droidless_cf_x86_64_phone-trunk_staging-userdebug`.
It inherits the Cuttlefish x86_64 board and shared vendor configuration.
The guest boots with A/B slots, AVB and logical partitions in `super`.
An orange boot state indicates an unlocked bootloader; check verity and
verification separately with `tools/droidless-devcheck.sh`.

## Product policy

`overlay_cf` supplies framework resource flags. SystemServer checks them
before starting optional services. SystemServiceRegistry checks matching
flags before registering clients, including BackgroundInstallControl.
Package inclusion is separate: removing a service does not remove its APEX.
The host customizer edits source overlays; rebuild to change the image.

SettingsProvider reads global and secure defaults at database creation.
Rebooting with existing userdata does not reapply these defaults.

## Validation

Run Cuttlefish with `kvm` and `cvdnetwork` group access. After
`sys.boot_completed=1`, settle for two minutes, unlock, open Settings,
return Home and inspect the crash buffer. Run `tools/droidless-selftest.sh`
and `tools/droidless-devcheck.sh` with `ANDROID_SERIAL` set to the guest.
See [Round 20](../real-device-sim.md#round-20) for the measured result. Round 20 rebuilt and booted with round marker 20; settled checks passed 26/26, the crash buffer had zero signatures, and the home/Settings captures are in `screenshots/droidless-round20-*.png`. Named Binder services fell 280 to 276; `system_server` total PSS fell from 226,211 to 201,256 kB. The customizer added five API-gate controls and passed 28/28 tests.

## Round 20 implementation

`frameworks/base` commits `8ab634580` and `d64142c8a` add optional Zygote preload-denylist support and default-true product gates for Bugreport, Binary Transparency, Test Harness, Serial and Print. The device overlay disables those gates for Cuttlefish. The source hook and product denylist were present in the rebuilt guest image. The current timing log exposes the 348 ms `PreloadClasses` phase; no class-count summary is emitted by this build, so skipped-class and class-count savings remain unquantified.

The device round-20 denylist was synchronized to this repository; upstream `frameworks/base/config/preloaded-classes` remains unchanged. The rebase-audit wrapper is `tools/droidless-rebase-audit.sh`.
