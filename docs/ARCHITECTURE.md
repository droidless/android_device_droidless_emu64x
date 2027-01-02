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

## Round 21

Cuttlefish booted with `ro.droidless.round=21`, SELinux enforcing, 271 Binder
services and zero `FATAL EXCEPTION` entries. `droidless-devcheck.sh` exited 0.
The idle sample had 185 `system_server` threads. After opening [Settings](../screenshots/droidless-round21-settings.png)
and returning [Home](../screenshots/droidless-round21-home.png), the count was 196.

| Home sample (KiB) | Round 20 | Round 21 |
| --- | ---: | ---: |
| `system_server` Java / native heap PSS | 27,296 / 26,940 | 19,820 / 26,572 |
| `system_server` total PSS / RSS | 229,494 / 408,952 | 220,734 / 400,428 |
| `zygote64` / `zygote` RSS | 182,580 / 174,224 | 182,440 / 173,628 |

The product disables AmbientContext and the default notification assistant.
`com.android.se`, `com.android.statementservice`, `android.ext.services`, sample
GNSS and Secure Element HALs, camera provider and `media.metrics` were absent
at Home. The audio HALs stayed up with `audioserver`.

`tools/droidless-rebase-audit.sh`: 14/14 AOSP projects clean on `droidless-15`
above `aosp/android15-release` (`AUDIT_STATUS=clean`, exit 0).
Self-test: 27/28. The 15 denylist prefixes match 212 source entries, but the
retained log did not verify skips for both Zygote PIDs. Round 22 will check
SELinux and log retention; the cause is unconfirmed.

## Round 23

Cuttlefish booted with `ro.droidless.round=23`, SELinux enforcing, 261 Binder
services, zero `FATAL EXCEPTION` entries and `droidless-devcheck.sh` exit 0.
[Settings](../screenshots/droidless-round23-settings.png) and
[Home](../screenshots/droidless-round23-home.png) were captured from the live
guest. The Round-23 framework commit null-guards `DreamManagerInternal`
callers, keeps the `DreamManager` client registered with an `IDreamManager`
no-op stub, and gates Tier-5 optional services behind
`config_droidless_enable_*`. The Cuttlefish overlay keeps `dreams`,
`credential`, `app_search`, `location_time_zone_manager` and `graphicsstats`
off; `autofill`, `app_hibernation`, `biometric`, `fingerprint`, `face` and
`auth` stay on because their framework consumers require non-null managers.

| Home sample (KiB) | Round 21 | Round 23 |
| --- | ---: | ---: |
| `system_server` Java / native heap PSS | 19,820 / 26,572 | 26,320 / 26,880 |
| `system_server` total PSS / RSS | 220,734 / 400,428 | 217,006 / 403,340 |
| `zygote64` PSS / RSS | — | 32,871 / 183,312 |
| `zygote` PSS / RSS | — | 78,185 / 174,500 |

Self-test: 28/28 passed (`AUDIT_STATUS=clean`, 14/14 AOSP projects clean,
`zygote64=530 zygote=531 skipped=443 each`, 0 SELinux denials). Idle sample:
370 tasks, loadavg1 0.40, `system_server` 187 threads.

## Round 24

Cuttlefish booted with `ro.droidless.round=24`, SELinux enforcing, 249–250
Binder services, zero `FATAL EXCEPTION` entries, `droidless-devcheck.sh`
exit 0 and `droidless-selftest.sh` 28/28. [Settings](../screenshots/droidless-round24-settings.png)
and [Home](../screenshots/droidless-round24-home.png) were captured from the
live guest. The Round-24 framework commits register `SliceManager`
unconditionally, null-guard slice arrays and the keyguard slice provider, and
return a non-null `VirtualDeviceManager` fallback for the SystemUI Dagger
provider. The Cuttlefish overlay keeps `slice`,
`virtualdevice`, `app_integrity`, `connmetrics`, `dropbox`, `textclassification`,
`textservices`, `soundtrigger`, `people` and `system_update` off. The preload
policy is trimmed to 31 matching prefixes (506 skipped classes per Zygote).

## Round 25

The rebuilt image booted with `ro.droidless.round=25`, `sys.boot_completed=1`, SELinux enforcing and 234 Binder services. The crash buffer contained zero `FATAL EXCEPTION` entries. The fresh-guest self-test passed 28/28, `droidless-devcheck.sh` exited 0, and the 14-project AOSP rebase audit reported `AUDIT_STATUS=clean`. It measured 364 tasks, load average 0.24, and preload evidence of 531 `zygote64` and 532 `zygote` entries, with 541 skipped classes per Zygote. A settled sample measured 165 `system_server` threads, 189,981 KiB PSS, 357,768 KiB RSS and zero swap.

Fresh live captures: [Home](../screenshots/droidless-round25-home.png) and [Settings](../screenshots/droidless-round25-settings.png). Settings initially exited because the guest was not provisioned; setting `device_provisioned=1` and `user_setup_complete=1` allowed the Settings homepage to remain foreground for capture.

