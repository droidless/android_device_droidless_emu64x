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

## Round 27

Cuttlefish boot `f882ee03-d800-4cd7-aa35-4e92dce3e571` reached Round 27,
boot complete and SELinux Enforcing. Restoring the vendor `buried_eth0`
rename kept `system_server` at PID 753 across a 270-second observation
and subsequent probes. The crash buffer was empty and the kernel log
contained zero AVC denials and zero audit-loss markers. The name-only
Binder census counted 216 services after settling and 217 after probes.
Self-test passed 28/28, devcheck exited 0 and the 14-project rebase audit
reported `AUDIT_STATUS=clean`. Fresh Home and Settings screenshots are
[here](../screenshots/droidless-round27-home.png) and
[here](../screenshots/droidless-round27-settings.png). Full measurements:
[Round 27 post-soak verification](../real-device-sim.md#round-27-post-soak-verification).

Fresh live captures: [Home](../screenshots/droidless-round27-home.png) and
[Settings](../screenshots/droidless-round27-settings.png).

## Round 28 acceptance

The final image booted with Round 28, boot completed, SELinux Enforcing and the UI running. A 190-second settled soak held `system_server` at PID 755 (156 threads, 213,313 KiB PSS and 383,472 KiB RSS); task count was 381 and load 0.28. Acceptance passed 28/28, devcheck exited 0, and the name-only Binder census found 205 services. The exact boot kernel log contained zero AVC denials and audit-loss markers; the 15-project rebase audit was `AUDIT_STATUS=clean`.

All six NSC probes passed (legacy, modern, allow, deny, domains and base), and Scudo zero-on-free passed at 64, 256, 1024 and 4096 bytes. Verified sysctls: `kernel.perf_event_paranoid=3`, `kernel.kptr_restrict=2`, `kernel.dmesg_restrict=1`, `kernel.unprivileged_bpf_disabled=0`, `kernel.sysrq=0`, `net.ipv4.conf.all.rp_filter=1`, IPv4/IPv6 `accept_redirects=0`, and `net.ipv4.icmp_echo_ignore_broadcasts=1`. The Tier-10 configuration booted with 205 named Binder services. The lockscreen auto-reboot path recorded `reboot,droidless-lock-timeout`. Both Zygotes reported 653 skipped classes. Round 28 UI captures: [Home](../screenshots/droidless-round28-home.png) and [Settings app-drawer launch screen](../screenshots/droidless-round28-settings.png).

Round 27 framework source commits (mirror `repos/android_frameworks_base`
kept file-for-file identical) add the `config_droidless_disallow_cleartext_by_default`
NetworkSecurityConfig policy, Tier-9 SystemServer gates and AIDL `.Default()`
client stubs. Every new `config_droidless_*` bool is declared in both
`core/res/res/values/config.xml` and `core/res/res/values/symbols.xml` (80
names), and the SystemUI `FrameworkServicesModule.java` audit retained the
primary `Vibrator` and `WifiManager` services. Cleartext policy probes installed
by `adb install --no-incremental --no-streaming` passed expected cleartext and
service-client masks with zero AVC or audit-loss markers. The product keeps
Android's app-integrity service active so APK verification completes; API flags
match the Customizer catalog (79/79). The Customizer suite passed 33/33 and its
API serves 192 features.

The device correction removes the `ro.vendor.disable_rename_eth0` override.
Cuttlefish vendor init must rename the interface to `buried_eth0`, which the
reference RIL hardcodes for cellular networking. The corrected device revision and
framework revision are pinned in `android_manifest`.


## Round 26 build history

The first build failed at 21:56:05 UTC (`BUILD_EXIT=1`). SystemServer referenced three booleans missing from `core/res/res/values/symbols.xml`. Framework commit `98163e1c6` exports them. All 64 gate names match across the base resources, Java symbols and Cuttlefish overlay. Network Score, CrossProfileApps and Logcat default to enabled in the framework and disabled in this product. The product also selects the private tracefs policy and changes the lock-screen notification privacy default.

The first Round 26 boot reached Home with SELinux enforcing. Two init denials remained: `write` opens each existing tracefs event `enable` node with `O_CREAT`, which also checks `add_name` on its parent. The Cuttlefish rule now permits that operation only for init on the BootReceiver and Wi-Fi tracing directories. No audit suppression or shell-to-HAL permissions were added.

The original binary check mistook a denied `stat` for absence. A readable `/system/bin` inventory exposed `tcpdump`, pulled in by `shell_and_utilities_system` after the product denylist was applied. The product now selects the other 17 utilities directly. The self-test requires a readable inventory and a known entry before checking all ten exclusions.

The fourth Round 26 boot (invocation `ebbe6b38d51b4b9281446d790a38fcc0`, `BUILD_EXIT=0`) was re-verified: Round 26, no `system/bin/tcpdump`, tracefs policy scoped as described, and a clean run of the image verifier. A fresh boot recorded `sys.boot_completed=1`, bootanim stopped, Enforcing, 378 tasks and load 0.12. The hardened gate (28/28) passed with zero AVC denials and zero audit-loss markers in the captured `kernel-after-selftest-fresh.log`. Live Home and Settings screenshots are captured alongside this evidence. Device commits `d3caafb0` (tracefs policy) and `d745494b` (tcpdump/selftest) were pushed, and commit `98163e1c6` is pinned in `android_manifest`.


