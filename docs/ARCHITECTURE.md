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
See [Round 19](../real-device-sim.md#round-19) for the measured result.