The framework changes null-guard disabled biometric service results and callbacks. Device changes remove denied init tunable writes and add `android.media.MediaRouter` to the preload denylist. The self-test essential-app list omits intentionally removed Contacts and DocumentsUI while retaining ContactsProvider; both omitted packages are absent from the guest.

The cached ARCHITECTURE.md round-25 notes also mention a failed zram scheduler write; the rebuild task re-verified that this denial is not present in the fresh Round 26 artifact. The self-test's SELinux gate now reads the current Cuttlefish kernel log and fails on any `avc: denied` or audit-loss marker, so a PASS means zero denials.

Round 26 evidence: `logs/round27-95b2e07b-4843-4b0a-8ad7-ed118d605092`
(probe runs) and the clean final guest `logs/round27-734bb163-2626-4f21-9ec9-14d09812840c`.

## Round 27

The rebuilt image booted with `ro.droidless.round=27`, `sys.boot_completed=1`
and SELinux enforcing. The fresh-guest service census used
`ServiceManager.listServices()` (tools/list_cf_binders.py, no shell calls to
restricted HALs) and measured 217 live Binder services at a settled sample,
below the 230 baseline. The crash buffer reported zero `FATAL EXCEPTION`
entries both early and settled. Fresh-guest self-test passed [28/28](../screenshots/droidless-round27-home.png), `droidless-devcheck.sh` exited 0, and the 14-project AOSP rebase
audit reported `AUDIT_STATUS=clean`. Preload evidence logged 600 skipped
classes per Zygote (525 and 526). A settled sample measured 371 tasks, load
average 0.13, 171 `system_server` threads, 199,044 KiB total PSS and 371,572 KiB
RSS. Both Ethernet interfaces stayed `eth0`/`eth1` (no `buried_eth0` rename).

Round 27 framework source commits (mirror `repos/android_frameworks_base`
kept file-for-file identical) add the `config_droidless_disallow_cleartext_by_default`
NetworkSecurityConfig policy, Tier-9 SystemServer gates and AIDL `.Default()`
client stubs. Every new `config_droidless_*` bool is declared in both
`core/res/res/values/config.xml` and `core/res/res/values/symbols.xml` (80
names), and the SystemUI `FrameworkServicesModule.java` audit retained the
primary `Vibrator` and `WifiManager` services. Cleartext policy probes installed
by `adb install --no-incremental --no-streaming` (push, not incremental
sockets) passed their expected cleartext/service gate masks with zero
additional kernel AVC or audit-loss markers. The device product keeps the
app-integrity service active so package verification completes, and API flags
match the Customizer catalog (79/79). The customizer test suite passed 33/33
and the API serves 192 features.

Device commits: tools/list_cf_binders.py + tools/test_cf_binders.py (name-only
census), check_cf_policy.py push-install fix, `ro.vendor.disable_rename_eth0=true`
and Android app-integrity opt-out. The Round 27 device revision is pinned in
`android_manifest`, and verified remote SHA matches are recorded in the
Round-27 evidence dir.


The first build failed at 21:56:05 UTC (`BUILD_EXIT=1`). SystemServer referenced three booleans missing from `core/res/res/values/symbols.xml`. Framework commit `98163e1c6` exports them. All 64 gate names match across the base resources, Java symbols and Cuttlefish overlay. Network Score, CrossProfileApps and Logcat default to enabled in the framework and disabled in this product. The product also selects the private tracefs policy and changes the lock-screen notification privacy default.

The first Round 26 boot reached Home with SELinux enforcing. Two init denials remained: `write` opens each existing tracefs event `enable` node with `O_CREAT`, which also checks `add_name` on its parent. The Cuttlefish rule now permits that operation only for init on the BootReceiver and Wi-Fi tracing directories. No audit suppression or shell-to-HAL permissions were added.

The original binary check mistook a denied `stat` for absence. A readable `/system/bin` inventory exposed `tcpdump`, pulled in by `shell_and_utilities_system` after the product denylist was applied. The product now selects the other 17 utilities directly. The self-test requires a readable inventory and a known entry before checking all ten exclusions.

The fourth Round 26 boot (invocation `ebbe6b38d51b4b9281446d790a38fcc0`, `BUILD_EXIT=0`) was re-verified: Round 26, no `system/bin/tcpdump`, tracefs policy scoped as described, and a clean run of the image verifier. A fresh boot recorded `sys.boot_completed=1`, bootanim stopped, Enforcing, 378 tasks and load 0.12. The hardened gate (28/28) passed with zero AVC denials and zero audit-loss markers in the captured `kernel-after-selftest-fresh.log`. Live Home and Settings screenshots are captured alongside this evidence. Device commits `d3caafb0` (tracefs policy) and `d745494b` (tcpdump/selftest) were pushed, and commit `98163e1c6` is pinned in `android_manifest`.


