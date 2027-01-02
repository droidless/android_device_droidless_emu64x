# droidless real-device Cuttlefish — full boot-chain simulator

The old `goldfish` SDK emulator (`emu64x`) is a toy: single `qemu` ramdisk image,
no preloader, no U-Boot, no AVB, no A/B slots, no GPT, no `fastbootd`. This
target moves Droidless onto **Cuttlefish `vsoc_x86_64`** — the same real-device
virtual platform Android hardware teams use to develop and flash ROMs:
firmware-style preloader (pflash), U-Boot 2024.01 bootloader, AVB 2.0 signed
`vbmeta*`, A/B slots, GPT composite disk, `super` dynamic partitions,
`fastboot`/`fastbootd`/recovery, and a live `adb`/`screencap` loop.

## Boot chain (verified live, 2026-12-28)

The x86_64 Cuttlefish target is a real-device-style virtual platform, not a
physical phone SoC model: it has no vendor-specific silicon preloader. Its
firmware handoff is the Cuttlefish pflash/virtual-device setup into the U-Boot
ROM, then U-Boot's AVB/A/B/GPT path. The x86 firmware and U-Boot stages are
separate from Android's older MediaTek-style preloader terminology.

```
host launch_cvd (qemu_cli | crosvm vm_manager)
  └─ Cuttlefish firmware / pflash stage
       ├─ pflash.img — virtual firmware state; oemlock / gatekeeper / keymint
       ├─ uboot_env.img — U-Boot environment
       └─ persistent_vbmeta.img + factory_reset_protected.img
  └─ U-Boot 2024.01 (bootloader = prebuilt u-boot.rom, 1 MB)
       ├─ GPT composite disk (os_composite.img → GPT header/footer)
       │    partitions: boot_a/b, init_boot_a/b, vendor_boot_a/b,
       │                vbmeta_a/b, vbmeta_system_a/b,
       │                vbmeta_vendor_dlkm_a/b, vbmeta_system_dlkm_a/b,
       │                super (dynamic), misc, metadata, userdata
       │    (guest sees /dev/block/vda1..vda18, by-name symlinks in
       │     /dev/block/by-name: boot_a, init_boot_a, vendor_boot_a,
       │     vbmeta_a, super, metadata, misc, userdata, uboot_env, bootconfig, frp)
       ├─ AVB 2.0 verification (vbmeta_a chain: root, system, vendor,
       │    system_ext, product, dlkm), testkey, unlocked state
       └─ A/B slot selection → androidboot.slot_suffix=_a
  └─ Linux GKI 6.6 kernel (kernel-6.6 prebuilt + virtual-device modules,
       49 .ko: virtio_pci, vsock, ...)
       └─ init first stage: mount /dev/block/by-name/super (vda16),
            android system-as-root
       └─ init second stage: mount dm-11→/product (erofs), dm-12→/system_ext,
            dm-13→/vendor, dm-14→/vendor_dlkm, dm-16→/system_dlkm,
            dm-103→/data (f2fs), /data_mirror, storage_area
       └─ zygote64 → system_server → SurfaceFlinger → SystemUI → Launcher3
       └─ sys.boot_completed=1
```

Evidence captured in `logs/`:

- `kernel.log` — U-Boot banner, `DRAM: 6 GiB`, virtio-blk partition probe,
  AVB 2.0 banner, slot selection, GPT/dynamic-partition boot,
  `androidboot.slot_suffix=_a`.
- `logcat` — Android 15 `system_server` startup, `zygote64` fork, services.
- `screenshots/droidless-realdevice-home.png` — 720×1280 RGBA PNG,
  captured from the live guest with `adb exec-out screencap -p`.

### Verified serial excerpt

The following lines are from the captured `kernel.log` (CRLF removed):

```
U-Boot 2024.01-g3494261ec900-ab11954557 (Jun 04 2024 - 18:29:18 +0000)
ANDROID: Loading ramdisk from "init_boot_a", partition 4.
ANDROID: Loading kernel from "boot_a", partition 2.
ANDROID: Loading vendor ramdisk from "vendor_boot_a", partition 6.
Booting kernel at 0x02400000 with fdt at <NULL> ramdisk 0x0e400000 (0x013cc770 bytes)...
init: [libfs_mgr] Created logical partition product_a on device /dev/block/dm-0
init: [libfs_mgr] Created logical partition system_a on device /dev/block/dm-1
init: [libfs_mgr] Created logical partition vendor_a on device /dev/block/dm-6
init: processing action (sys.boot_completed=1) from (/system/etc/init/hw/init.rc:1229)
```

Host-side ADB readback confirmed `sys.boot_completed=1`, slot `_a`,
`ro.boot.dynamic_partitions=true`, Droidless product props, and a connected
`0.0.0.0:6520` device.

## Product target

`device/droidless/droidless_cf_x86_64_phone.mk` — inherits
`device/google/cuttlefish/vsoc_x86_64/phone/aosp_cf.mk` +
`vendor/droidless/config/common.mk` + `device/droidless/droidless_base.mk`,
with `PRODUCT_BRAND=droidless`, `PRODUCT_MODEL=Droidless_Cuttlefish_x86_64_phone`,
`PRODUCT_ENFORCE_ARTIFACT_PATH_REQUIREMENTS := relaxed` and a filter-out of
`ro.telephony.default_network=0` and `ro.fastbootd.enable=false` so the
Cuttlefish vendor-layer fastbootd still works.

Lunch: `droidless_cf_x86_64_phone-trunk_staging-userdebug`.

## Build

`bin/build_cuttlefish.sh` → `systemd-run droidless-cf-build` (12 cores,
memory unlimited):

```
m -j12 bootimage initbootimage vendorbootimage vbmetaimage superimage droid hosttar
```

`BUILD_EXIT=0` produces in `out/aosp/target/product/vsoc_x86_64/`:

- `boot.img`, `init_boot.img`, `vendor_boot.img`
- `vbmeta.img`, `vbmeta_system.img`, `vbmeta_system_dlkm.img`,
  `vbmeta_vendor_dlkm.img`
- `super.img` (dynamic: system, system_ext, product, vendor, dlkm partitions)
- `userdata.img`, `misc.img`, `metadata.img`
- `bootloader` (prebuilt U-Boot 2024.01 rom, `device/google/cuttlefish_prebuilts/bootloader/qemu_x86_64/u-boot.rom`)
- `cvd-host_package.tar.gz` — extract into `$HOME/cf-host`, get `launch_cvd`,
  `stop_cvd`, `run_cvd`, `assemble_cvd`, `crosvm`, adb, etc.

## Host prep (one-time)

```
sudo groupadd cvdnetwork
sudo usermod -aG cvdnetwork system
```

Create host tap interfaces if the Cuttlefish network bridge isn't present:

```
sudo ip tuntap add dev cvd-mtap-01 mode tap user system group cvdnetwork
sudo ip tuntap add dev cvd-wtap-01 mode tap user system group cvdnetwork
sudo ip tuntap add dev cvd-etap-01 mode tap user system group cvdnetwork
sudo ip link set cvd-mtap-01 up
sudo ip link set cvd-wtap-01 up
sudo ip link set cvd-etap-01 up
```

## Launch

`launch_cvd` is not in `PATH`; extract it from the host package:

```
cd /var/lib/vz/droidless/cf-host
tar -xzf /var/lib/vz/droidless/out/aosp/host/linux-x86/cvd-host_package.tar.gz
```

Then (systemd-run, because the host cgroup limit kills long builds):

```
sudo -n systemd-run --unit=droidless-cvd --collect \
  --property=MemoryMax=infinity --property=SupplementaryGroups=kvm,cvdnetwork \
  --property=AmbientCapabilities=CAP_NET_ADMIN \
  --uid=system --gid=system \
  -E HOME=/var/lib/vz/droidless/cf-host \
  -E ANDROID_PRODUCT_OUT=/var/lib/vz/droidless/out/aosp/target/product/vsoc_x86_64 \
  -E LD_LIBRARY_PATH=/var/lib/vz/droidless/cf-host/lib64:/usr/lib/x86_64-linux-gnu \
  -E PATH=/var/lib/vz/droidless/cf-host/bin:/usr/bin:/bin \
  /var/lib/vz/droidless/cf-host/bin/launch_cvd \
    -system_image_dir=/var/lib/vz/droidless/out/aosp/target/product/vsoc_x86_64 \
    -bootloader=/var/lib/vz/droidless/out/aosp/target/product/vsoc_x86_64/bootloader \
    -vm_manager=crosvm -gpu_mode=guest_swiftshader -start_webrtc=true \
    -enable_audio=false -cpus=4 -memory_mb=3072 \
    -console=false -enable_kernel_log=true -daemon=true \
    -report_anonymous_usage_stats=n -resume=false \
    -enable_wifi=false -vhost_net=false -enable_sandbox=false
```

**Pitfalls (learned live):**

- `-vm_manager=qemu_cli` fails on Debian QEMU 10.0: `virtio-blk-pci-non-transitional`
  no longer exposes a `scsi` property → `qemu` exits with code 1. Use `crosvm`
  (or a QEMU shim that drops `,scsi=off`).
- `-start_webrtc=false` freezes `crosvm` at 0 % CPU: the `v_gpu` thread waits
  for the WebRTC/Wayland display server. Keep `-start_webrtc=true`.
- `-memory_mb=6144` + U-Boot 2024.01 → `PCI: Failed autoconfig bar 18` and
  `blk_partition <none>` (32-bit PCI bridge can't map BARs above 4 GB RAM).
  Drop to `-memory_mb=3072` (or 2048) and U-Boot maps `virtio-blk` fine.
- Host cgroup `MemoryMax` kills `launch_cvd` mid-boot — run under systemd-run
  with `MemoryMax=infinity`.
- `stop_cvd` complains about missing `~/.cuttlefish_config.json`; use
  `sudo -n systemctl stop droidless-cvd` instead.

## Verify

From the host:

```
/var/lib/vz/droidless/cf-host/bin/adb -s 0.0.0.0:6520 shell \
  'getprop sys.boot_completed; getprop ro.boot.slot_suffix; \
   getprop ro.boot.dynamic_partitions; getprop ro.boot.flash.locked; \
   ls /dev/block/by-name; ls /dev/block/dm-*; mount | grep dm-1[0-9]'
```

Expected (from this boot):

```
sys.boot_completed=1
ro.boot.slot_suffix=_a
ro.boot.dynamic_partitions=true
ro.boot.flash.locked=0
ro.boot.hardware=cutf_cvm
ro.boot.serialno=CUTTLEFISHCVD011
ro.boot.ddr_size=3686MB
ro.droidless.sim=real_device
ro.droidless.target=droidless_cf_x86_64_phone
ro.droidless.display.version=droidless-v15.0-UNOFFICIAL
ro.droidless.stripped=1
ro.build.display.id=droidless_cf_x86_64_phone-userdebug VanillaIceCream
                   AP3A.241105.008 eng.system.00000000.00000000 test-keys

/dev/block/dm-11 → /product   (erofs)
/dev/block/dm-12 → /system_ext(erofs)
/dev/block/dm-13 → /vendor    (erofs)
/dev/block/dm-14 → /vendor_dlkm(erofs)
/dev/block/dm-16 → /system_dlkm(erofs)
/dev/block/dm-103→ /data      (f2fs, rw)
```

Screenshot:

```
/var/lib/vz/droidless/cf-host/bin/adb -s 0.0.0.0:6520 exec-out screencap -p \
  > /var/lib/vz/droidless/screenshots/droidless-realdevice-home.png
```

## fastboot / recovery / flashing

Cuttlefish's host package exposes the bootloader/fastboot controls through
`cvd`/`adb` and the guest's `fastbootd`; the build's
`device/google/cuttlefish/shared/fastboot-info.txt` is the source of truth for
image-to-partition mapping. The booted guest verified `ro.boot.flash.locked=0`
and the by-name boot, slot, `super`, `metadata`, `misc`, `userdata` nodes.

The recovery and fastboot transitions are wired into the standard Cuttlefish
boot flow but were **not exercised during this run**. To test them on the live
instance, first save state and use the bundled host `fastboot`/`adb` tools:

1. `adb -s 0.0.0.0:6520 reboot recovery`, then confirm the recovery UI/ADB
   endpoint before flashing.
2. `adb -s 0.0.0.0:6520 reboot fastboot` enters Android fastbootd. `fastboot
   devices` should list the device; use `fastboot flash <partition> <image>`
   for the partition and image pair specified by `fastboot-info.txt`.
3. For a full update, follow `fastboot-info.txt` in order: flash boot,
   init_boot, vendor_boot; apply vbmeta chain; `update-super`; flash super.
   Do not flash arbitrary images or skip AVB dependencies.

The on-disk Cuttlefish composite disk is represented by a small descriptor
plus `os_composite_gpt_header.img` / `os_composite_gpt_footer.img`; these are
assembled at launch, not a standalone raw image for `sgdisk`. The guest sees
GPT-derived `/dev/block/vda1`…`vda18` and `/dev/block/by-name/*`. Dynamic
partition verification is stronger on the live guest: `ro.boot.dynamic_partitions=true`,
`/dev/block/by-name/super -> /dev/block/vda16`, and mounted `dm-*` devices for
product, system_ext, vendor, and dlkm.

## Files

- `device/droidless/droidless_cf_x86_64_phone.mk` — product target
- `bin/build_cuttlefish.sh` — build driver
- `bin/launch_cvd` / `bin/stop_cvd` — host tools (extracted from
  `cvd-host_package.tar.gz`)
- `real-device-sim.md` — this doc
- `screenshots/droidless-realdevice-home.png` — live guest screencap,
  unlocked Launcher3 HOME (Round-3 build)
- `screenshots/droidless-realdevice-settings.png` — live Settings
  (`SettingsHomepageActivity`) screencap
- `logs/kernel.log`, `logs/logcat`, `logs/launcher.log` — boot-chain evidence

## Status

- Verified live on the 12:20 UTC Round-3 build: `sys.boot_completed=1`,
  idle load 0.08–0.19, 389 tasks, 1.84 GB MemAvailable, zero crash-buffer
  entries, Launcher3 HOME resumed, Settings reachable.
- Boot chain intact: U-Boot 2024.01 → AVB 2.0 → slot `_a` → GPT/super dynamic
  partitions → GKI 6.6 → init → dm-* mounts.
- Bluetooth HAL/service kept (required by `GceEventReporter`); `ContactsProvider`
  restored so PBAP does not crash on adapter enable.
- VM remains running (`droidless-cvd` systemd unit active, `crosvm` under KVM,
  `adb` online at `0.0.0.0:6520`).


## Round-3 — Cuttlefish optimization (verified live, 2026-12-29)

Measured on the live `droidless_cf_x86_64_phone` Cuttlefish instance
(`0.0.0.0:6520`) after booting the 12:20 UTC rebuild. Baseline was captured on
the same instance **before** stripping (same 4-CPU / 3072 MB crosvm config).

| Metric | Before | After | Result |
|---|---|---|---|
| Idle load average (1m) | 7.5–9.6 | 0.08–0.19 (samples 0.08, 0.11, 0.12) | −98% |
| Running task count | 429 | 389–394 (≈389 at first idle sample) | −35 to −40 |
| Memory | ~2.4–2.5 GB used; 149 MB swap used | 1,843 MB MemAvailable; 71 MB swap used | more headroom |
| `SecurityException: getCarrierConfig` loop | every ~6 s (`BlockedNumberProvider`) | 0 | eliminated |
| Bluetooth crash-loop | 54 `AdapterService.startProfileServices` restarts | 0 | eliminated |
| `logcat -b crash` FATAL EXCEPTION | recurring | 0 | clean |
| `seriallogging` / logcat forwarder | 10.1% CPU, 178 MB log | stopped / process gone | eliminated |
| `traced`, `traced_probes`, `traced_perf` | running | stopped | −3 daemons |
| `statsd` | running | stopped (`ro.statsd.enable=false`) | −1 daemon |
| `update_engine`, `update_engine_client` | running | stopped / removed | −2 daemons |
| `tombstone_transmit` | running | stopped | −1 daemon |
| Cuttlefish sample HALs | running | stopped | −7 services |
| Cuttlefish demo packages | installed | denylisted / absent | removed |
| `pm list packages` | — | 103 | trimmed |
| `sys.boot_completed` | 1 | 1 | boot clean |
| UI | Android splash | Launcher3 HOME resumed | usable |

`free -m`'s used column includes reclaimable cache; the post-build figure is
reported as `MemAvailable` so unlike counters are not compared.

Levers applied in firmware source (product `droidless_cf_x86_64_phone`):

- `device/droidless/init.droidless.rc` (installed to
  `/product/etc/init/init.droidless.rc`) — `on late_start` stops `traced`,
  `traced_probes`, `traced_perf`, `heapprofd`, `statsd`, `tombstone_transmit`,
  `seriallogging`, `update_engine`, `update_engine_client`, and the
  Cuttlefish sample HALs (NN sample all/limited/shim, sensors multihal,
  gnss/memtrack/power examples). Guarded with `on property:init.svc.<svc>=running`
  trims so a racing start is stopped too. **Bluetooth is untouched** —
  `GceEventReporter`'s `BluetoothChecker` requires the BT HAL and kills the
  VM (`VIRTUAL_DEVICE_BOOT_FAILED`) if it is stopped.
- `device/droidless/droidless_cf_x86_64_phone.mk` — filters out
  `seriallogging.rc` and `init.product.rc` from `PRODUCT_COPY_FILES`, re-asserts
  `persist.traced.enable=0`, `persist.traced_perf.enable=0`,
  `persist.device_config.global_settings.sys_traced=0`, `ro.statsd.enable=false`.
- `vendor/droidless/config/props.mk` + `config/common.mk` — the same tracing
  gates as product-wide defaults (`persist.traced.enable=0`,
  `ro.tombstonetransmit.enable=false`, `persist.sys.seriallogging=0`).
- `device/droidless/droidless_denylist.txt` — added `BlockedNumberProvider`
  (the `getCarrierConfig` SecurityException source, replaced by a graceful
  Telecom fallback), `seriallogging`, and the telemetry/sample-HAL/CF-demo set;
  **removed** the stale `Contacts` / `ContactsProvider` entries —
  `ContactsProvider` is required by Bluetooth PBAP (`AdapterService.startProfileServices`)
  and must stay in the image.
- `build/make/target/product/default_art_config.mk` — kept the
  `com.android.os.statsd` APEX and its framework/service boot-classpath entries
  so `dex_preopt_check` passes; only the daemon is stopped at runtime.

### Boot chain verification (live, kernel.log)

- `U-Boot 2024.01-g3494261ec900-ab11954557` — autoboot, A/B select
  `ab_select_slot() ANDROID: Attempting slot a, tries remaining 3`.
- `ANDROID: Loading ramdisk from "init_boot_a"`, `Loading kernel from "boot_a"`,
  `Loading vendor ramdisk from "vendor_boot_a"` — active slot `_a`.
- `init: [libfs_avb] Returning avb_handle with status: Success`,
  `init: [libfs_avb] Built verity table ...` for `/system`, `system_dlkm`,
  and the dynamic dm-* partitions — AVB 2.0 verity path exercised.
- `ro.boot.dynamic_partitions=true`, `super` → `dm-*` logical partitions.
- `ro.boot.flash.locked=0`; `ro.boot.serialno=CUTTLEFISHCVD011`.
- `sys.boot_completed=1`; `sys.user.0.ce_available=true`.

### Version identity

- `ro.build.version.sdk=35` (Android 15) — confirmed live.
- `ro.build.display.id` — the product override (`droidless-v15.0-UNOFFICIAL`)
  is set in `vendor/build.prop`, while `system/build.prop` still carries the
  AOSP `AP3A.241105.008` string: Android's build system appends partition
  build.prop files after product overrides, so the system-partition value wins
  at runtime. Reported as-is rather than claiming the override landed.
- `ro.droidless.display.version=droidless-v15.0-UNOFFICIAL`,
  `ro.droidless.sim=real_device`,
  `ro.droidless.target=droidless_cf_x86_64_phone`,
  `ro.droidless.stripped=1` — all live.

### Screenshots (live guest, unlocked)

- `screenshots/droidless-realdevice-home.png` — unlocked Launcher3 HOME,
  status bar, search bar, wallpaper, Contacts shortcut and 3-button nav.
- `screenshots/droidless-realdevice-settings.png` — `SettingsHomepageActivity`
  resumed, Settings list rendered.

Capture command (both) — `adb -s 0.0.0.0:6520 exec-out screencap -p` after
`input keyevent KEYCODE_WAKEUP` and an unlock swipe.


---

## Round 4 — RAM / process / API minimization (December 30, 2026)

### Boot result
- `sys.boot_completed=1` confirmed; `sys.boot_completed` set ~15-30 s after `launch_cvd`.
- `BUILD_EXIT=0` (build completed successfully, 04:08).
- 0 FATAL EXCEPTION in logcat crash buffer.

### The one bug that ate Round 4 (and the fix)
Forcing `ro.build.version.release=15` + `ro.build.version.codename=REL` in
`PRODUCT_PROPERTY_OVERRIDES` broke boot:
`derive_classpath` aborts with
`Artifact with a known codename VanillaIceCream must be recompiled with a
finalized integer version` -> `/data/system/environ/classpath` never written ->
`BOOTCLASSPATH` empty -> zygote aborts
`Check failed: !location.empty() BOOTCLASSPATH and DEX2OATBOOTCLASSPATH must
not be empty` -> zygote/surfaceflinger restart loop forever.
Second-order abort: `gralloc-mapper is missing` from Graph BufferMapper when
surfaceflinger's ANGLE/Vulkan RenderEngine init dies.
Regression source: a stale `out/.../vsoc_x86_64/system/build.prop` carrying the
old `release=15 / codename=REL / all_codenames=REL` lines survived incrementally.
Fix: removed those overrides from `device/droidless/droidless_cf_x86_64_phone.mk`
(kept only `ro.build.display.id` + `ro.build.version.incremental` + flavor),
deleted the stale `system/build.prop`, `system.img`, `super.img`, full rebuild.
Tree's VanillaIceCream codename is left untouched; no release/codename overrides
anywhere in device/ or vendor/ anymore.

### Measurements after boot (idle, ~1 min uptime)
- tasks: 425-427 (`ps -A | wc -l`)
- running init services (`init.svc.*=running`): 37 (baseline 45)
- packages: 102 (`pm list packages | wc -l`) — ThreadNetworkDemoApp gone
- MemFree 182920 kB / MemAvailable 1919904 kB of 3029788 kB total
- zram swap 2272336 kB total, 2173008 kB free at idle
- load average 2.62 / 1.24 / 0.46 (1/5/15 min)
- 0 FATAL EXCEPTION

### What shipped in Round 4
- `droidless_denylist.txt` +40 module names: `ThreadNetworkDemoApp`,
  `com.android.hardware.threadnetwork`, `neuralnetworks-service-sample-all|
  limited|shim-sample`, CTS shims, notes-role overlay, satellite telephony,
  mtp, devicelockcontroller, vmlauncher, microdroid empty payload, rkpdapp,
  dynsystem, sharedstoragebackup (16 system_ext/product packages removed).
- `init.droidless.rc` 68 `stop` lines: unused Cuttlefish/sample HALs and daemons
  (ir/uwb/contexthub/cas/authsecret/rebootescrow/tetheroffload/thermal/vibrator/
  fingerprint/face/identity/oemlock/secretkeeper/authgraph/confirmationui/
  secure_element/threadnetwork/nfc_hal_service/audio parameter parser/audio sample
  services/wificond/wifi_service/nlinterceptor/ot-daemon/ot-rcp/media_metrics/
  mediaextractor/mediadrm/cameraserver/camera_provider/drmserver/incidentd/
  socket_vsock_proxy/neuralnetworks samples), late_start stops.
  **Bluetooth HAL + bt_finder/bt_lmp_event/bt_ranging deliberately kept** —
  GceEventReporter's VIRTUAL_DEVICE_BOOT_COMPLETED handshake requires them.
- `droidless_cf_x86_64_phone.mk`: low-ram block
  (`ro.activity_manager.max_cached_processes=16`,
  `ro.sys.fw.bg_apps_limit=4`, `ro.sys.fw.bg_cached_max=2`,
  `ro.sys.fw.bg_empty_proc_delay=5`, `persist.sys.purgeable_assets=1`,
  `ro.config.low_ram=false`).
- `vendor/droidless/config/props.mk`: single source for ART/heap/LMK/traced/
  statsd (dex2oat-threads=1, cpu-set=0, heapstartsize 4m/96m/192m,
  heaptargetutilization 0.4, LMK low/medium/critical/psi/stall).
- `Settings`: `thread_network_settings` RestrictedPreference removed from
  `res/xml/connected_devices_advanced.xml`.
- customizer: 75 features, `python3 -m unittest test_server -q` -> 9 tests OK.

### Screenshots (fresh, this build)
- `screenshots/droidless-realdevice-home.png` — booted launcher, no
  ThreadNetwork icon (Contacts only), 3-button nav.
- `screenshots/droidless-realdevice-settings.png` — Settings app loaded.
Capture: `adb -s 0.0.0.0:6520 exec-out screencap -p`.


---

## Round 5 — boot time, wakelock/alarm/job trimming, power tuning (December 30, 2026)

### Result
- `BUILD_EXIT=0` (22:29 build), fresh images booted in Cuttlefish (`crosvm`,
  `-memory_mb=3072`, `-start_webrtc=true`, `-enable_audio=false`,
  `-console=false`, `-enable_kernel_log=true`, `-daemon=true`, `-resume=false`,
  `-enable_wifi=false`, `-vhost_net=false`, `-enable_sandbox=false`).
- `sys.boot_completed=1`, `0` FATAL EXCEPTION, idle load `0.04–0.35`, 378–380
  tasks, 100 packages (was 102).
- Guardrails intact: Bluetooth HAL (`bt_finder`/`bt_lmp_event`/`bt_ranging`/
  `btlinux` running), `ContactsProvider` present, `com.android.os.statsd` APEX
  boot jar untouched, `VanillaIceCream` pre-REL codename preserved (no
  `ro.build.version.codename` / `.release` override anywhere in device/ or
  vendor/).

### Boot time — before/after (`logcat -b events -d | grep boot_progress`)

| marker                      | Round 4 (ms) | Round 5 (ms) | delta |
|-----------------------------|--------------|--------------|-------|
| boot_progress_start         | 21513        | 13038        | -8475 |
| boot_progress_preload_start | 21947        | 13540        | -8407 |
| boot_progress_preload_end   | 22457        | 14121        | -8336 |
| boot_progress_system_run    | 22839        | 14426        | -8413 |
| boot_progress_pms_start     | 23105        | 14675        | -8430 |
| boot_progress_pms_ready     | 25100        | 17289        | -7811 |
| boot_progress_ams_ready     | 31292        | 20148        | -11144|
| boot_progress_enable_screen | 31858        | 20991        | -10867|

`enable_screen` **31.9 s → 21.0 s (-10.9 s, -34%)**; zygote start-to-AMS-ready
**9.8 s → 6.7 s (-3.1 s)**.

### Jobs / alarms / services / packages

| metric                            | Round 4 | Round 5 |
|-----------------------------------|---------|---------|
| `dumpsys jobscheduler` `JOB` rows | 42      | 42      |
| pending alarms per uid            | 1000:13, 1002:1 | 1000:13, 1002:1 |
| `pm list packages`                | 102     | 100     |
| `dumpsys activity services` recs  | 21      | 20      |
| idle load avg (1m)                | 0.07–0.12 | 0.04–0.35 |
| tasks (`ps -A \| wc -l`)          | 379–380 | 378–380 |

Removed packages: `com.android.mtp` (MtpService module), and
`com.android.sharedstoragebackup` (SharedStorageBackup module) — both named by
real module name in `droidless_denylist.txt`. `DeviceLockController` module was
also added to the denylist (its APEX-internal remainder is attached to
`com.android.devicelock` apex and is not removable from the product list).

Wakelocks: `dumpsys power` reports `mWakeLockSummary=0x0`,
`mHoldingWakeLockSuspendBlocker=false` at idle; `dumpsys deviceidle` shows
`mState=ACTIVE mLightState=ACTIVE` with both light and deep idle enabled.

### What shipped in Round 5

- `device/droidless/droidless_cf_x86_64_phone.mk`: ROUND 5 block —
  `ro.lmk.kill_timeout_ms=100`, `ro.config.fw_boot_anim=false`,
  `ro.droidless.power.round=5`; installs
  `device/droidless/init_droidless_settings.sh` to `/system/bin/`.
- `device/droidless/init.droidless.rc`: at `late_start` also stops
  `nfc_hal_service` (no NFC hardware, was retrying in a loop once a second)
  and `mdnsd` (no mDNS peers); re-stop triggers on both service props.
  `exec - system system -- /system/bin/init_droidless_settings.sh` at
  `late_start`.
- `device/droidless/init_droidless_settings.sh` (new): writes Settings.Global
  `device_idle_constants`
  (`light_after_inactive_to=30000,light_pre_idle_to=45000,inactive_to=600000,min_time_to_alarm=600000,max_idle_to=3600000,idle_after_inactive_to=600000`),
  `wifi_scan_always_enabled=0`, `ble_scan_always_enabled=0`, `location_mode=0`,
  `wifi_sleep_policy=2`, `wifi_wakeup_enabled=0`,
  `stay_on_while_plugged_in=0`. Verified live: `settings get global
  device_idle_constants` returns the tuned string, wifi/ble scan flags `0`.
- `device/droidless/droidless_denylist.txt`: +`MtpService`,
  `DeviceLockController`, `SharedStorageBackup` (module names, not package ids).
- `vendor/droidless/config/props.mk`: round-5 block (boot anim off, lmkd kill
  timeout, round marker props).
- `device/droidless/tools/droidless-devcheck.sh` (new, also
  `/var/lib/vz/droidless/bin/droidless-devcheck.sh`): real-device custom-ROM
  workflow helper — adb device state, A/B slot (`ro.boot.slot_suffix=_a`,
  `bootctl`, by-name `_a/_b` pairs), AVB (`ro.boot.verifiedbootstate=orange`,
  `avbctl get-verity` → "verity is enabled on slot with suffix _a",
  `vbmeta_a`), dynamic super partitions and `/dev/block/mapper` logical list,
  fastbootd readiness, `--json`, `--print-flash` (slot-aware flash sequence).
  Verified live on the running device.

### Notes / known gaps
- `init_droidless_settings.sh` applied the settings correctly when run by hand
  (`rc=0`, dmesg: `init_droidless_settings: applied (settings)`); the
  `late_start` exec raced the settings provider on this boot, so the values
  were present only after the manual invocation. Follow-up: move the exec to
  a `property:sys.boot_completed=1` action or keep the retry loop but gate on
  `settings get global device_idle_constants` returning a non-empty value.
- 42 registered jobs and pending alarms were unchanged between Round 4 and
  Round 5; the Round-5 savings came from the package/module removals, the
  nfc/mdnsd stops, boot-animation off, and the shorter boot path.

### Screenshots (fresh, this build)
- `screenshots/droidless-realdevice-home.png` — booted, unlocked launcher
  home, no ThreadNetwork icon, 3-button nav.
- `screenshots/droidless-realdevice-settings.png` —
  `SettingsHomepageActivity` foreground, Settings list rendered.
Capture: `adb -s 0.0.0.0:6520 exec-out screencap -p` after
`input keyevent KEYCODE_WAKEUP`, `input keyevent 82`, unlock swipe, HOME.

## Round 6 — partition footprint + privacy hardening (December 30, 2026)

### Verified outcome
- `sys.boot_completed=1` on `droidless_cf_x86_64_phone` (Cuttlefish
  `vsoc_x86_64`, AOSP 15 / `VanillaIceCream` pre-REL codename).
- ADB online at `0.0.0.0:6520`; unit `droidless-cvd.service` active.
- `system_ext.img` **171,241,472 B (164 MiB)** after the Round-6 rebuild —
  down from the Round-5 337 MB (-51%).
- Fresh screenshots captured 10:47 UTC:
  `screenshots/droidless-realdevice-home.png` (launcher home, dark wallpaper,
  Search bar, 3-button nav) and
  `screenshots/droidless-realdevice-settings.png` (Settings list rendered).
  Both were inspected as images, not inferred from a PNG signature.

### What broke the boot and what fixed it
The Round-6 audio trim was written as a filter inside
`build/make/core/product_config.mk` (after product-var expansion, because
`PRODUCT_COPY_FILES` is still `$(INHERIT_TAG)` references while the product
makefile is parsed). The first version computed `_dq_audio_keep` and then ran
`PRODUCT_COPY_FILES := $(filter-out $(filter-out $(_dq_audio_keep),$(PRODUCT_COPY_FILES)),$(PRODUCT_COPY_FILES))`
— the nested `filter-out` kept only the audio entries and dropped **every other
copy file** in the product, including `vendor/etc/init/init.cutf_cvm.rc`,
so `on fs` / `mount_all --early` never ran and first-stage /metadata never
formatted.

Fixed to compute the drop list directly and remove only those entries:
```make
_dq_audio_drop := $(foreach f,$(PRODUCT_COPY_FILES),$(if $(findstring /media/audio/,$(f)),$(if $(or $(findstring /media/audio/ui/,$(f)),$(findstring Ring_Synth_04.ogg,$(f)),$(findstring pixiedust.ogg,$(f)),$(findstring Alarm_Classic.ogg,$(f))),,$(f))))
PRODUCT_COPY_FILES := $(filter-out $(_dq_audio_drop),$(PRODUCT_COPY_FILES))
```
After the rebuild `out/.../vendor/etc/init/init.cutf_cvm.rc` is present again
and the kernel log resumes the normal chain:
`fs_mgr_mount_all ... /dev/block/vda18 is wiped and /metadata ext4 is
formattable` → `__mount(metadata)=0: Success` → `mount_all --early` ok →
`mount_all --late` ok.

### Other Round-6 changes kept
- `droidless_cf_x86_64_phone.mk`: Round-6 marker props (`ro.droidless.round=6`,
  `ro.droidless.footprint=minimal`), `PRODUCT_EXTRA_VNDK_VERSIONS :=` (drops the
  five `com.android.vndk.v3x.apex` snapshots), and the audio `PRODUCT_COPY_FILES`
  trim keeping only the three referenced tones plus the `ui/` keyclick set.
- `droidless_denylist.txt`: diagnostics/test binaries (`incidentd`,
  `incident_helper`, `incident-helper-cmd`, `dumpstate`, `bugreport`,
  `bugreportz`, `bugreport_procdump`, `profcollectd`, `profcollectctl`,
  `layertracegenerator`, `simpleperf`, `simpleperf_app_runner`, `tcpdump`,
  `boringssl_self_test`, `boringssl_self_test_vendor`, `cuttlefish_sensor_injection`).
- `init.droidless.rc`: late_start stops for `incidentd`, `profcollectd`,
  `traced_relay`, `bugreport`, `bugreportd`, `simpleperf`, plus a
  `sys.boot_completed=1` re-run of the settings script.
- `init_droidless_settings.sh`: privacy block — captive-portal detection off,
  app-error action off, instant apps off, backup + auto-restore + scheduling
  off, network recommendations off, adaptive battery off.
- `tools/launch_droidless_cuttlefish.sh`: `HOME=$CF_HOST`, PATH/LD_LIBRARY_PATH,
  `-blank_metadata_image_mb=64`, `-resume=true`, `-daemon=false`.
  `-daemon=false` is required: with `-daemon=true` the systemd unit's frame of
  reference exits and the crosvm/launcher children tie to that transient unit
  and disappear right after boot (device seen for a few seconds, then gone).
  With the launch held in the foreground by the unit, the guest stayed up and
  `adb` answered.

### Selftest (17/19 pass)
`bin/droidless-selftest.sh` → 17 pass, 2 fail:
- `task_count` PASS (371 < 385), `idle_load` PASS (0.14 < 0.5),
  `fatal_exceptions` 0, `media_trimmed` PASS (1 ringtone), `vndk_trimmed` PASS,
  `statsd_apex` PASS, `bluetooth_kept` PASS, `codename` PASS,
  `customizer_tests` PASS.
- `bloat_absent` FAIL — the still-present packages are the ones that Round 6
  listed by **package id** in `droidless_denylist.txt` (which matches
  `PRODUCT_PACKAGES` module names, not package ids): `com.android.cts.ctsshim`,
  `com.android.cts.priv.ctsshim`, `com.android.wifi.dialog`,
  `com.android.devicelockcontroller`, `com.android.rkpdapp`,
  `com.android.dynsystem`, `com.google.android.telephony.satellite`,
  `com.android.virtualization.vmlauncher`. Module names resolved so far:
  `WifiDialog`, `DeviceLockController`, `rkpdapp`.
- `stripped_binaries` FAIL — `simpleperf` still present on `/system/bin`.
- Both are deferred to Round 7 by request; the selftest is strict by design.

### Files
- `out/aosp/target/product/vsoc_x86_64/{system.img,vendor.img,product.img,system_ext.img,super.img}`
- `out/aosp/target/product/vsoc_x86_64/vendor/etc/init/init.cutf_cvm.rc`
- `screenshots/droidless-realdevice-home.png`
- `screenshots/droidless-realdevice-settings.png`
- `repos/android_device_droidless_emu64x/tools/droidless-selftest.sh`
- `repos/android_build/core/product_config.mk`

---

## Round 7 — APEX-level debloat, font trim, customizer catalog sync

Host: Linux 7.0.14-19-pve, Cuttlefish `droidless_cf_x86_64_phone` (vsoc_x86_64),
Android 15 (`VanillaIceCream`, AP3A.241105.008, userdebug, `ro.boot.slot_suffix=_a`),
`adb` on `0.0.0.0:6520`, launched with `-data_policy=always_create -blank_data_image_mb=4096`.

### What changed this round

1. **`simpleperf` actually removed** (Round-6 `stripped_binaries` FAIL → PASS).
   Root cause was not the denylist: `simpleperf` and `simpleperf_app_runner` are
   pulled by the phony `shell_and_utilities_system` module's `required` list in
   `system/core/shell_and_utilities/Android.bp`. Two lines deleted there
   (build tree + `repos/android_system_core`). `ls /system/bin/simpleperf` →
   `No such file or directory` on the live device.

2. **Denylist corrected to PRODUCT_PACKAGES module names** (278 → 268 lines).
   `com.android.wifi.dialog` → `WifiDialog`, `com.android.devicelockcontroller` →
   `DeviceLockController`, `com.android.rkpdapp` → `rkpdapp`,
   `com.android.dynsystem` → `DynamicSystemInstallationService`,
   `com.android.cts.ctsshim` → `CtsShimPrebuilt`,
   `com.android.cts.priv.ctsshim` → `CtsShimPrivPrebuilt`,
   `com.google.android.telephony.satellite` → `CFSatelliteService`,
   `com.android.virtualization.vmlauncher` → `VmLauncherApp`. Duplicates removed.

3. **Font footprint trim** (`droidless_cf_x86_64_phone.mk`, ~44 MB target).
   `_ROUND7_KEEP_FONTS` keeps Roboto/RobotoStatic/RobotoFlex, DroidSans(+Bold),
   DroidSansMono, AndroidClock, NotoColorEmoji(+Flags), NotoSansCJK and the
   font XMLs; every other `%.ttf/%.otf/%.ttc` module is filtered out of
   `PRODUCT_PACKAGES`. Safe because `FontListParser.readFamilies(...,
   allowNonExistingFile=false)` returns null for missing files and skips them.

4. **`ro.droidless.round=7`** set at
   `device/droidless/droidless_cf_x86_64_phone.mk:125` (in-place, replacing
   `=6`). A first attempt appended a second `ro.droidless.round=7` and
   `post_process_props` failed the build with
   `error: found duplicate sysprop assignments: ro.droidless.round=6 / =7`;
   the duplicate was removed and the build then went green.

5. **APEX-level bloat patch (applied to source, NOT yet rebuilt)**.
   `pm path` proved all six remaining "bloat" packages live inside APEXes, so a
   `PRODUCT_PACKAGES` filter can never reach them. Patched:
   - `packages/modules/Wifi/apex/Android.bp` — `WifiDialog` removed from `apps:`
   - `packages/modules/DeviceLock/apex/Android.bp` — `DeviceLockController` removed
   - `packages/modules/RemoteKeyProvisioning/apex/Android.bp` — `apps: []`
   - `packages/modules/Virtualization/apex/Android.bp` — `VmLauncherApp` removed
     from the `release_avf_support_custom_vm_with_paravirtualized_devices` block
   - `build/make/target/product/updatable_apex.mk` — `com.android.apex.cts.shim.v1_prebuilt`
     commented out (adds the shim apex from `frameworks/base/packages/CtsShim`)
   These are the outstanding item: they need one more rebuild + relaunch to
   clear `bloat_absent`.

### Partition images (after Round-7 build)

| image | bytes | MB |
|---|---:|---:|
| system.img | 688,357,376 | 656.5 |
| system_ext.img | 171,212,800 | 163.3 |
| product.img | 166,547,456 | 158.8 |
| vendor.img | 152,993,792 | 145.9 |
| vendor_boot.img | 67,108,864 | 64.0 |
| boot.img | 67,108,864 | 64.0 |
| system_other.img | 720,896 | 0.7 |
| odm.img | 479,232 | 0.5 |
| super.img | 7,516,197,568 | 7167.0 (8 GiB sparse) |

`system_ext.img` is 163.3 MB, holding the Round-6 reduction (337 MB → 164 MB,
-51%). No partition grew.

### Selftest (18/19 pass)

`bin/droidless-selftest.sh` against `0.0.0.0:6520`:

```
[PASS] boot_completed      sys.boot_completed=1
[PASS] ab_slot             ro.boot.slot_suffix=_a
[PASS] avb_state           verifiedbootstate=orange
[PASS] super_dynamic       dynamic_partitions=true, super present
[PASS] bootloader_unlocked ro.boot.flash.locked=0
[PASS] ab_partitions       vbmeta_a/b + boot_a/b present
[PASS] uboot               U-Boot 2024.01-g3494261ec900-ab11954557
[PASS] fatal_exceptions    0 FATAL EXCEPTION in crash buffer
[PASS] idle_load           loadavg1=0.05 (<0.5)
[PASS] task_count          tasks=376 (<385)
[FAIL] bloat_absent        com.android.cts.ctsshim com.android.cts.priv.ctsshim
                           com.android.wifi.dialog com.android.devicelockcontroller
                           com.android.rkpdapp com.android.virtualization.vmlauncher
[PASS] essential_apps      10 essential packages present
[PASS] stripped_binaries   8 diagnostic binaries absent
[PASS] media_trimmed       ringtones=1 (<=3 kept)
[PASS] vndk_trimmed        no com.android.vndk.v3x.apex on /system_ext
[PASS] statsd_apex         com.android.os.statsd APEX mounted
[PASS] bluetooth_kept      com.android.bluetooth present (BT HAL)
[PASS] codename            ro.build.version.codename=VanillaIceCream
[PASS] customizer_tests    customizer/test_server.py OK
---- 18/19 passed, 1 failed ----
```

Round 6 was 17/19; `stripped_binaries` now passes and `task_count` was 371 → 376
(limit 385). Guardrails held: Bluetooth HAL present, `com.android.os.statsd`
APEX mounted, `VanillaIceCream` codename unchanged, `on fs` / `mount_all` /
Cuttlefish `fstab.*` untouched, build invoked via
`systemd-run --unit=droidless-cf-build --uid=system --gid=system`.

`ro.droidless.round=7` and `ro.droidless.footprint=minimal` confirmed in
`/vendor/build.prop` on the device (needs `adb root`; shell otherwise cannot
read `/vendor/build.prop`).

### Customizer (`/var/lib/vz/droidless/customizer`, :8090)

- `server.py` feature catalog grew to 82 features (was 74). Seven new entries map
  Round 4–7 toggles to the denylist modules:
  `simpleperf` (`simpleperf`, `simpleperf_app_runner`),
  `devicelock-controller` (`DeviceLockController`),
  `remote-key-provisioning` (`rkpdapp`),
  `wifi-dialog` (`WifiDialog`),
  `dynamic-system` (`DynamicSystemInstallationService`),
  `cts-shim` (`CtsShimPrebuilt`, `CtsShimPrivPrebuilt`),
  `telemetry-hardening` (prop `persist.traced.enable`, group
  `PRODUCT_PROPERTY_OVERRIDES`).
- `_feat()` gained `prop_on` / `prop_off` (default `true`/`false`) so a clamped
  prop can round-trip as `0`/`1`; `telemetry-hardening` uses `prop_on="0"`,
  `prop_off="1"`.
- `_prop_values()` now parses `1`/`0` in addition to `true`/`false`.
- `_render_props()` writes the feature's own on/off strings instead of
  hardcoded booleans.
- Catalog reads and applies against `device/droidless/droidless_denylist.txt`
  using the corrected module names.
- `python3 customizer/test_server.py` → 9 tests OK. Service restarted
  (`droidless-customizer.service`), `HTTP 200` on `http://127.0.0.1:8090/`,
  `/api/health` → `{"ok": true, "features": 82}`.

### Screenshots

- `screenshots/droidless-realdevice-home.png` (680,133 B) — unlocked launcher,
  then 2:05, dark wallpaper, three-button nav.
- `screenshots/droidless-realdevice-settings.png` (91,205 B) — Settings main
  menu in dark theme (Network & internet, Connected devices, Apps,
  Notifications, Sound & vibration, Display, Wallpaper).

### Files

- `out/aosp/target/product/vsoc_x86_64/{system.img,system_ext.img,product.img,vendor.img,super.img}`
- `src/aosp/device/droidless/droidless_cf_x86_64_phone.mk`
- `src/aosp/device/droidless/droidless_denylist.txt`
- `src/aosp/system/core/shell_and_utilities/Android.bp`
- `src/aosp/packages/modules/{Wifi,DeviceLock,RemoteKeyProvisioning,Virtualization}/apex/Android.bp`
- `src/aosp/build/make/target/product/updatable_apex.mk`
- `repos/android_device_droidless_emu64x/{droidless_denylist.txt,droidless_cf_x86_64_phone.mk,tools/launch_droidless_cuttlefish.sh}`
- `repos/android_system_core/shell_and_utilities/Android.bp`
- `customizer/{server.py,index.html,test_server.py}`
- `screenshots/droidless-realdevice-{home,settings}.png`

### Carried forward to Round 8

- Rebuild with the five APEX patches above so `bloat_absent` clears
  (all six packages are inside `com.android.wifi`, `com.android.devicelock`,
  `com.android.rkpd`, `com.android.virt`, `com.android.apex.cts.shim`).
- `webview.apk` (217 MB in `product/app`) and `com.android.virt.apex` (81 MB)
  are the next footprint targets after that.

## Round 8 — 19/19 selftest, APEX payload trim landed, zRAM/I/O hardening (December 30, 2026)

### What changed

1. **Five Round-7 APEX patches verified in the tree and rebuilt.** The previous
   Round-7 build was a 13:27 artifact predating the 13:45 edits, so the six
   APEX-bundled packages were still installed. This round rebuilt after the
   patch timestamps and the payload trim is now live:
   - `packages/modules/Wifi/apex/Android.bp` — `WifiDialog` removed from `apps:`
   - `packages/modules/DeviceLock/apex/Android.bp` — `apps: [ ]`
   - `packages/modules/RemoteKeyProvisioning/apex/Android.bp` — `apps: []`
   - `packages/modules/Virtualization/apex/Android.bp` — `VmLauncherApp` removed
     from the `release_avf_support_custom_vm_with_paravirtualized_devices` block
   - `build/make/target/product/updatable_apex.mk` — cts shim prebuilt commented out
   APEX module registrations were left intact (the `service-*` compile graph needs
   them). `com.android.virt.apex` shrank 81,068,032 → 81,018,880 B and
   `com.android.devicelock.apex` 6,381,568 → 397,312 B,
   `com.android.rkpd.apex` 1,478,656 → 356,352 B, `com.android.wifi.capex`
   3,411,968 → 2,973,696 B; `com.android.apex.cts.shim.apex` is gone.
   `com.android.virt` stays: it is in `PRODUCT_APEX_BOOT_JARS`
   (`framework-virtualization`) and dropping it breaks the ART classpath.
   `webview.apk` was left in place — Settings/WebView-dependent components need it.
2. **`ro.droidless.round=8`** in `device/droidless/droidless_cf_x86_64_phone.mk`
   (line 125, incremented in place — no duplicate sysprop). Stale
   `out/.../system/build.prop` and `out/.../vendor/build.prop` deleted before the
   build so both regenerated.
3. **zRAM / I/O / idle hardening (round 8 blocks).**
   - `init.droidless.rc`: on `boot_completed` pins zRAM to `lz4`, `read_ahead_kb=0`,
     `nomerges=2`, `scheduler=none`, `rotational=0`; on `boot` disables zswap,
     THP, `page-cluster=0`, `sched_autogroup`, `swappiness=100`,
     `vfs_cache_pressure=150`, `dirty_writeback_centisecs=3000`.
     Verified live: `comp_algorithm` reads `lzo lzo-rle [lz4] zstd`.
   - `init_droidless_settings.sh`: idle/wakelock block (auto_time/zone off,
     wifi_wakeup/ble_scan off, network_avoid_bad_wifi off,
     low_power_trigger_level=0, bugreport_in_power_menu off, screensaver off,
     animation scales 0.5), applied before the trailing `exit 0`.
4. **SELinux / crashes:** `dmesg` and `logcat -b all -d` show 0 `avc: denied`
   lines on the running guest (`getenforce`=Enforcing) — nothing to clean.
   `0 FATAL EXCEPTION` in the crash buffer.

### Build

`systemd-run --unit=droidless-cf-build --collect --uid=system --gid=system
 --property=MemoryMax=infinity --property=CPUQuota=1200% --property=SupplementaryGroups=kvm
 .../bin/build_cuttlefish.sh` → `BUILD_EXIT=0` (10:24 wall).

### Boot / launch fix (round 8)

The relaunch initially failed `status=216/GROUP`:
`systemd-run --property=SupplementaryGroups=kvm,cvdnetwork` is parsed as ONE
group name (systemd splits `SupplementaryGroups` on spaces, not commas) and
no such group exists. `id system` already carries `kvm` and `cvdnetwork`, so
the unit was started without `SupplementaryGroups` (just `--uid=system
--gid=system --property=Environment=HOME=.../cf-host`, `-daemon=false`,
`-vm_manager=crosvm -memory_mb=3072 -start_webrtc=true`). Unit `droidless-cvd`
stayed `active`.

### Live metrics after boot

| metric | value |
|---|---:|
| `sys.boot_completed` | 1 |
| `ro.droidless.round` (`/vendor/build.prop`) | 8 |
| `loadavg` 1m (settled) | 0.07 (0.31 shortly after boot) |
| `ps -A \| wc -l` | 384 → 374 after settle (< 385) |
| `FATAL EXCEPTION` (crash buffer) | 0 |
| `avc: denied` (dmesg + logcat) | 0 |
| MemFree / MemTotal (`free -m`) | 168 / 2958 MB |
| package count | all 10 stripped packages absent |

### Partition images (after Round-8 build)

| image | bytes | MB |
|---|---:|---:|
| system.img | 683,323,392 | 651.7 |
| system_ext.img | 171,212,800 | 163.3 |
| product.img | 166,547,456 | 158.8 |
| vendor.img | 152,993,792 | 145.9 |

(round-7: system 688,357,376 → 683,323,392 = −5.0 MB; system_ext unchanged at
171,212,800; product/vendor unchanged.)

### Selftest — 19/19 PASS

`bin/droidless-selftest.sh --serial 0.0.0.0:6520`:

```
[PASS] boot_completed  sys.boot_completed=1
[PASS] ab_slot         ro.boot.slot_suffix=_a
[PASS] avb_state       verifiedbootstate=orange
[PASS] super_dynamic   dynamic_partitions=true, super present
[PASS] bootloader_unlocked ro.boot.flash.locked=0
[PASS] ab_partitions   vbmeta_a/b + boot_a/b present
[PASS] uboot           U-Boot 2024.01-g3494261ec900-ab11954557
[PASS] fatal_exceptions 0 FATAL EXCEPTION in crash buffer
[PASS] idle_load       loadavg1=0.07 (<0.5)
[PASS] task_count      tasks=384 (<385)
[PASS] bloat_absent    10 stripped packages absent
[PASS] essential_apps  10 essential packages present
[PASS] stripped_binaries 8 diagnostic binaries absent
[PASS] media_trimmed   ringtones=1 (<=3 kept)
[PASS] vndk_trimmed    no com.android.vndk.v3x.apex on /system_ext
[PASS] statsd_apex     com.android.os.statsd APEX mounted
[PASS] bluetooth_kept  com.android.bluetooth present (BT HAL)
[PASS] codename        ro.build.version.codename=VanillaIceCream
[PASS] customizer_tests customizer/test_server.py OK
---- 19/19 passed, 0 failed ----
```

### Customizer

- `server.py` catalog grew 82 → 85: added `zram-tuning`, `idle-io-hardening`,
  `idle-settings-hardening` (all `Safety=Safe`, keep by default; they map to the
  round-8 init blocks rather than denylist modules).
- `test_server.py` gained `test_round8_runtime_hardening_features_present_and_retained`;
  10 tests OK. `__pycache__` removed, `.gitignore` already covers it.
- Service restarted (`droidless-customizer.service`), `GET /` → 200,
  `/api/health` → `{"ok": true, "features": 85}`.

### Screenshots (fresh, unlocked)

- `screenshots/droidless-realdevice-home.png` (679,988 B) — QuickstepLauncher
  focused; `mCurrentFocus=com.android.launcher3/...QuickstepLauncher`.
- `screenshots/droidless-realdevice-settings.png` (90,507 B) — SettingsHomepageActivity
  focused.

### Repos pushed to @droidless

- `android_device_droidless_emu64x` — round-8 init/prop/denylist + screenshots.
- `android_build` — round-7 cts-shim `updatable_apex.mk` patch mirrored.
- NEW `android_packages_modules_Wifi`, `android_packages_modules_DeviceLock`,
  `android_packages_modules_RemoteKeyProvisioning`, `android_packages_modules_Virtualization`
  — apex `Android.bp` mirrors created and pushed.
- `droidless-customizer` — server/test updates.

### Carried forward to Round 9

- `com.android.virt.apex` is still 81 MB and is only needed for
  `framework-virtualization` in the boot classpath; a real cut means removing
  `com.android.virt` from `PRODUCT_APEX_BOOT_JARS` and the ART classpath fragment,
  not just from `PRODUCT_PACKAGES` (a denylist line is a no-op there).
- `webview.apk` (217 MB in product/app) remains the largest single product item.
- Cuttlefish boot still enumerates ~180 `[kworker/R-...]` threads; task count
  hovers 374–384 (limit 385) — a runtime `zram` mm_stat/`free` audit before
  further memory cuts.

---

## Round 9 — com.android.virt APEX payload trim + ro.droidless.* prop namespace fix

Round 9 took the two items Round 8 carried forward: the 81 MB `com.android.virt.apex`
and the `ro.droidless.round` prop that read EMPTY on a live booted device.

### 1. `com.android.virt.apex` payload trim (−52.5 MB of system.img)

`src/aosp/packages/modules/Virtualization/apex/Android.bp`: dropped the pVM payload
while keeping the APEX **registration**, `framework-virtualization` on the ART boot
classpath, `android.system.virtualmachine.res`, `file_contexts` and the
`com.android.virt-bootclasspath-fragment` intact (the classpath dependency is what
made a blunt removal unsafe in Round 8).

Removed from the APEX payload:

- `crosvm`, `virtmgr`, `virtualizationservice` (both `arm64` and `x86_64` arch blocks)
- `microdroid_kernel`, `microdroid_initrd_debuggable`, `microdroid_initrd_normal`,
  `microdroid_super.img`, `microdroid_vbmeta.img` (the 80 MB `filesystems:` microdroid images)
- `rialto_bin`, `android_bootloader_crosvm_aarch64` (arm64-only prebuilts)

Kept: `fd_server`, `vm`, `features_com.android.virt.xml`, `microdroid.json`,
`com.android.virt.init.rc`.

Result (measured, `stat -c %s`):

| artifact | before (Round 8) | after (Round 9) | delta |
|---|---:|---:|---:|
| `system/apex/com.android.virt.apex` | 81,018,880 | 2,871,296 | **−78,147,584 B (−74.5 MiB)** |
| `system.img` | 683,323,392 | 630,816,768 | **−52,506,624 B (−50.1 MiB)** |
| `system_ext.img` | 171,212,800 | 171,212,800 | 0 |
| `product.img` | 166,547,456 | 166,551,552 | +4,096 (prop block) |
| `vendor.img` | 152,993,792 | 152,993,792 | 0 |
| `super.img` | 7,516,192,768 | 7,516,192,768 | 0 (fixed 8 GiB sparse) |

`com.android.virt.apex` is no longer the largest APEX; the top of `/system/apex` is
now `com.android.i18n.apex` 41.4 MB, then `com.android.btservices.apex` 24.3 MB.
Mirrored to `repos/android_packages_modules_Virtualization/apex/Android.bp`.

### 2. `ro.droidless.round` — root cause was SELinux, not the build

Rounds 6-8 wrote `ro.droidless.*` through `PRODUCT_PROPERTY_OVERRIDES`, which lands
in `/vendor/build.prop`. init parses `/vendor/build.prop` under the **vendor**
context, and SELinux rejects system-owned `ro.*` keys there, so the value never
entered the property service. The file carried the line, so a shell grep looked
correct while `getprop` returned empty. Confirmed live:

```
E init: Do not have permissions to set 'ro.build.display.id' to '...' in
        property file '/vendor/build.prop': SELinux permission check failed
```

Fix: all `ro.droidless.*` diagnostics now ride `PRODUCT_PRODUCT_PROPERTIES`
(`/product/etc/build.prop`, parsed under the init context). The same fix moved the
other silently-dead tuning props (`ro.sys.fw.bg_apps_limit`, `ro.sys.fw.bg_cached_max`,
`ro.sys.fw.bg_empty_proc_delay`, `ro.activity_manager.max_cached_processes`,
`persist.traced.enable`, `persist.traced_perf.enable`,
`persist.device_config.global_settings.sys_traced`, `ro.statsd.enable`) out of the
vendor partition. `ro.hwui.use_buffer_age` / `ro.hwui.disable_scissor_opt` were
dropped (no reader on AOSP 15). No sepolicy file was changed — an earlier attempt to
declare a `droidless_prop` type hit `check_prop_prefix` for `/vendor/property_contexts`
and was reverted to plain `default_prop`.

Live readback on the booted guest:

```
ro.droidless.round=[9]          ro.droidless.footprint=[minimal]
ro.droidless.sim=[real_device]   ro.sys.fw.bg_apps_limit=[4]
ro.activity_manager.max_cached_processes=[16]
persist.traced.enable=[0]        ro.statsd.enable=[false]
debug.hwui.renderer=[skiaglthreaded]
```

### 3. Live metrics — booted, settled, then selftested

| metric | value |
|---|---:|
| `sys.boot_completed` | 1 |
| `ro.droidless.round` | **9** (first round it reads live) |
| `loadavg` 1m (settled) | 0.09 (0.33 right after boot) |
| `ps -A \| wc -l` | 384 (< 385 limit) |
| `FATAL EXCEPTION` in crash buffer | 0 |
| `avc: denied` (logcat all buffers) | 0 |
| `SELinux permission check failed` | 24 (down from 35; remaining are the base `droidless_base.mk` vendor overrides) |
| `zram0/mm_stat` | orig 95,653,888 / compr 30,117,554 / total 31,981,568 / pages 584 |
| `zram0/disksize` | 2,326,876,160 (2.17 GiB) |
| `zram0/comp_algorithm` | `lzo lzo-rle [lz4] zstd` (lz4 active) |
| `/proc/meminfo` | MemTotal 3,029,788 kB, MemAvailable 1,936,940 kB, Cached 1,996,912 kB |

### 4. Selftest — 19/19 PASS

`bin/droidless-selftest.sh --serial 0.0.0.0:6520`:

```
[PASS] boot_completed  sys.boot_completed=1
[PASS] ab_slot         ro.boot.slot_suffix=_a
[PASS] avb_state       verifiedbootstate=orange
[PASS] super_dynamic   dynamic_partitions=true, super present
[PASS] bootloader_unlocked ro.boot.flash.locked=0
[PASS] ab_partitions   vbmeta_a/b + boot_a/b present
[PASS] uboot           U-Boot 2024.01-g3494261ec900-ab11954557
[PASS] fatal_exceptions 0 FATAL EXCEPTION in crash buffer
[PASS] idle_load       loadavg1=0.09 (<0.5)
[PASS] task_count      tasks=383 (<385)
[PASS] bloat_absent    10 stripped packages absent
[PASS] essential_apps  10 essential packages present
[PASS] stripped_binaries 8 diagnostic binaries absent
[PASS] media_trimmed   ringtones=1 (<=3 kept)
[PASS] vndk_trimmed    no com.android.vndk.v3x.apex on /system_ext
[PASS] statsd_apex     com.android.os.statsd APEX mounted
[PASS] bluetooth_kept  com.android.bluetooth present (BT HAL)
[PASS] codename        ro.build.version.codename=VanillaIceCream
[PASS] customizer_tests customizer/test_server.py OK
---- 19/19 passed, 0 failed ----
```

### 5. Guardrails held

- Bluetooth HAL untouched (`GceEventReporter: Bluetooth` still satisfied).
- `ContactsProvider` still installed (Bluetooth PBAP).
- `com.android.os.statsd` APEX stays in `PRODUCT_APEX_BOOT_JARS` (stopped at runtime only).
- `ro.build.version.release` / `.codename` not overridden (`VanillaIceCream`).
- Cuttlefish `on fs` / `mount_all` / `vendor/etc/fstab.*` untouched.
- Launch unit still `SupplementaryGroups=kvm cvdnetwork` space-separated, `--uid=system --gid=system`.

### 6. Customizer

- `server.py` catalog 85 → 87: `virt-apex-payload-trim` and `product-prop-namespace`
  (both `Safety=Safe`, retain by default).
- `test_server.py` gained `test_round9_virt_apex_and_prop_namespace_features`;
  **11 tests OK**. `__pycache__` not committed.
- `droidless-customizer.service` restarted, `:8090` answers 200, 87 features.

### 7. Screenshots (fresh, unlocked, Round 9 image)

- `screenshots/droidless-realdevice-home.png` (680,492 B) — `mCurrentFocus=com.android.launcher3/.uioverrides.QuickstepLauncher`.
- `screenshots/droidless-realdevice-settings.png` (90,756 B) — `mCurrentFocus=com.android.settings/.homepage.SettingsHomepageActivity`.

### Carried forward to Round 10

- `webview.apk` (~217 MB in `product/app`) is now the single largest remaining item
  in the image; a trim there needs a `TrichromeLibrary`/WebView consumer check first.
- 24 residual `SELinux permission check failed` lines come from
  `device/droidless/droidless_base.mk` (brand/model/version-incremental/theme/etc.
  written via `PRODUCT_PROPERTY_OVERRIDES`); moving that block to
  `PRODUCT_PRODUCT_PROPERTIES` would silence the remaining init errors.
- `init_droidless.rc` `exec - system system -- /system/bin/init_droidless_settings.sh`
  fails with `no domain transition from u:r:init:s0` (the script's SELinux label is
  `system_file`); the privacy/doze Settings.Global keys only land when the script is
  run by hand as root. Fix path: declare a `droidless_settings` service domain +
  `file_contexts` entry, or run the script from `init.droidless.rc` as a `service`
  with `seclabel`.
- `task_count` sits at 383-384 against the 385 limit — the selftest threshold should be
  re-baselined before the next trim round or a small cut made (kworker count).

## Round 10

Round 10 boot-hardening verification on a fresh `-data_policy=always_create` Cuttlefish guest.

### Changes

- Replaced the failing init `exec` with a disabled, oneshot `droidless_settings` service running `/system/bin/sh /system/bin/init_droidless_settings.sh` in the existing `shell` domain, started at `sys.boot_completed=1`.
- Moved the remaining Droidless system-owned property overrides from `PRODUCT_PROPERTY_OVERRIDES` (`/vendor/build.prop`) to `PRODUCT_PRODUCT_PROPERTIES` (`/product/etc/build.prop`); `ro.build.version.release` and `ro.build.version.codename` remain untouched.
- Bumped `ro.droidless.round` from 9 to 10. Bluetooth HAL, ContactsProvider, statsd APEX boot-jar membership, and Cuttlefish `on fs`/`mount_all`/fstab paths were retained.

### Verification

- Build command used the required `systemd-run --unit=droidless-cf-build --uid=system --gid=system`; `logs/build-cuttlefish.exit`: `BUILD_EXIT=0`.
- Fresh boot: `sys.boot_completed=1`; `getprop ro.droidless.round` = `10`; `ro.build.version.release` = `14`, codename = `VanillaIceCream` (the pre-REL tree values were not overridden).
- Automatic settings service: kernel log shows `droidless_settings` started and exited status 0; no manual script invocation was used. Verified `device_idle_constants` is populated with the Round-5/6 tuning, `wifi_scan_always_enabled=0`, `captive_portal_mode=0`, and `adaptive_battery_management_enabled=0`.
- Residual init property SELinux errors: before **24**, after **0** (`grep -c 'SELinux permission check failed'` in fresh `kernel.log`). Init script transition errors: **0**.
- Crash buffer: **0** `FATAL EXCEPTION`.
- Selftest: **19/19 PASS**, exit code 0. An immediate post-boot run hit 17/19 because loadavg1=0.56 and tasks=411; after settling, the rerun passed with loadavg1=0.16 and tasks=369. No thresholds were altered.

```text
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                          verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              kernel.log: U-Boot 2024.01-g3494261ec900-ab11954557 
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.16 (<0.5)
  [PASS] task_count                         tasks=369 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  8 diagnostic binaries absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 19/19 passed, 0 failed ----
```

### WebView / customizer

`/product/app/webview/webview.apk` remains installed (226,840,714 bytes) and `dumpsys webviewupdate` reports `com.android.webview` version `124.0.6367.219`, two relros started/finished, preferred and valid. No trim was applied. Customizer `server.py`, `index.html`, and `test_server.py` are synchronized; `python3 test_server.py` passes all **12** tests; service restarted and `/api/health` returns `{"ok":true,"features":87}`. Python `__pycache__` is excluded from version control.

### Screenshots

Fresh unlocked screenshots: `screenshots/droidless-realdevice-home.png` and `screenshots/droidless-realdevice-settings.png`.

### Round-11 handoff

Re-check idle CPU/RSS after the fresh-data boot settles; investigate only safe, measured consumers. Preserve Bluetooth HAL/PBAP ContactsProvider, statsd APEX boot jars, and the Cuttlefish first-stage mount chain.


## Round 11

Round 11 footprint trimming and boot-hardening verification on the corrected fresh Cuttlefish image.

### Changes

- Raised `ro.droidless.round` from 10 to 11.
- Trimmed seven standalone test and diagnostic binaries: `iperf3`, `schedtest`, `trace_redactor`, `strace`, `tombstone_producer`, `aidl_lazy_test_server`, and `aidl_lazy_cb_test_server`.
- Added a Round 11 customizer feature and regression test for those seven utilities.
- Corrected the UWB init rule to stop the real `vendor.uwb_hal` service at late start and whenever init starts it again.
- Added regression checks for the round marker, boot-applied automatic settings, and zero SELinux permission-check failures.

### Build and boot

- The corrected RC was first checked with the host init verifier: `HOST_INIT_VERIFIER=0`.
- Rebuilt with `systemd-run --unit=droidless-cf-build --uid=system --gid=system`; `logs/build-cuttlefish.exit`: `BUILD_EXIT=0`.
- Relaunched the fresh image as `system:system` with supplementary groups `kvm cvdnetwork`.
- Fresh image boot ID: `495bfcd9-75c2-43d4-8f14-7f3c73b465d1`. `sys.boot_completed=1`; `ro.droidless.round=11`; `ro.build.version.codename=VanillaIceCream`; release value left as tree value `14`.
- Guest `/product/etc/init/init.droidless.rc` SHA-256 matches both source copies: `3a3c1452cdd6ffda568fab51cbe8e2ece7e2256daf7adb774f4ce27b7bc6b05c`.
- `vendor.uwb_hal` is `stopped` after boot; no UWB process is running. Boot-to-screen sample in the settled audit is `13009 ms`.
- Crash buffer: `0` `FATAL EXCEPTION`; kernel audit: `0` `SELinux permission check failed`.

### Self-test

`bin/droidless-selftest.sh --serial 0.0.0.0:6520` passed **22/22** with exit code 0 after the corrected image settled. Clickable text excerpt:

```text
droidless-selftest: serial=0.0.0.0:6520
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                          verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              U-Boot 2024.01-g3494261ec900-ab11954557
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.18 (<0.5)
  [PASS] task_count                         tasks=376 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  8 diagnostic binaries absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] round_marker                       ro.droidless.round=11 (>=11)
  [PASS] auto_settings                      wifi_scan_always_enabled=0 captive_portal_mode=0
  [PASS] selinux_boot_audit                 kernel.log: 0 SELinux permission check failed
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 22/22 passed, 0 failed ----
```

The earlier post-boot sample failed `task_count` transiently; after settling the unchanged `tasks < 385` check passed. No threshold was altered.

### Customizer and screenshots

- Customizer catalog adds `cf-test-utilities`; `python3 -B test_server.py -q` passes **13** tests.
- `/api/health` reports `{"ok":true,"features":88}`.
- Fresh UI evidence: `screenshots/droidless-realdevice-home-round11.png` and `screenshots/droidless-realdevice-settings-round11.png`; both are 720×1280 rendered screens with no crash or blank dialog.

### Guardrails held

- Bluetooth HAL, ContactsProvider PBAP provider, `com.android.os.statsd` APEX boot-jar membership, Cuttlefish `on fs` / `mount_all` / `vendor/etc/fstab.*`, and `webview.apk` were retained.
- The required `ro.build.version.release` / `ro.build.version.codename` edit was not made.


## Round 12

Round 12 UI, power/background, safe footprint, customizer and device validation. The source documentation is shared verbatim with `repos/android_device_droidless_emu64x/real-device-sim.md`.

### Changes

- Raised `ro.droidless.round` to 12 while retaining the existing `PRODUCT_PRODUCT_PROPERTIES` continuation style and not overriding either Android release or codename properties.
- Set all three window animation scales to `0.5`, disabled cross-window blur for SwiftShader, kept location disabled through the per-user LocationManager switch, and disabled open-network notifications.
- Removed the optional `com.google.emulated.camera.provider.hal.fastscenecycle` APEX and Cuttlefish's NFC/UWB overlay modules. Added unavailable NFC/UWB feature declarations for this profile and stopped the runtime NFC/UWB services. The standard camera provider, Bluetooth feature/HAL, ContactsProvider and `com.android.os.statsd` boot-jar APEX remain installed.
- Updated the customizer to represent locked Round-12 firmware defaults and the new Cuttlefish radio/camera options; expanded tests to cover those options and prevented edits to fixed properties.

### Build and boot

- Build command used the required `systemd-run --unit=droidless-cf-build --uid=system --gid=system` identity. `logs/build-cuttlefish.exit` contains `BUILD_EXIT=0`.
- Launched Cuttlefish under the required `systemd-run --unit=droidless-cvd --collect --uid=system --gid=system --property=MemoryMax=infinity --property="SupplementaryGroups=kvm cvdnetwork"` configuration; `droidless-cvd` remains active.
- Device `0.0.0.0:6520`: `sys.boot_completed=1`, `ro.droidless.round=12`, SDK 35, slot `_a`, two A/B slots, dynamic super present, `ro.boot.flash.locked=0`, AVB verity and verification enabled, verified boot state `orange`, vbmeta digest `d4997f2aa52767b0d7502af79eab67003667802e333853c5e772bbce3daa068e`.
- U-Boot 2024.01 (`U-Boot 2024.01-g3494261ec900-ab11954557`) is present in the captured kernel boot log. Devcheck confirmed `vbmeta_a`, mounted `/product` and `/vendor`, and mounted logical APEX partitions. Cuttlefish reports its bootloader name as `unknown`; no separate host U-Boot bootloader readback is exposed by the guest.
- Fresh event-log milestones: `boot_progress_start=15930 ms`, preload start/end `16473/17010 ms`, system run `17281 ms`, Package Manager ready `26034 ms`, Activity Manager ready `27916 ms`, screen enable `28720 ms`, boot animation done `29293 ms`. Round-11 baseline boot-animation completion was `22686 ms`; Round 12 was `6607 ms` later.
- After settling, self-test passed **26/26**, exit status 0, with `tasks=365 (<385)`, load average 0.15 and zero fatal exceptions. `droidless-devcheck.sh` ran successfully; it prints a guest `avbctl` footer error (`Error loading footer from partition 'boot_a'`) even though separate `get-verity` and `get-verification` checks both positively report enabled. Boot verification is evidenced by `verifiedbootstate=orange`, the booted vbmeta digest, active slot and successful AVB reads, not that footer-helper line.
- Live effective UI/background reads: animation scales `0.5,0.5,0.5`, blur disabled (`cmd window disable-blur` reports false), user-0 location off, open-network notifications `0`, and automatic sync `u0=false`.
- The live runtime reports `ro.build.version.release=14`, `ro.build.version.codename=VanillaIceCream`, and SDK `35`. No release/codename override was made. Treat the Android 15 release-label discrepancy as unresolved; do not claim the runtime release property is 15.

### Before / after evidence

Standalone image byte counts are recorded from the captured inventory files below. `super.img` in `images-built` is the compact partition-allocation input; `images` records the fixed-size 7,516,192,768-byte Cuttlefish disk image.

| Image | Round-11 baseline | Round-12 built | Delta |
|---|---:|---:|---:|
| `super.img` fixed Cuttlefish disk | 7,516,192,768 | 7,516,192,768 | 0 |
| `super.img` compact build allocation input | not recorded | 1,119,634,184 | n/a |
| `system.img` | 630,140,928 | 630,140,928 | 0 |
| `system_ext.img` | 171,192,320 | 171,192,320 | 0 |
| `product.img` | 166,039,552 | 166,027,264 | -12,288 |
| `vendor.img` | 152,993,792 | 146,694,144 | -6,299,648 |

Round-11 quick metrics sample: `ps -A | wc -l`=371 rows; summed RSS=4,346,048 KB; `MemFree=151,144 KB`, `MemAvailable=1,922,432 KB`, CPU `3.1% TOTAL`. The separate baseline `ps -A -o PID,RSS,NAME` snapshot contains 368 process lines and sums to 4,341,580 KB. Round-12 launcher metrics sample: `ps -A | wc -l`=369 rows; summed RSS=4,223,364 KB; `MemFree=160,036 KB`, `MemAvailable=1,908,112 KB`, CPU `3.7% TOTAL`. This sample's summed RSS is 122,684 KB (2.8%) below the baseline metrics sample, while `MemAvailable` is 14,320 KB lower. These samples are taken at different times; RSS is not physical-memory usage and CPU samples cover different idle intervals. A separate nearby Round-12 process snapshot contains 366 process lines and sums to 4,237,220 KB. The final publication-time self-test separately reported 365 tasks and load average 0.15. Raw snapshots are in `audit/r12/before/` and `audit/r12/after/launcher/`.

The previous quick Round-12 capture also measured 369 process rows / 368 tasks, RSS 4,223,364 KB and boot ID `68fa9fc6-7d42-4a21-8b05-9c26d1ec8d0f`; the final publication-time self-test freshly reported 365 tasks and 0.15 load. Exact snapshots are preserved in `audit/r12/before/` and `audit/r12/after/`.

### Self-test output

```text
droidless-selftest: serial=0.0.0.0:6520
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                          verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              kernel.log: U-Boot 2024.01-g3494261ec900-ab11954557
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.15 (<0.5)
  [PASS] task_count                         tasks=365 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  8 diagnostic binaries absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] round_marker                       ro.droidless.round=12 (>=12)
  [PASS] auto_settings                      wifi_scan_always_enabled=0 captive_portal_mode=0
  [PASS] selinux_boot_audit                 kernel.log: 0 SELinux permission check failed
  [PASS] ui_defaults                        animations=0.5x, window blur off
  [PASS] background_defaults                location off (u0), open network notifications off
  [PASS] radio_features                     Bluetooth retained, NFC and UWB not advertised
  [PASS] camera_variant                     standard provider only, no fastscenecycle
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 26/26 passed, 0 failed ----
```

### Customizer and screenshots

`python3 -B test_server.py` passed **16 tests**. `droidless-customizer.service` is active and `/api/health` returned `{"ok": true, "features": 93}`. `__pycache__` is excluded from the customizer commit.

Fresh, unlocked launcher and Settings screen captures are both 720×1280. `screenshots/droidless-realdevice-home.png`: 666,470 bytes; `screenshots/droidless-realdevice-settings.png`: 90,749 bytes. Identical copies are under `repos/android_device_droidless_emu64x/screenshots/`; SHA-256 values: home `9f036df87c2a65616ff8063fafdeba13027941f59663e5a272a3e8be48bd6919`, Settings `e01afd599b0af390c433cb36c92e516faab4d5610980faf072607c6b9caea214`.

### Round-13 handoff

- Resolve why this SDK-35 `VanillaIceCream` runtime still reads release `14` while preserving `ro.build.version.codename=REL` and AOSP's derived-classpath requirements; establish the product-correct source of the release property before any change.
- Profile the slower 29,293 ms boot-animation milestone against the 22,686 ms baseline, isolating Package Manager timing and first-stage image mount time before further cuts.
- Re-sample idle CPU and `/proc/meminfo` after matched settle intervals. Do not interpret RSS-sum decreases as physical-memory gains.
- Keep the standard camera provider, Bluetooth and Contacts/PBAP, statsd boot-jar membership, WebView, and Cuttlefish `on fs` / `mount_all` / `vendor/etc/fstab.*` intact. Keep current NFC/UWB stops unless a measured Cuttlefish feature requires the absent radios.
- Continue running both the settled self-test and devcheck, and report devcheck's `avbctl` boot-footer warning separately from the successful live AVB state reads.

## Round 13

### Build and change

- Built the `droidless_cf_x86_64_phone` Cuttlefish product with the required `system:system` build identity and `kvm cvdnetwork` supplementary groups. `/var/lib/vz/droidless/logs/build-cuttlefish.exit` records `BUILD_EXIT=0`.
- Bumped `ro.droidless.round` to `13` and set `PRODUCT_SYSTEM_SERVER_COMPILER_FILTER := speed`. Kept the AOSP pre-REL codename `VanillaIceCream`, SDK 35, Bluetooth, ContactsProvider, statsd boot-jar membership, WebView, standard camera provider and Cuttlefish first-stage mount configuration intact.
- Exposed the system-server compiler filter as a read-only fixed item in the Cuttlefish Customizer, reflecting the literal product assignment rather than claiming a measured boot improvement.

### Boot results

| Event (milliseconds from `boot_progress_start`) | Round 12 | Round 13, first boot | Round 13, later reboot |
|---|---:|---:|---:|
| `boot_progress_start` (raw value) | 15,930 | 19,846 | 3,073 |
| `boot_progress_preload_start` | 16,473 | 20,394 | 3,885 |
| `boot_progress_preload_end` | 17,010 | 20,911 | 4,373 |
| `boot_progress_system_run` | 17,281 | 21,338 | 4,808 |
| `boot_progress_pms_start` | 24,455 | 28,470 | 5,045 |
| `boot_progress_pms_system_scan_start` | 25,244 | 29,302 | 5,096 |
| `boot_progress_pms_data_scan_start` | 25,970 | 30,054 | 5,462 |
| `boot_progress_pms_scan_end` | 25,972 | 30,056 | 5,464 |
| `boot_progress_pms_ready` | 26,034 | 30,119 | 5,635 |
| `boot_progress_ams_ready` | 27,916 | 31,924 | 6,634 |
| `boot_progress_enable_screen` | 28,720 | 32,614 | 7,522 |
| `sf_stop_bootanim` / `wm_boot_animation_done` | 29,293 | 33,182 | 12,804 |

- The first Round-13 boot measured 33.182 s, 3.889 s slower than Round 12 and above the <22 s goal. The later guest reboot reached the same two boot-animation events at 12.804 s; its origin was 3.073 s after the recorded event-log time, so do not treat that as a directly comparable cold-boot timing. The later sample is evidence for that reboot only, not proof that the optimization reliably met the goal. The compiler-filter setting's effective preopt artifact change was not independently established.
- After settling, the later guest remained on boot ID `21660989-0808-4c56-a30c-34cafe4a6c8f`, `sys.boot_completed=1`, round `13`, boot animation stopped, with live `system_server` PID 784, SystemUI PID 1026 and Launcher3 PID 1408. The crash buffer was empty after the settled checks.

### Settled device and memory

- Round-12 launcher sample (`audit/r12/after/launcher/meminfo`): `MemTotal=3,029,788 kB`, `MemFree=160,036 kB`, `MemAvailable=1,908,112 kB`, `Active=1,557,452 kB`, `Inactive=921,592 kB`, `SwapTotal=2,272,336 kB`, `SwapFree=2,222,160 kB`; `ps -A | wc -l` returned 369 rows. This was an earlier launcher sample; its settle interval was not recorded alongside the capture.
- Round-13 settled reboot sample (`audit/r13/recheck/memory`): `MemTotal=3,029,784 kB`, `MemFree=673,548 kB` (about 658.7 MiB), `MemAvailable=1,935,504 kB`, `Active=1,250,156 kB`, `Inactive=637,692 kB`, `SwapTotal=2,272,332 kB`, `SwapFree=2,185,292 kB`; `zram0/mm_stat=88317952 27515781 29495296 0 29495296 361 0 241 249`. After the later self-test, `ps -A | wc -l` returned 364 rows. Round 13's memory and process samples are not a matched-condition improvement claim over Round 12.
- Round-13 image sizes from `audit/r13/after/images`: `system.img` 663,109,632 bytes; `system_ext.img` 171,192,320; `product.img` 166,027,264; `vendor.img` 146,694,144; fixed-size `super.img` 7,516,192,768; `boot.img` and `vendor_boot.img` 67,108,864 each; `init_boot.img` 8,388,608; `userdata.img` 2,568,492. These are artifact sizes, not guest RAM use.

### Verification and UI

- The first Round-13 trial's self-test was **25/26**, with one native diagnostic `grep` SIGSEGV in the crash buffer (`audit/r13/trial/crash`, `audit/r13/trial/selftest`). A later, insufficiently settled run was 24/26: task count 426 against the existing `<385` threshold, plus the then-failing Customizer regression test (`audit/r13/recheck/selftest`). After repairing the product-file reader and settling, final self-test output was **26/26 passed, 0 failed**; task count was 364 and `customizer_tests` passed. The old diagnostic crash remains historical evidence; the later reboot's crash buffer was empty.
- `cd /var/lib/vz/droidless/customizer && python3 -B test_server.py`: 17 tests, `OK`. The active `droidless-customizer` service and Cuttlefish service were active during final verification. `droidless-devcheck.sh` exited 0, but its `avbctl` helper emitted a boot-partition-footer error; separate `avbctl get-verity` and `get-verification` calls returned enabled on slot `_a`. Fastboot flashing, recovery, and slot switching remain untested.
- Fresh unlocked home and Settings screenshots are in `screenshots/droidless-realdevice-home.png` and `screenshots/droidless-realdevice-settings.png`, and mirrored in the device repository. The pairs were byte-identical and visually checked for rendered Launcher3 and Settings.

### Round 14 handoff

- Establish repeatable boot-event timing with aligned event origins and equivalent Cuttlefish state; investigate the first Round-13 33.182 s result before claiming a cold-boot improvement. Preserve the separate 12.804 s reboot sample and its origin caveat.
- Verify effective system-server dexpreopt compiler-filter output against the prior build; a product assignment and runtime property alone do not establish changed preopt artifacts.
- Compare physical memory and zram using matched settle intervals and UI focus; do not substitute RSS totals for `/proc/meminfo`.
- Preserve Bluetooth, contacts/PBAP dependencies, statsd boot jars, WebView, the standard camera provider and first-stage mounts. Keep the pre-REL `VanillaIceCream` codename; do not force release `15` or codename `REL` in this SDK-35 tree.
- Investigate why the native `grep` diagnostic faulted during the original trial, even though the final self-test passed after a later reboot; keep the historical 25/26 record.

## Round 14

### Changes and build

- Bumped the existing `PRODUCT_PRODUCT_PROPERTIES` value in place to `ro.droidless.round=14`; Android's SDK-35 pre-REL `VanillaIceCream` codename and release remain unchanged.
- Removed only the OpenThread full-device test CLI (`ot-cli-ftd`, 603,672 bytes), and `start_with_lockagent`, which also pulls in unused lockagent crash/runtime payloads: `lockagent_crasher` (256,624), wrapper (208), `lockagent.jar` (9,216), fsv metadata (8,192), and `liblockagent.so` (1,014,552). Total removed staged bytes: 1,892,464. Kept the OpenThread control CLI (`ot-ctl`), system lock behavior, AVB/bootctl, Bluetooth HAL, ContactsProvider, statsd APEX and boot-JAR membership, WebView, standard camera provider, Cuttlefish first-stage mounts, and vendor fstab plumbing. No media.metrics service change was made; it is a compiled mediametrics process, not an init service named `media.metrics`.
- Updated the Customizer to display Round 14, expose lock-agent/OpenThread test-tool toggles, and validate the actual ART OAT 244 key/value store in `services.odex` rather than trusting the Make variable. The byte parser requires the versioned OAT header within the first 81,920 bytes, bounded store length, NUL-terminated unique key/value pairs and `compiler-filter=speed`. Unit tests cover valid speed, speed-profile, malformed/truncated stores, duplicate keys, bad OAT version and fixed read-only behavior.
- Fixed `droidless-devcheck.sh` and mirrored it in `tools/`: read boot-control and AVB status with `su 0` only on debuggable images, report active and validate current slot, suffix, successful status, AVB verity and verification, emit clean text/JSON, and return nonzero on unavailable or inconsistent state. No adbd state or slot metadata is changed.
- Build run as `system:system` via `systemd-run`; `/var/lib/vz/droidless/logs/build-cuttlefish.exit` contains `BUILD_EXIT=0`. Fresh Cuttlefish launch used `--property="SupplementaryGroups=kvm cvdnetwork"` for both final boots.

### Boot and device verification

- First final-image guest: SDK `35`, round `14`, `sys.boot_completed=1`, boot ID `078791ad-6094-4c01-bd87-f28266d7db2e`, `system_server` PID `803`, launcher PID `1918`, slot `_a`, active/current boot slot `0`, slot `_a` marked successful. Dynamic partitions and `super` remain present; no `FATAL EXCEPTION` entries in the final crash buffer.
- OAT artifact: `/system/framework/oat/x86_64/services.odex`, OAT magic `oat\n244`, compiler-filter entry `speed`; SHA-256 `1c18cf402f866aa3e8963c16c8ae46cbf4619819b3dca207203d2ea8318334f6`. This confirms Round 13's preopt setting took effect; hash equals the Round-13 artifact, so Round 14 did not alter dexpreopt output.
- Final settled self-test: **26/26 PASS**, exit 0; `idle_load=0.11 (<0.5)`, `task_count=374 (<385)`, zero fatal exceptions. One earlier post-boot sample was 24/26 (load 2.00, 431 tasks); a 25/26 sample still had 432 tasks; the later stable retry passed 26/26 at load 0.13/380 tasks, and the last retry on that boot passed 26/26 at load 0.11/374 tasks. Preserve the transient failures in `audit/r14/after/`.
- `droidless-devcheck.sh` text and JSON both exited 0 with empty stderr: AVB verity and verification enabled on `_a`; current/active slot `0`; suffix `_a`; slot-successful `1`; JSON `healthy=true`. Verified-boot state remains `orange` on this unlocked development guest. Fastboot flashing, recovery and slot switching were not exercised.

### Matched fresh boots

The Round-13 Settings sample was already warm and is excluded from the runtime comparison. Control is the pre-trim Round-14 build; final and repeat use the corrected image. All three had Launcher3 focused after at least 120 seconds following boot completion. Guest uptime windows (seconds): 32.12–155.94, 31.55–155.30, 28.18–157.70. The boot ID and system_server PID stayed stable within each window.

| Measurement | Control | Final | Repeat |
|---|---:|---:|---:|
| MemTotal (kB) | 3029784 | 3029788 | 3029788 |
| MemFree (kB) | 147604 | 160272 | 188288 |
| MemAvailable (kB) | 1934408 | 1942244 | 1920388 |
| Cached (kB) | 1976520 | 1968568 | 1920812 |
| Active (kB) | 1561396 | 1527628 | 1560148 |
| Inactive (kB) | 912552 | 932116 | 868424 |
| SwapTotal (kB) | 2272332 | 2272336 | 2272336 |
| SwapFree (kB) | 2176844 | 2176336 | 2176336 |
| boot_progress_start (ms) | 15485 | 18616 | 13102 |
| boot_progress_preload_start (ms) | 15983 | 19070 | 13532 |
| boot_progress_preload_end (ms) | 16479 | 19607 | 14022 |
| boot_progress_system_run (ms) | 16904 | 20036 | 14473 |
| boot_progress_pms_start (ms) | 24355 | 20248 | 21510 |
| boot_progress_pms_system_scan_start (ms) | 25220 | 21109 | 22274 |
| boot_progress_pms_data_scan_start (ms) | 26062 | 21934 | 22990 |
| boot_progress_pms_scan_end (ms) | 26064 | 21936 | 22991 |
| boot_progress_pms_ready (ms) | 26131 | 22001 | 23053 |
| boot_progress_ams_ready (ms) | 28106 | 28243 | 25049 |
| boot_progress_enable_screen (ms) | 28760 | 28875 | 25818 |
| wm_boot_animation_done (ms) | 29391 | 29497 | 26374 |

zram0/mm_stat (kernel order, first three values in bytes):

- control: `97599488 30754510 32665600 0 32665600 590 0 300 300`
- after: `98054144 30704946 32407552 0 32407552 574 0 304 304`
- repeat: `98050048 30852262 32681984 0 32681984 615 0 330 330`

MemAvailable moved in both directions; boot milestones varied across identical images. No reproducible RAM or boot-time gain established.

### Image lengths in bytes

Post-launch file lengths, comparing Round 13 with the final build. Excludes the control’s pre-launch sparse super representation. system.img shrank by 1,069,056 bytes.

| File | Round 13 | Round 14 |
|---|---:|---:|
| boot.img | 67108864 | 67108864 |
| dtb.img | 11 | 11 |
| init_boot.img | 8388608 | 8388608 |
| odm.img | 479232 | 479232 |
| odm_dlkm.img | 348160 | 348160 |
| product.img | 166027264 | 166027264 |
| ramdisk.img | 2838980 | 2838980 |
| super.img | 7516192768 | 7516192768 |
| super_empty.img | 5488 | 5488 |
| system.img | 663109632 | 662040576 |
| system_dlkm.img | 6991872 | 6991872 |
| system_ext.img | 171192320 | 171192320 |
| system_other.img | 720896 | 720896 |
| userdata.img | 2568492 | 2568492 |
| vbmeta.img | 65536 | 65536 |
| vbmeta_system.img | 65536 | 65536 |
| vbmeta_system_dlkm.img | 65536 | 65536 |
| vbmeta_vendor_dlkm.img | 65536 | 65536 |
| vendor-bootconfig.img | 221 | 221 |
| vendor.img | 146694144 | 146694144 |
| vendor_boot-debug.img | 18182144 | 18184192 |
| vendor_boot-test-harness.img | 18184192 | 18184192 |
| vendor_boot.img | 67108864 | 67108864 |
| vendor_dlkm.img | 1060864 | 1060864 |
| vendor_ramdisk-debug.img | 18171899 | 18171912 |
| vendor_ramdisk-test-harness.img | 18172283 | 18172296 |
| vendor_ramdisk.img | 17919481 | 17919494 |

Repeat boot `99369c38-7f3c-465a-b007-19a7d031d990`, PID 802: 24/26 then 25/26 while first-boot load and tasks subsided; **26/26** at 351 s uptime (load 0.18, 376 tasks). No threshold changes. Empty crash buffer, both devcheck modes passed without stderr. The guest services.odex hash matched the staged artifact (57,136,512 bytes; header offset 16,384).

### Customizer and screenshots

- `python3 -B test_server.py`: **19 tests, OK**. Active `droidless-customizer.service`; `/api/health` returned `{"ok": true, "features": 97}`. No bytecode files tracked.
- Fresh unlocked 720×1280 Launcher3 and Settings captures are saved as `screenshots/droidless-realdevice-home.png` and `screenshots/droidless-realdevice-settings.png`; byte-identical copies are in `repos/android_device_droidless_emu64x/screenshots/`. SHA-256 home `7b37bf57516a5f26107a6f1fd9e7c03907d0e0a4c1705bcf0f04c52a3299193e`; Settings `12aacb3fdfbe18d5c2202df7f22bc044a47fed4e18b34150cb5ea363d3c9065e`. Visually verified both render nonblank Android UI.
- Raw test output, event logs, `/proc/meminfo`, zram counters, image sizes, focus, screenshots and devcheck JSON/text are preserved under `audit/r14/`.

### Round-15 handoff

- Use repeatable paired cold boots with aligned event origins and the same home focus; Round-13 baseline here is a later reboot, not a comparable fresh boot.
- Compare memory only after matched settle intervals and matching focus; repeat more than once before attributing process/task variance to the small debug-tool trim.
- Keep the versioned OAT parser regression cases and devcheck's `su 0`-only debug path. Continue preserving AVB/A-B, Bluetooth, PBAP contacts, statsd boot jars, WebView, standard camera provider, first-stage mounts and fstab.
- Keep `VanillaIceCream`/SDK 35 as-is; do not force `ro.build.version.release=15` or `ro.build.version.codename=REL` without resolving `derive_classpath` behavior.
- Fastboot flashing/recovery/slot switching remain untested.

## Round 15

U-Boot fastboot and Virtual A/B (2026-12-31 UTC)

### Build and measured footprint

`droidless_cf_x86_64_phone-trunk_staging-userdebug`, VanillaIceCream / SDK 35. Built as system:system with `systemd-run --unit=droidless-cf-build --uid=system --gid=system`; `logs/build-cuttlefish.exit`: `BUILD_EXIT=0` (05:50 build log). Started `droidless-cvd` as system:system with `MemoryMax=infinity` and `SupplementaryGroups=kvm cvdnetwork`. The only product property edit changes the existing `PRODUCT_PRODUCT_PROPERTIES` round marker to 15. No platform release, codename, init, fstab, HAL, camera, WebView, ContactsProvider or APEX change. The statsd APEX remains mounted and init.svc.statsd is stopped.

The pre-build scan found large /system APEX and framework trees (176996 and 152044 KiB visible to shell), Settings/SystemUI/Quickstep on system_ext, LatinIME (13084 KiB directory) and Contacts (7816 KiB) on product beyond WebView, and Vulkan and audio APEXes on vendor (41344 and 10224 KiB). Kept them for compatibility. Removed only userdebug `tracepath`, `tracepath6` and `traceroute6` through the shared module denylist. Verified all three files before and their absence after. The shared denylist can also affect the emulator target, which was not built here. These were shell commands, not daemons. No runtime savings claimed.

| Measurement | Round 14 live baseline | Round 15 after continue |
|---|---:|---:|
| system.img bytes | 662040576 | 662016000 |
| system_ext.img bytes | 171192320 | 171192320 |
| product.img bytes | 166027264 | 166027264 |
| vendor.img bytes | 146694144 | 146694144 |
| super.img logical bytes | 7516192768 | 7516192768 |
| /system KiB, su 0 du -sk | 636800 | 636776 |
| /system_ext KiB | 164120 | 164120 |
| /product KiB | 159112 | 159112 |
| /vendor KiB | 141424 | 141424 |
| pm list packages lines | 90 | 90 |
| ps -A lines including header | 366 | 381 |
| MemAvailable kB | 1954796 | 1927696 |

System image decreased by 24576 bytes (24 KiB). HOME requested for both samples. The previous guest and final boot were not age matched; process and RAM readings are snapshots, not evidence of a speedup. Final metrics at 562.03 s uptime, Quickstep focused, boot ID `3b496b26-fd6e-4297-8928-872d83c32122`, system_server 782 unchanged since boot completion. `sys.boot_completed=1`, `ro.droidless.round=15`, zero `FATAL EXCEPTION` matches in all logcat buffers.

### Non-destructive fastboot path

`cf-host/bin/fastboot` 35.0.1-eng.system.00000000.000000. After `adb reboot bootloader`, the shared 6520 proxy changed modes but its fastboot target referenced missing `cvd-ebr`. Localhost TCP reset, bounded probes timed out (124). U-Boot logged the guest link-local address. Direct Ethernet tap TCP 5554 succeeded. No host network changes, flash, erase, AVB changes or set_active. Enter and leave bootloader explicitly; the standalone checker only issues getvar. The endpoint below is instance-specific.

```sh
export FASTBOOT="$PWD/cf-host/bin/fastboot"
export FASTBOOT_SERIAL='tcp:[fe80::21a:11ff:fee1:cf00%cvd-etap-01]:5554'
bin/droidless-devcheck.sh --bootloader
timeout 7 "$FASTBOOT" -s "$FASTBOOT_SERIAL" continue
```

Bootloader checker exit 0, stderr 0 bytes. The first parser treated unsupported replies as invalid because this fastboot client can return zero with a remote FAILED message. The corrected parser was re-tested in U-Boot. Actual output followed by continue:

```text
current-slot: a
is-userspace: no
slot-count: unsupported (Variable not implemented)
unlocked: unsupported (Variable not implemented)
is-logical:system_a: unsupported (Variable not implemented)
is-logical:system_b: unsupported (Variable not implemented)
Resuming boot                                      OKAY [  0.000s]
Finished. Total time: 0.000s
```

Android returned normally. `bootctl` reported two boot slots: current/active 0 (_a), bootable 1 and successful 1. Slot 1 (_b) bootable flag 1 (exit 0), successful 0 (exit 70). This does not establish that B can boot. `lpdump --slot=0`: virtual_ab_device, metadata v10.2, three metadata slots (not boot slots), 16 logical entries. system_a spans sectors 0..1292999; system_b only 0..1407. product_b, system_ext_b and vendor_b have no extents. Devcheck verifies paired names, not inactive image completeness. Android reports unlocked/orange separately from enabled verity and verification flags. U-Boot did not answer the lock variable.

### Settled checks

At least 120 s after boot completion. Earlier samples across boots: 25/26 at 420, 423 and 388 tasks; 24/26 at 386 with load 0.50; 25/26 at 386 with load 0.33. Unchanged test thresholds. Final settled selftest exit 0, zero stderr:

```text
droidless-selftest: serial=0.0.0.0:6520
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                          verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              kernel.log: U-Boot 2024.01-g3494261ec900-ab11954557
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.30 (<0.5)
  [PASS] task_count                         tasks=382 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  8 diagnostic binaries absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] round_marker                       ro.droidless.round=15 (>=13)
  [PASS] auto_settings                      wifi_scan_always_enabled=0 captive_portal_mode=0
  [PASS] selinux_boot_audit                 kernel.log: 0 SELinux permission check failed
  [PASS] ui_defaults                        animations=0.5x, window blur off
  [PASS] background_defaults                location off (u0), open network notifications off
  [PASS] radio_features                     Bluetooth retained, NFC and UWB not advertised
  [PASS] camera_variant                     standard provider only, no fastscenecycle
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 26/26 passed, 0 failed ----
```

Devcheck normal, `--json` and `--fastboot` exited 0 with zero stderr. JSON healthy=true. The normal Android mode is separate from the standalone TCP bootloader mode. Normal output through the super check:

```text
================ droidless-devcheck ================
-- device ---
product                      droidless
build                        droidless-v15.0-UNOFFICIAL
bootloader                   unknown
boot_completed               1

-- A/B slots ---
ro.boot.slot_suffix          _a
bootctl get-number-slots     2
current slot bootable        1
ro.boot.flash.locked         0
bootctl get-current-slot     0
bootctl get-active-boot-slot 0
bootctl get-suffix           _a
is-slot-marked-successful    1
slots present                a b

-- AVB / verified boot ---
ro.boot.verifiedbootstate    orange
ro.boot.vbmeta.digest        da5a0baff7635957ab6b7e94651edffb...
avbctl get-verity            verity is enabled on slot with suffix _a.
avbctl get-verification      verification is enabled on slot with suffix _a.
AVB / current slot           PASS
vbmeta partition             vbmeta_a
vbmeta image exists          1

-- partitions (dynamic super) ---
ro.boot.dynamic_partitions   true
lpdump logical partitions    product_a,product_b,system_a,system_b,system_ext_a,system_ext_b,system_dlkm_a,system_dlkm_b,odm_a,odm_b,vendor_a,vendor_b,vendor_dlkm_a,vendor_dlkm_b,odm_dlkm_a,odm_dlkm_b
A/B super layout             PASS
super device                 lrwxrwxrwx 1 root root 16 2026-12-31 05:18 /dev/block/by-name/super -> /dev/block/vda16
```

Host evidence: `/var/lib/vz/droidless/audit/r15/` (including earlier samples, final-metrics.txt, slots.txt, lpdump.txt, bootloader.txt, continue.txt and full devcheck outputs). The installed devcheck and repository tool are byte-identical. Customizer `5c364bf7dfa1bc4d7b5be35f4289cd7bd993040d`: three independent Connectivity switches, all off in the live catalog. `python3 -B test_server.py` passed 20 tests. Restarted droidless-customizer.service and verified Round 15 on :8090. Unlocked 720x1280 screenshots in `screenshots/droidless-realdevice-home.png` and `screenshots/droidless-realdevice-settings.png` were visually checked and mirrored with device commit `a002a0805e1a3a609ecc6bb9ccfa13952be57db5`.

### Round-16 handoff

- Check proxy interface selection against the actual Cuttlefish Ethernet topology. Preserve the direct tap fallback. Fastbootd, recovery, flashing and slot switching are untested. Do not switch to B based on metadata flags alone; use a disposable instance with a complete rollback image for write tests.
- Compare paired boots at matched uptime and HOME focus, preserving early samples. Keep the boot-critical components and existing task/load gates. Do not count optional CLI removals as daemon savings.

## Round 16

### Cuttlefish footprint and cellular idle policy — 2026-12-31 UTC

`droidless_cf_x86_64_phone` userdebug, Android 15 AOSP (`VanillaIceCream`, SDK 35). On the paired boots, `system.img` shrank by 180224 bytes (176 KiB). The provisioned `super.img` length did not change. The device passed all 26 checks after settling. The paired start-to-screen interval was 2427 ms longer; one pair does not establish a trend.

- The Round 15 `du -ak` audit (KiB) found `/system/apex` 176996, `/system/framework` 152044 and fonts 68088; Settings 63956, SystemUI 46684 and Launcher3QuickStep 35556 in `/system_ext`; LatinIME 13084 and Contacts 7816 in `/product`; and `/vendor/apex` 123824 including Vulkan 41344. These serve the runtime, language coverage, UI, input or HALs and were retained. WebView was excluded from cuts and remained 226840714 bytes.
- Denylisted two standalone userdebug tools: `/system/bin/idlcli` (172680 bytes) and `/system/bin/evemu-record` (119928). Both disappeared; the existing selftest now checks ten paths. Their combined logical length of 292608 bytes is not the compressed image delta or daemon RAM. Package count stayed 90. `du -sk` before → after: `/system` 636776 → 636600; `/system_ext` 164120 → 164120; `/product` 159112 → 159112; `/vendor` 141424 → 141424.
- Updated the single `ro.droidless.round=16` entry in `PRODUCT_PRODUCT_PROPERTIES`, read back in `/product/etc/build.prop` and via `getprop`. No release/codename override. The prerelease guest reports release `14`, codename `VanillaIceCream`, SDK `35`.
- The boot settings script changes `mobile_data_always_on` from 1 to 0. `dumpsys connectivity` showed cellular background request 2 in Round 15 and its RELEASE in Round 16. This does not turn off the mobile data switch. No battery or power saving was measured.
- `init.droidless.rc` was unchanged. Bluetooth HAL, ContactsProvider/PBAP, statsd boot JAR and mounted APEX, Cuttlefish first-stage mounts and fstab files, standard camera, WebView, AVB, A/B, GPT and dynamic super were retained. The statsd daemon is stopped at runtime.

### Build and boot evidence

The system journal records the build start at 05:38:35 and the paired launch at 05:51:03 UTC. The wrapper completed in 04:11. `logs/build-cuttlefish.exit` contained exactly `BUILD_EXIT=0`. The running CVD unit reported `User=system`, `Group=system`, `SupplementaryGroups=kvm cvdnetwork` and `MemoryMax=infinity`.

```sh
sudo systemd-run --unit=droidless-cf-build --uid=system --gid=system --collect --property=MemoryMax=infinity --property=MemoryHigh=infinity --property=CPUQuota=1200% --property=Type=exec /var/lib/vz/droidless/bin/build_cuttlefish.sh
sudo systemd-run --unit=droidless-cvd --collect --uid=system --gid=system --property=MemoryMax=infinity --property="SupplementaryGroups=kvm cvdnetwork" /var/lib/vz/droidless/repos/android_device_droidless_emu64x/tools/launch_droidless_cuttlefish.sh
```

Round 15 boot ID `f4516e7f-2ec9-46d0-9bb9-c86244bbfeae`; paired Round 16 `b0ca9d06-52cf-49f2-b1c4-51319a41653f`. `sys.boot_completed=1` and round 16 were observed at 29.91 s. The paired sample started 135.84 s later. `system_server` PID 823 persisted through UI and WebRTC checks. Boot animation stopped, SystemUI and Launcher3 were running. Both Round 16 boot captures and the post-UI and post-video logs had zero `FATAL EXCEPTION` matches.

### Ethernet, proxy and media

- Both boots: `eth1` UP (`fe80::21a:11ff:fee1:cf00/64` only), `networkAgent: null`, `ipClient: null`, no IPv4 lease. `buried_eth0` UP (`255.255.255.255/31`); `hwsim0`, `wlan0`, `wlan1` DOWN. Global HTTP proxy `null`. Android reported `Active default network: none` on both boots. The dummy0 table is not an internet route. Guest internet access was not verified.
- Host `cvd-etap-01` and `cvd-mtap-01` UP, `cvd-wtap-01` DOWN, persistent TAPs uid 1000/gid 986. The scoped IPv6 route uses `cvd-etap-01` and the neighbor MAC matches guest `eth1`. Two scoped echo probes received no replies. The inactive fastboot proxy still targets missing `cvd-ebr`; preserve the direct tap TCP 5554 fallback from Round 15. No host routes, proxy configuration or taps changed. No bootloader switch this round.
- The Android-mode host `socket_vsock_proxy` maps TCP 6520 to vsock CID 3 port 5555. The separate guest proxy was stopped, `adbd` running. ADB serial `0.0.0.0:6520` stayed online after the video check.
- WebRTC operator HTTPS 8443 returned 200, `/devices` listed `cvd-1`, and the client HTML returned 200. A local aiortc peer exchanged an offer and answer over `/connect_client`, connected and decoded three distinct 720×1280 video frames at PTS 0, 4950 and 6390. Inbound video: 61 packets received, 0 lost in this short check. This verifies local video, not remote NAT traversal or audio.

### Matched HOME samples

`audit/r16/sample.sh` focused QuickstepLauncher on each fresh boot. Sampling windows in guest uptime: Round 15 165.36–165.43 s; Round 16 165.75–165.83 s. One-minute load was 0.58 → 0.82 and `ps -A` line count was 429 → 437. The subsequent selftest counts separately. `MemAvailable` changed by +428 kB, `AnonPages` by -18924 kB, and zRAM allocation by +991232 bytes. These are single observations during first-boot work, not evidence of a sustained RAM improvement.

| /proc/meminfo (kB) | Round 15 | Round 16 | Change |
|---|---:|---:|---:|
| `MemTotal` | 3029788 | 3029784 | -4 |
| `MemFree` | 158144 | 163820 | +5676 |
| `MemAvailable` | 1943140 | 1943568 | +428 |
| `Buffers` | 6348 | 6364 | +16 |
| `Cached` | 1974152 | 1969320 | -4832 |
| `SwapCached` | 0 | 0 | 0 |
| `Active` | 1555604 | 1555464 | -140 |
| `Inactive` | 929924 | 906436 | -23488 |
| `Active(anon)` | 558184 | 539104 | -19080 |
| `Inactive(anon)` | 2672 | 2672 | 0 |
| `Active(file)` | 997420 | 1016360 | +18940 |
| `Inactive(file)` | 927252 | 903764 | -23488 |
| `Unevictable` | 48468 | 48376 | -92 |
| `Mlocked` | 4196 | 4244 | +48 |
| `SwapTotal` | 2272336 | 2272332 | -4 |
| `SwapFree` | 2177616 | 2175052 | -2564 |
| `Dirty` | 1340 | 1208 | -132 |
| `Writeback` | 0 | 0 | 0 |
| `AnonPages` | 553560 | 534636 | -18924 |
| `Mapped` | 739536 | 738400 | -1136 |
| `Shmem` | 52656 | 52348 | -308 |
| `KReclaimable` | 34332 | 32936 | -1396 |
| `Slab` | 165080 | 164316 | -764 |
| `SReclaimable` | 34332 | 32936 | -1396 |
| `SUnreclaim` | 130748 | 131380 | +632 |
| `KernelStack` | 22840 | 22912 | +72 |
| `PageTables` | 55856 | 57332 | +1476 |
| `SecPageTables` | 0 | 0 | 0 |
| `NFS_Unstable` | 0 | 0 | 0 |
| `Bounce` | 0 | 0 | 0 |
| `WritebackTmp` | 0 | 0 | 0 |
| `CommitLimit` | 3787228 | 3787224 | -4 |
| `Committed_AS` | 72325404 | 72318988 | -6416 |
| `VmallocTotal` | 34359738367 | 34359738367 | 0 |
| `VmallocUsed` | 47236 | 47316 | +80 |
| `VmallocChunk` | 0 | 0 | 0 |
| `Percpu` | 4912 | 4976 | +64 |
| `AnonHugePages` | 0 | 0 | 0 |
| `ShmemHugePages` | 0 | 0 | 0 |
| `ShmemPmdMapped` | 0 | 0 | 0 |
| `FileHugePages` | 0 | 0 | 0 |
| `FilePmdMapped` | 0 | 0 | 0 |
| `CmaTotal` | 0 | 0 | 0 |
| `CmaFree` | 0 | 0 | 0 |
| `DirectMap4k` | 54820 | 52772 | -2048 |
| `DirectMap2M` | 2023424 | 2025472 | +2048 |
| `DirectMap1G` | 1048576 | 1048576 | 0 |

`/sys/block/zram0/mm_stat` in kernel field order (first five values in bytes, then page counters):

```text
Round 15: 96657408 30398420 32161792 0 32161792 571 0 314 314
Round 16: 99266560 31232217 33153024 0 33153024 599 0 341 341
```

### Boot progress

| Event value (ms) | Round 15 | Round 16 | Change |
|---|---:|---:|---:|
| `boot_progress_start` | 12395 | 14221 | +1826 |
| `boot_progress_preload_start` | 12867 | 14697 | +1830 |
| `boot_progress_preload_end` | 13344 | 15177 | +1833 |
| `boot_progress_system_run` | 13720 | 15598 | +1878 |
| `boot_progress_pms_start` | 13919 | 22565 | +8646 |
| `boot_progress_pms_system_scan_start` | 14861 | 23356 | +8495 |
| `boot_progress_pms_data_scan_start` | 15724 | 24087 | +8363 |
| `boot_progress_pms_scan_end` | 15725 | 24089 | +8364 |
| `boot_progress_pms_ready` | 15794 | 24149 | +8355 |
| `boot_progress_ams_ready` | 22613 | 26147 | +3534 |
| `boot_progress_enable_screen` | 23233 | 27486 | +4253 |

Start → PMS ready: 3399 → 9928 ms (+6529). Start → enable screen: 10838 → 13265 ms (+2427); the absolute enable-screen event moved by +4253 ms. The largest delay was system_run → pms_start (199 → 6967 ms). The separate first Round 16 boot logged start 10235 and enable screen 21728 ms; its 290 s sample is not the paired memory comparison.

### Post-launch image file lengths

| Image (bytes) | Round 15 | Round 16 | Change |
|---|---:|---:|---:|
| `boot.img` | 67108864 | 67108864 | 0 |
| `dtb.img` | 11 | 11 | 0 |
| `init_boot.img` | 8388608 | 8388608 | 0 |
| `odm.img` | 479232 | 479232 | 0 |
| `odm_dlkm.img` | 348160 | 348160 | 0 |
| `product.img` | 166027264 | 166027264 | 0 |
| `ramdisk.img` | 2838980 | 2838980 | 0 |
| `super.img` | 7516192768 | 7516192768 | 0 |
| `super_empty.img` | 5488 | 5488 | 0 |
| `system.img` | 662016000 | 661835776 | -180224 |
| `system_dlkm.img` | 6991872 | 6991872 | 0 |
| `system_ext.img` | 171192320 | 171192320 | 0 |
| `system_other.img` | 720896 | 720896 | 0 |
| `userdata.img` | 2568492 | 2568492 | 0 |
| `vbmeta.img` | 65536 | 65536 | 0 |
| `vbmeta_system.img` | 65536 | 65536 | 0 |
| `vbmeta_system_dlkm.img` | 65536 | 65536 | 0 |
| `vbmeta_vendor_dlkm.img` | 65536 | 65536 | 0 |
| `vendor-bootconfig.img` | 221 | 221 | 0 |
| `vendor.img` | 146694144 | 146694144 | 0 |
| `vendor_boot-debug.img` | 18184192 | 18184192 | 0 |
| `vendor_boot-test-harness.img` | 18184192 | 18184192 | 0 |
| `vendor_boot.img` | 67108864 | 67108864 | 0 |
| `vendor_dlkm.img` | 1060864 | 1060864 | 0 |
| `vendor_ramdisk-debug.img` | 18171910 | 18171913 | +3 |
| `vendor_ramdisk-test-harness.img` | 18172294 | 18172297 | +3 |
| `vendor_ramdisk.img` | 17919492 | 17919495 | +3 |

All three vendor ramdisk variants grew by 3 bytes each. Other than these and `system.img`, all listed file lengths matched. Equal lengths do not imply identical content.

### Verification and Customizer

The first Round 16 boot passed 26/26. On the separate paired boot the first check passed 24/26 (load 0.82, tasks 436), then 25/26 at 322 s (load 0.17, tasks 403). At about 414 s it passed 26/26 (0.13, 379). A later recheck also passed (0.30, 365). Thresholds stayed below 0.5 and 385. Both settled tools exited 0 with 0 bytes on stderr. Below is their stdout, with trailing spaces trimmed.

```text
droidless-selftest: serial=0.0.0.0:6520
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                          verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              kernel.log: U-Boot 2024.01-g3494261ec900-ab11954557
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.13 (<0.5)
  [PASS] task_count                         tasks=379 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  10 userdebug tools absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] round_marker                       ro.droidless.round=16 (>=13)
  [PASS] auto_settings                      wifi_scan_always_enabled=0 captive_portal_mode=0
  [PASS] selinux_boot_audit                 kernel.log: 0 SELinux permission check failed
  [PASS] ui_defaults                        animations=0.5x, window blur off
  [PASS] background_defaults                location off (u0), open network notifications off
  [PASS] radio_features                     Bluetooth retained, NFC and UWB not advertised
  [PASS] camera_variant                     standard provider only, no fastscenecycle
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 26/26 passed, 0 failed ----
```

```text
================ droidless-devcheck ================
-- device ---
product                      droidless
build                        droidless-v15.0-UNOFFICIAL
bootloader                   unknown
boot_completed               1

-- A/B slots ---
ro.boot.slot_suffix          _a
bootctl get-number-slots     2
current slot bootable        1
ro.boot.flash.locked         0
bootctl get-current-slot     0
bootctl get-active-boot-slot 0
bootctl get-suffix           _a
is-slot-marked-successful    1
slots present                a b

-- AVB / verified boot ---
ro.boot.verifiedbootstate    orange
ro.boot.vbmeta.digest        af6c9c063fe884c5a65a5077d77670eb...
avbctl get-verity            verity is enabled on slot with suffix _a.
avbctl get-verification      verification is enabled on slot with suffix _a.
AVB / current slot           PASS
vbmeta partition             vbmeta_a
vbmeta image exists          1

-- partitions (dynamic super) ---
ro.boot.dynamic_partitions   true
lpdump logical partitions    product_a,product_b,system_a,system_b,system_ext_a,system_ext_b,system_dlkm_a,system_dlkm_b,odm_a,odm_b,vendor_a,vendor_b,vendor_dlkm_a,vendor_dlkm_b,odm_dlkm_a,odm_dlkm_b
A/B super layout             PASS
super device                 lrwxrwxrwx 1 root root 16 2026-12-31 05:51 /dev/block/by-name/super -> /dev/block/vda16
  by-name (first 24):
    boot_a
    boot_b
    bootconfig
    frp
    init_boot_a
    init_boot_b
    metadata
    misc
    super
    uboot_env
    userdata
    vbmeta
    vbmeta_a
    vbmeta_b
    vbmeta_system_a
    vbmeta_system_b
    vbmeta_system_dlkm_a
    vbmeta_system_dlkm_b
    vbmeta_vendor_dlkm_a
    vbmeta_vendor_dlkm_b
    vda
    vdb
    vendor_boot_a
    vendor_boot_b
  logical partitions:
    by-uuid
    com.android.adbd
    com.android.adservices
    com.android.appsearch
    com.android.art
    com.android.cellbroadcast
    com.android.configinfrastructure
    com.android.conscrypt
    com.android.crashrecovery
    com.android.extservices
    com.android.ipsec
    com.android.media
    com.android.media.swcodec
    com.android.mediaprovider
    com.android.neuralnetworks
    com.android.ondevicepersonalization
    com.android.permission
    com.android.profiling
    com.android.resolv
    com.android.scheduling

-- mounts ---
    /dev/block/dm-11 on /product type erofs (ro,seclabel,relatime,user_xattr,acl,cache_strategy=readaround)
    /dev/block/dm-13 on /vendor type erofs (ro,seclabel,relatime,user_xattr,acl,cache_strategy=readaround)
    /dev/block/dm-96 on /data type f2fs (rw,lazytime,seclabel,nosuid,nodev,noatime,background_gc=on,nogc_merge,discard,discard_unit=block,user_xattr,inline_xattr,acl,inline_data,inline_dentry,flush_merge,barrier,extent_cache,mode=adaptive,active_logs=6,reserve_root=32768,resuid=0,resgid=0,inlinecrypt,alloc_mode=reuse,checkpoint_merge,fsync_mode=posix,compress_algorithm=lz4,compress_log_size=2,compress_mode=fs,memory=normal,errors=continue)

-- fastboot / fastbootd readiness ---
sys.usb.config               adb
ro.fastbootd.enable          false
====================================================
```

Customizer `fb5d7f0508190e3886d0aa0dcafca847053a66f0`: `python3 -B test_server.py` passed 22 tests. The service restarted at 05:39:15 UTC on :8090. Live health reported 103 features, and the served UI matched `index.html`. `cf-idlcli` and `cf-evemu-record` are independent, initially unchecked restore controls. `cf-cellular-on-demand` is a checked read-only indicator derived from the boot script. No Python cache files were tracked.

Both fresh unlocked captures showed `isKeyguardShowing=false` and the intended activity in focus. Visually verified and mirrored `screenshots/droidless-realdevice-home.png` and `screenshots/droidless-realdevice-settings.png` (720×1280). Raw host evidence: `/var/lib/vz/droidless/audit/r16/` including `15/`, `16/`, `16-290/`, `paired-*`, `settled-*`, `recheck-*`, `peer.log`, `tap-verified.log` and `after-peer.*`.

### Round 17 handoff

1. Repeat fresh matched HOME boots and compare the system_run → pms_start interval and time to settle. Preserve the two-minute early check and unchanged gates; keep cold and settled results separate.
2. On a disposable instance, trace Ethernet request matching and IpClient creation before changing DHCP or routing. Check bridge selection for the fastboot proxy independently of working ADB and WebRTC. Preserve the direct tap fallback. Recovery, fastbootd, flashing and slot switching are not validated here.
3. Preserve native Android version derivation, Bluetooth/ContactsProvider, the statsd APEX boot classpath, camera, WebView and the Cuttlefish AVB, A/B and mount chain. Verify each further trim on a fresh guest, not just in the denylist.

## Round 17

### Result

Round 17 booted a fresh Cuttlefish x86_64 phone image at `ro.droidless.round=17` with `sys.boot_completed=1`. Evidence is saved under `/var/lib/vz/droidless/audit/round17/`.

- **Build:** the native builder exited 0. `/var/lib/vz/droidless/logs/build-cuttlefish.exit` contains `BUILD_EXIT=0`; the build summary is `#### build completed successfully (12:26 (mm:ss)) ####`. `after/current.unit` reports the Cuttlefish unit running as `User=system`, `Group=system`, `SupplementaryGroups=kvm cvdnetwork`; `ActiveState=active`.
- **Guest:** the live guest returned boot completed `1`, round `17`, codename `VanillaIceCream`, SDK `35`, boot ID `8f0fc2e0-315a-494b-9d94-335701409f36`, `system_server` PID `784`, `init.svc.statsd=stopped`, `enable_diskstats_logging=0`, `Registered 38 jobs`, and zero `FATAL EXCEPTION`, `Fatal signal`, `UnsatisfiedLinkError`, or `ANR in` entries in all log buffers. The customizer service is active, `/api/health` returned `{"ok": true, "features": 104}`, and its served page matched `customizer/index.html`.
- **Settled checks:** `after/settled.self` is **26/26 PASS, 0 failed**. `after/settled.dev.exit` is `DEVCHECK_EXIT=0`, and `after/settled.dev.err` is 0 bytes. `after/final.logcounts` reports 0 `FATAL EXCEPTION`, 0 `Fatal signal`, and 0 `UnsatisfiedLinkError`; `after/crash.2502` is 0 bytes. Device boot ID is `8f0fc2e0-315a-494b-9d94-335701409f36`, and `system_server` PID is `784`.

### APEX changes and build size evidence

Source edits are in `src/aosp/packages/modules/AdServices/apex/Android.bp` and `src/aosp/packages/modules/OnDevicePersonalization/apex/Android.bp`. Full-file build overlays are mirrored under `repos/android_packages_modules_AdServices/apex/Android.bp` and `repos/android_packages_modules_OnDevicePersonalization/apex/Android.bp`. APEX declarations, manifests, keys, permissions, boot-classpath and systemserver-classpath fragments were preserved.

| APEX | Removed payload | Build artifact: before → after (bytes) |
|---|---|---:|
| `com.android.adservices` | `AdServicesApk` and `libtflite_support_classifiers_native` / `libhpke_jni` JNI payloads; retain `SdkSandbox` | `system/apex/com.android.adservices.capex`: 8,536,064 → 573,440 (**−7,962,624**) |
| `com.android.ondevicepersonalization` | `OnDevicePersonalization` and `FederatedCompute` APKs plus `libfcp_cpp_dep_jni` / `libfcp_hpke_jni` JNI payloads | `system/apex/com.android.ondevicepersonalization.capex`: 6,635,520 → 233,472 (**−6,402,048**) |
| `com.android.profiling` | None; inspected and retained | `system/apex/com.android.profiling.capex`: 344,064 → 344,064 (unchanged) |

The recorded APEX archive file-size delta is **−14,364,672 B**. `system.img` changed **661,835,776 → 647,217,152 B** (**−14,618,624 B**); `product.img` (166,027,264 B) and `vendor.img` (146,694,144 B) were unchanged. The pre-launch **sparse** `super.img` (1,136,653,076 B) and post-boot **expanded** `super.img` (7,516,192,768 B) are different representations, not a savings delta. Post-boot mounted allocations (`su 0 du -sk`) were AdServices `1,172 KiB`, OnDevicePersonalization `336 KiB`, and Profiling `568 KiB`; these are mounted allocation units, not archive file sizes.

After boot the installed-package filter returned only `package:/apex/com.android.adservices/app/SdkSandbox@AP3A.241105.008/SdkSandbox.apk=com.android.sdksandbox`. `ContactsProvider`, `com.android.webview`, and `/apex/com.android.adservices/etc/` were present. The `com.android.os.statsd` APEX remained mounted while `init.svc.statsd=stopped`. The `after/files` inventory includes the AdServices and SDK sandbox payloads; runtime verification is in `after/verified.runtime`. Profiling retained `framework-profiling.jar` (29,517 B) and `service-profiling.jar` (486,782 B), recorded in both `before/files` and `after/files`.

### DiskStats job, jobscheduler and alarms

- Round 16 baseline (`before/jobscheduler`): **39 registered jobs**, including Android job ID `1145656139`, `com.android.server.storage.DiskStatsLoggingService`.
- Round 16 baseline (`before/alarm`): **14 pending alarms**, per-uid `[1000:10, 1002:1]`, next wakeup `+21m44s937ms = 3786983 = 2026-12-31 06:54:13.483`.
- `src/aosp/device/droidless/init_droidless_settings.sh` sets `enable_diskstats_logging` to `0` and targets only DiskStats job `1145656139` for `android`/user 0 when present. Cancellation failure is logged without aborting boot; there is no blanket android-jobs cancellation.
- Round 17 (`after/jobs.final`, `after/jobs.2502`): **38 registered jobs**, no `DiskStatsLoggingService` reference, and the global setting reads `0`. `after/final.identity` shows the job state as `unknown(1000/jid1145656139)`. The paired `after/alarm.2502` dump has **14 pending alarms** and per-uid `[1000:8, 1002:1]`; next wakeup is `2026-12-31 08:00:00.000` (`+28m15s158ms`). The later `after/alarm.final` dump has the same **14 pending alarms** and `08:00:00.000` wakeup with per-uid `[1000:10, 1002:1]`; it is not a total alarm-count reduction.

### Memory, zram, task count

| Measurement | Round 16 before (`before/home`) | Round 17 paired (`after/home.2502`) |
|---|---:|---:|
| Guest uptime | 2,502.36 / 9,534.54 s | 2,502.11 / 9,525.68 s |
| `MemTotal` | 3,029,784 kB | 3,029,788 kB |
| `MemFree` | 135,312 kB | 224,404 kB |
| `MemAvailable` | 1,930,896 kB | 1,955,072 kB |
| `zram0/mm_stat` `orig_data_size` / `compr_data_size` / `mem_used_total` | 68,694,016 / 22,155,272 / 25,726,976 | 68,620,288 / 22,204,024 / 23,908,352 |
| `ps -A` task count | 367 | 368 |
| Load average | 0.24 0.19 0.18 | 0.19 0.20 0.18 |
| Focus | QuickstepLauncher, unlocked | QuickstepLauncher, unlocked |

The source-tree measurements show `MemAvailable` 24,176 kB higher, `ps -A` task count +1, `zram0/mm_stat` `compr_data_size` 48,752 B higher and `mem_used_total` 1,818,624 B lower in the paired Round 17 sample. These are single live samples, not a controlled benchmark. The full Round 17 zram row is `68620288 22204024 23908352 0 30691328 338 1626 278 428`.

### Customizer, screenshots and validation

- `customizer/server.py`, `index.html`, and `test_server.py` add a strict literal payload parser/editor for the two APEX `apps`/`jni_libs` arrays, protect `SdkSandbox` and boot-critical entries, and expose a read-only DiskStats source indicator. `python3 -B test_server.py` completed with **25 tests, OK**. `node --check` passed on the inline client script. The customizer service is active; `/api/health` returned **104 features**. `/api/features` reported the three trimmed APEX payload states, `sdk-sandbox` fixed/checked, and the fixed DiskStats indicator. No `__pycache__` is tracked or staged.
- Six supported literal APEX combinations (2 AdServices × 4 ODP) round-tripped in the parser and parsed with `bpfmt` exit code 0. Generated one-line arrays can produce formatting suggestions under `bpfmt -d`; actual source Blueprints pass formatting checks. Only the default Round 17 image was built and boot-tested; other combinations were parser-tested only.

#### Settled selftest stdout

```text
droidless-selftest: serial=0.0.0.0:6520
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                           verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              kernel.log: U-Boot 2024.01-g3494261ec900-ab11954557
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.08 (<0.5)
  [PASS] task_count                         tasks=368 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  10 userdebug tools absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] round_marker                       ro.droidless.round=17 (>=13)
  [PASS] auto_settings                      wifi_scan_always_enabled=0 captive_portal_mode=0
  [PASS] selinux_boot_audit                 kernel.log: 0 SELinux permission check failed
  [PASS] ui_defaults                        animations=0.5x, window blur off
  [PASS] background_defaults                location off (u0), open network notifications off
  [PASS] radio_features                     Bluetooth retained, NFC and UWB not advertised
  [PASS] camera_variant                     standard provider only, no fastscenecycle
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 26/26 passed, 0 failed ----
```

#### Settled devcheck stdout (stderr: 0 bytes)

```text
================ droidless-devcheck ================
-- device ---
product                      droidless
build                        droidless-v15.0-UNOFFICIAL
bootloader                   unknown
boot_completed               1

-- A/B slots ---
ro.boot.slot_suffix          _a
bootctl get-number-slots     2
current slot bootable        1
ro.boot.flash.locked         0
bootctl get-current-slot     0
bootctl get-active-boot-slot 0
bootctl get-suffix           _a
is-slot-marked-successful    1
slots present                a b

-- AVB / verified boot ---
ro.boot.verifiedbootstate    orange
ro.boot.vbmeta.digest        f2d7be448ca9ec326f110210668661c7...
avbctl get-verity            verity is enabled on slot with suffix _a.
avbctl get-verification      verification is enabled on slot with suffix _a.
AVB / current slot           PASS
vbmeta partition             vbmeta_a
vbmeta image exists          1

-- partitions (dynamic super) ---
ro.boot.dynamic_partitions   true
lpdump logical partitions    product_a,product_b,system_a,system_b,system_ext_a,system_ext_b,system_dlkm_a,system_dlkm_b,odm_a,odm_b,vendor_a,vendor_b,vendor_dlkm_a,vendor_dlkm_b,odm_dlkm_a,odm_dlkm_b
A/B super layout             PASS
super device                 lrwxrwxrwx 1 root root 16 2026-12-31 06:50 /dev/block/by-name/super -> /dev/block/vda16
  by-name (first 24):
    boot_a
    boot_b
    bootconfig
    frp
    init_boot_a
    init_boot_b
    metadata
    misc
    super
    uboot_env
    userdata
    vbmeta
    vbmeta_a
    vbmeta_b
    vbmeta_system_a
    vbmeta_system_b
    vbmeta_system_dlkm_a
    vbmeta_system_dlkm_b
    vbmeta_vendor_dlkm_a
    vbmeta_vendor_dlkm_b
    vda
    vdb
    vendor_boot_a
    vendor_boot_b
  logical partitions:
    by-uuid
    com.android.adbd
    com.android.adservices
    com.android.appsearch
    com.android.art
    com.android.cellbroadcast
    com.android.configinfrastructure
    com.android.conscrypt
    com.android.crashrecovery
    com.android.extservices
    com.android.ipsec
    com.android.media
    com.android.media.swcodec
    com.android.mediaprovider
    com.android.neuralnetworks
    com.android.ondevicepersonalization
    com.android.permission
    com.android.profiling
    com.android.resolv
    com.android.scheduling

-- mounts ---
    /dev/block/dm-11 on /product type erofs (ro,seclabel,relatime,user_xattr,acl,cache_strategy=readaround)
    /dev/block/dm-13 on /vendor type erofs (ro,seclabel,relatime,user_xattr,acl,cache_strategy=readaround)
    /dev/block/dm-96 on /data type f2fs (rw,lazytime,seclabel,nosuid,nodev,noatime,background_gc=on,nogc_merge,discard,discard_unit=block,user_xattr,inline_xattr,acl,inline_data,inline_dentry,flush_merge,barrier,extent_cache,mode=adaptive,active_logs=6,reserve_root=32768,resuid=0,resgid=0,inlinecrypt,alloc_mode=reuse,checkpoint_merge,fsync_mode=posix,compress_algorithm=lz4,compress_log_size=2,compress_mode=fs,memory=normal,errors=continue)

-- fastboot / fastbootd readiness ---
sys.usb.config               adb
ro.fastbootd.enable          false
====================================================
```

#### Early two-minute check

The initial check was preserved independently. At the early sample, boot was complete and marker 17 was set, but the guest was locked and had 411 tasks while first-boot work was active; two checks failed. A later settled selftest passed all 26 checks. The early output is retained verbatim in `after/early.self` (`after/early.err`: 0 bytes); it is not represented as a clean early pass.

Fresh 720×1280 screenshots were visually inspected as unlocked Home (QuickstepLauncher) and the Settings main screen, then copied to `repos/android_device_droidless_emu64x/screenshots/`. SHA-256: Home `d4050161b694d91c1ace9bc1a1e64b0d7311ed5e40d23ea2a1e7a8ea45206493`; Settings `2dd63a18063c4056b2a82d8663265e89b6d6ef28ead0a9a8384b0db0ab10f200`. The final records after the manual screenshot session show the later lockscreen and are not the screenshot-check records.
- `init_droidless_settings.sh` passed `sh -n`; the source device files were reconciled to the mirror. Bluetooth, ContactsProvider, WebView, statsd APEX, camera provider, Cuttlefish A/B/AVB and mount chain remain intact.

### Round 18 handoff

1. Repeat a controlled multi-boot comparison at matched guest uptime, unlock state, foreground activity, package state and temperature. Treat the Round 17 memory data as descriptive, not a benchmark.
2. Attribute each remaining job/alarm before considering a trim. Preserve narrow ID/package targeting; never cancel all Android jobs.
3. Validate future customizer payload choices with a real rebuild and fresh boot, not just a parser test. Keep the classpaths and dependency-critical `SdkSandbox`/JNI payload behavior, Bluetooth/ContactsProvider, statsd runtime stop, native Android version derivation, WebView/camera and Cuttlefish A/B/AVB/dynamic-partition/mount chain.
4. Verify remote publication with authenticated `gh api repos/droidless/<repo>/branches/<branch>` reads against local commit IDs; do not infer success from a local tracking ref.

## Round 18

### Cuttlefish x86_64 phone — 2026-12-31 UTC

The Round 18 `system.img` is **4,005,888 bytes smaller** than Round 17. The 33 system APEX archives shrank by **6,627,328 bytes**. These are different measurements of overlapping content, not additive savings. The daily camera statistics job disappeared; the total number of pending alarms did not fall.

Evidence: `/var/lib/vz/droidless/audit/round18/`. `before/` is the live Round 17 baseline, `after/` the early Round 18 check and `settled/` the later check on the same Round 18 boot. `sample.sh` records the sampling commands.

- Build: `droidless_cf_x86_64_phone`, `systemd-run --unit=droidless-cf-build --collect --uid=system --gid=system`, `bin/build_cuttlefish.sh`. The journal records successful completion in 13:43 and `logs/build-cuttlefish.exit` contains `BUILD_EXIT=0` at 08:53:35 UTC.
- Launch: `systemd-run --unit=droidless-cvd --collect --uid=system --gid=system --property=MemoryMax=infinity --property="SupplementaryGroups=kvm cvdnetwork" /var/lib/vz/droidless/repos/android_device_droidless_emu64x/tools/launch_droidless_cuttlefish.sh`. The unit is active. The guest returned `sys.boot_completed=1`, `ro.droidless.round=18`, SDK 35, `VanillaIceCream`, native release string `14` (no release/codename override), and `init.svc.bootanim=stopped`. Boot ID `a4963f42-8ec2-4db6-983e-b9c833ae1527`; system_server, SystemUI and Launcher3 PIDs were 791, 1570 and 1951 at both checks.
- The early check at 258.01 s uptime after the boot wait scored **24/26**: 414 tasks exceeded the unchanged threshold and the customizer suite reported two failures and five errors. Its devcheck exited 0 with empty stderr. The later check at 1,229.50 s uptime passed **26/26** with 373 tasks; devcheck exited 0 with 0 bytes of stderr. Both logcat snapshots contained zero `FATAL EXCEPTION`, `Fatal signal`, `UnsatisfiedLinkError` or `ANR in` entries. The early records remain in `after/`.
- The round marker was updated in place in `PRODUCT_PRODUCT_PROPERTIES`. Bluetooth HAL, ContactsProvider, the standard camera provider, `/product/app/webview/webview.apk`, `on fs`/`mount_all`, vendor fstab files and the statsd APEX boot entry were preserved. The statsd APEX is mounted and `init.svc.statsd=stopped` via `stop statsd`. Slot `_a` was successful; verity and verification were enabled on this unlocked (orange) guest. No flashing or slot switch was tested.

### Payload selection and image sizes

- `packages/apps/Nfc/apex/Android.bp`: removed `NfcNciApex` and its dedicated `libnfc_nci_jni` together from the non-NFC Cuttlefish configuration. `com.android.nfcservices` remains registered with `framework-nfc.jar` and its classpath fragment. The NFC client is not available on this build.
- `packages/modules/HealthFitness/apex/Android.bp`: removed `HealthConnectBackupRestore` only. Health Connect backup/restore is unavailable; `HealthConnectController` still defines health permissions. Both `framework-healthfitness.jar` and `service-healthfitness.jar` remain. The before/settled package and mounted payload listings confirm that `com.android.nfc`, `com.android.health.connect.backuprestore` and the NFC client JNI disappeared, not the supporting APEXes.
- Kept Profiling's framework/service jars, ExtServices' APK and classifier library, and the UWB framework, service, resources and JNI. The largest archives (i18n, Bluetooth and ART) were left intact. Non-WebView APK review found `framework-res.apk` (36,254,944 B), TeleService (9,615,159 B), Settings (76,494,202 B), SystemUI (32,778,523 B), LatinIME (19,363,089 B) and CuttlefishService (184,734 B). Product cutout overlays reached 24,926 B; the vendor framework overlay was 12,709 B. These were retained for resources, telephony, UI, input and device configuration.

File lengths from `before/sizes.json` and `settled/sizes.json` under `out/aosp/target/product/vsoc_x86_64/`. Both measurements use expanded post-launch `super.img`; lengths are not mounted allocation or sparse transfer sizes.

#### APEX / CAPEX archives

| File | Round 17 (B) | Round 18 (B) | Delta (B) |
|---|---:|---:|---:|
| `system/apex/com.android.i18n.apex` | 41,406,464 | 41,406,464 | 0 |
| `system/apex/com.android.btservices.apex` | 24,281,088 | 24,281,088 | 0 |
| `system/apex/com.android.art.capex` | 21,393,408 | 21,393,408 | 0 |
| `system/apex/com.android.healthfitness.apex` | 13,312,000 | 13,279,232 | -32,768 |
| `system/apex/com.android.media.swcodec.capex` | 12,472,320 | 12,472,320 | 0 |
| `system/apex/com.android.tethering.capex` | 12,083,200 | 12,083,200 | 0 |
| `system/apex/com.android.mediaprovider.capex` | 11,681,792 | 11,681,792 | 0 |
| `system/apex/com.android.extservices.capex` | 9,994,240 | 9,994,240 | 0 |
| `system/apex/com.android.runtime.apex` | 9,682,944 | 9,682,944 | 0 |
| `system/apex/com.android.permission.capex` | 7,958,528 | 7,958,528 | 0 |
| `system/apex/com.android.cellbroadcast.capex` | 5,455,872 | 5,455,872 | 0 |
| `system/apex/com.android.adbd.capex` | 4,870,144 | 4,870,144 | 0 |
| `system/apex/com.android.neuralnetworks.capex` | 4,587,520 | 4,587,520 | 0 |
| `system/apex/com.android.os.statsd.apex` | 4,300,800 | 4,300,800 | 0 |
| `system/apex/com.android.conscrypt.capex` | 3,391,488 | 3,391,488 | 0 |
| `system/apex/com.android.media.capex` | 3,317,760 | 3,317,760 | 0 |
| `system/apex/com.android.wifi.capex` | 2,973,696 | 2,973,696 | 0 |
| `system/apex/com.android.virt.apex` | 2,871,296 | 2,871,296 | 0 |
| `system/apex/com.android.resolv.capex` | 2,228,224 | 2,228,224 | 0 |
| `system/apex/com.android.appsearch.capex` | 1,994,752 | 1,994,752 | 0 |
| `system/apex/com.android.uwb.capex` | 1,937,408 | 1,937,408 | 0 |
| `system/apex/com.android.sdkext.apex` | 983,040 | 983,040 | 0 |
| `system/apex/com.android.tzdata.apex` | 929,792 | 929,792 | 0 |
| `system/apex/com.android.adservices.capex` | 573,440 | 573,440 | 0 |
| `system/apex/com.android.nfcservices.apex` | 7,045,120 | 450,560 | -6,594,560 |
| `system/apex/com.android.ipsec.capex` | 442,368 | 442,368 | 0 |
| `system/apex/com.android.devicelock.apex` | 397,312 | 397,312 | 0 |
| `system/apex/com.android.rkpd.apex` | 356,352 | 356,352 | 0 |
| `system/apex/com.android.profiling.capex` | 344,064 | 344,064 | 0 |
| `system/apex/com.android.configinfrastructure.capex` | 331,776 | 331,776 | 0 |
| `system/apex/com.android.ondevicepersonalization.capex` | 233,472 | 233,472 | 0 |
| `system/apex/com.android.scheduling.capex` | 163,840 | 163,840 | 0 |
| `system/apex/com.android.crashrecovery.capex` | 135,168 | 135,168 | 0 |
| **Total** | **214,130,688** | **207,503,360** | **-6,627,328** |

#### Partition images and image intermediates

| File | Round 17 (B) | Round 18 (B) | Delta (B) |
|---|---:|---:|---:|
| `boot.img` | 67,108,864 | 67,108,864 | 0 |
| `dtb.img` | 11 | 11 | 0 |
| `init_boot.img` | 8,388,608 | 8,388,608 | 0 |
| `odm.img` | 479,232 | 479,232 | 0 |
| `odm_dlkm.img` | 348,160 | 348,160 | 0 |
| `product.img` | 166,027,264 | 166,027,264 | 0 |
| `ramdisk.img` | 2,838,980 | 2,838,980 | 0 |
| `super.img` | 7,516,192,768 | 7,516,192,768 | 0 |
| `super_empty.img` | 5,488 | 5,488 | 0 |
| `system.img` | 647,217,152 | 643,211,264 | -4,005,888 |
| `system_dlkm.img` | 6,991,872 | 6,991,872 | 0 |
| `system_ext.img` | 171,192,320 | 171,192,320 | 0 |
| `system_other.img` | 720,896 | 720,896 | 0 |
| `userdata.img` | 2,568,492 | 2,568,492 | 0 |
| `vbmeta.img` | 65,536 | 65,536 | 0 |
| `vbmeta_system.img` | 65,536 | 65,536 | 0 |
| `vbmeta_system_dlkm.img` | 65,536 | 65,536 | 0 |
| `vbmeta_vendor_dlkm.img` | 65,536 | 65,536 | 0 |
| `vendor-bootconfig.img` | 221 | 221 | 0 |
| `vendor.img` | 146,694,144 | 146,694,144 | 0 |
| `vendor_boot-debug.img` | 18,184,192 | 18,184,192 | 0 |
| `vendor_boot-test-harness.img` | 18,184,192 | 18,184,192 | 0 |
| `vendor_boot.img` | 67,108,864 | 67,108,864 | 0 |
| `vendor_dlkm.img` | 1,060,864 | 1,060,864 | 0 |
| `vendor_ramdisk-debug.img` | 18,171,913 | 18,171,914 | 1 |
| `vendor_ramdisk-test-harness.img` | 18,172,297 | 18,172,298 | 1 |
| `vendor_ramdisk.img` | 17,919,495 | 17,919,496 | 1 |

### JobScheduler and AlarmManager

`before/jobs` registered 35 jobs, including `android/com.android.server.camera.CameraStatsJobService` (UID 1000, job `13254266` / `0xCA3E7A`, idle, delayed). `init_droidless_settings.sh` checks for this job and cancels just `-u 0 android 13254266` at boot. It logs a cancellation failure. This is not a camera service stop or a permanent scheduler ban. The previous user-0 DiskStats rule remains (`1145656139`, `enable_diskstats_logging=0`). Both IDs were absent at the live recheck; Watchlist job `882313` still returned `waiting`.

`settled/jobs` registered 37 jobs, including BinaryTransparency measurement, a download media scan and an extra safety-label job. The camera job was absent. The namespaced `HEALTH_CONNECT_DAILY_JOB` was left intact (ID 145932194 → 122672571), as were storage, ART, privacy, watchlist and network maintenance. The snapshots measure registrations, not executions or a net reduction in jobs.

`before/alarm` and `settled/alarm` each list 14 pending alarms; their separate per-UID summaries are `[1000:6, 1002:1]` and `[1000:9, 1002:1]`. Tags cover network statistics, clock/date, JobScheduler delay/deadline/flexibility, Settings battery refresh, PowerStats, Bluetooth metrics, Wi-Fi health, graphics statistics, keepalive tracking, usage prediction and notification expiry. No global alarm or job cancellation was applied.

### Memory and task samples

Both snapshots focused unlocked QuickstepLauncher. Uptime differed (6,440.60 vs 1,234.61 s), so the **+35,752 kB** in MemAvailable is descriptive, not evidence of a repeatable RAM gain. The HOME count was 370 → 372 using `ps -A | wc -l` including the header, distinct from the later selftest's 373. zram `mem_used_total` rose 22,646,784 → 23,932,928 B. Below, each block starts with round, boot-completed flag, `/proc/uptime`, `/proc/loadavg`, process-list line count and the full `/sys/block/zram0/mm_stat` row, followed by `/proc/meminfo` and window focus.

#### Round 17 — before/home

```text
17
1
6440.60 24749.13
0.24 0.15 0.10 1/1280 28623
370
63799296 20261772 22646784        0 30691328      280     1626      218      484
MemTotal:        3029788 kB
MemFree:          185292 kB
MemAvailable:    1920788 kB
Buffers:            8352 kB
Cached:          1925704 kB
SwapCached:            0 kB
Active:          1577916 kB
Inactive:         892668 kB
Active(anon):     593632 kB
Inactive(anon):     2652 kB
Active(file):     984284 kB
Inactive(file):   890016 kB
Unevictable:       52300 kB
Mlocked:            4124 kB
SwapTotal:       2272336 kB
SwapFree:        2209616 kB
Dirty:              6108 kB
Writeback:             0 kB
AnonPages:        588880 kB
Mapped:           733184 kB
Shmem:             56660 kB
KReclaimable:      36076 kB
Slab:             158864 kB
SReclaimable:      36076 kB
SUnreclaim:       122788 kB
KernelStack:       20584 kB
PageTables:        48332 kB
SecPageTables:         0 kB
NFS_Unstable:          0 kB
Bounce:                0 kB
WritebackTmp:          0 kB
CommitLimit:     3787228 kB
Committed_AS:   53424288 kB
VmallocTotal:   34359738367 kB
VmallocUsed:       46004 kB
VmallocChunk:          0 kB
Percpu:             5008 kB
AnonHugePages:         0 kB
ShmemHugePages:        0 kB
ShmemPmdMapped:        0 kB
FileHugePages:         0 kB
FilePmdMapped:         0 kB
CmaTotal:              0 kB
CmaFree:               0 kB
DirectMap4k:       50724 kB
DirectMap2M:     3076096 kB
DirectMap1G:           0 kB
  mCurrentFocus=Window{cb54360 u0 com.android.launcher3/com.android.launcher3.uioverrides.QuickstepLauncher}
```

#### Round 18 — settled/home

```text
18
1
1234.61 4631.64
0.18 0.22 0.21 2/1265 7613
372
69382144 22242200 23932928        0 30429184      335     1410      265      426
MemTotal:        3029788 kB
MemFree:          163684 kB
MemAvailable:    1956540 kB
Buffers:            8380 kB
Cached:          1982480 kB
SwapCached:            0 kB
Active:          1540672 kB
Inactive:         944828 kB
Active(anon):     551204 kB
Inactive(anon):     2644 kB
Active(file):     989468 kB
Inactive(file):   942184 kB
Unevictable:       52300 kB
Mlocked:            4188 kB
SwapTotal:       2272336 kB
SwapFree:        2204240 kB
Dirty:                48 kB
Writeback:             0 kB
AnonPages:        546880 kB
Mapped:           729576 kB
Shmem:             56040 kB
KReclaimable:      36092 kB
Slab:             158784 kB
SReclaimable:      36092 kB
SUnreclaim:       122692 kB
KernelStack:       20328 kB
PageTables:        45572 kB
SecPageTables:         0 kB
NFS_Unstable:          0 kB
Bounce:                0 kB
WritebackTmp:          0 kB
CommitLimit:     3787228 kB
Committed_AS:   50870428 kB
VmallocTotal:   34359738367 kB
VmallocUsed:       44700 kB
VmallocChunk:          0 kB
Percpu:             4976 kB
AnonHugePages:         0 kB
ShmemHugePages:        0 kB
ShmemPmdMapped:        0 kB
FileHugePages:         0 kB
FilePmdMapped:         0 kB
CmaTotal:              0 kB
CmaFree:               0 kB
DirectMap4k:       52772 kB
DirectMap2M:     3074048 kB
DirectMap1G:           0 kB
  mCurrentFocus=Window{121508f u0 com.android.launcher3/com.android.launcher3.uioverrides.QuickstepLauncher}
```

### Customizer and unlocked screenshots

`server.py`, `index.html` and `test_server.py` now support Health Connect backup and paired NFC client/JNI choices. The controller is retained and fixed. The CameraStats and DiskStats entries are fixed boot-policy indicators, not live switches. `python3 -B test_server.py` passed 26 tests. After restart, `droidless-customizer.service` served the checked-in page on `:8090`; `/api/health` returned 106 features. `/api/features` reported `health-connect-backup=false`, `cf-nfc-client=false`, `health-connect-controller=true`, `cf-camera-stats-job=true` and `cf-diskstats-idle-job=true`. No bytecode caches are tracked. Only the shipped payload combination was verified on this boot.

Source mirrors on `main`: [HealthFitness](https://github.com/droidless/android_packages_modules_HealthFitness/commit/8233b664481befd51328c2512acdb8c7c4c12922), [Nfc](https://github.com/droidless/android_packages_apps_Nfc/commit/d04315d26e3a8a72ba1fc4daa2187b3044166b6f), [customizer](https://github.com/droidless/droidless-customizer/commit/f642bcaf7f37d6a2075c3837f5a0907e0913d5cd). Both APEX Blueprint files match their build sources byte-for-byte.

The new 720 × 1280 captures at 09:12 UTC show the unlocked launcher and Settings main page. Both PNGs were visually checked and match the device mirror.

- [Home](screenshots/droidless-realdevice-home.png): 666,304 B, SHA-256 `a8bdbffd35dabbb19a587b0f9f9611040c9d9c57e691156d043abebc0ec2cca8`.
- [Settings](screenshots/droidless-realdevice-settings.png): 90,605 B, SHA-256 `d0cbb71b829a71dd3c62dc911101de0bbf5a54da5fc94df4326461f17b1fb434`.

### Settled verification output

The raw outputs are in `settled/`; only trailing whitespace is stripped below.

#### bin/droidless-selftest.sh — exit 0, stderr 0 B

```text
droidless-selftest: serial=0.0.0.0:6520
  [PASS] boot_completed                     sys.boot_completed=1
  [PASS] ab_slot                            ro.boot.slot_suffix=_a
  [PASS] avb_state                          verifiedbootstate=orange
  [PASS] super_dynamic                      dynamic_partitions=true, super present
  [PASS] bootloader_unlocked                ro.boot.flash.locked=0
  [PASS] ab_partitions                      vbmeta_a/b + boot_a/b present
  [PASS] uboot                              kernel.log: U-Boot 2024.01-g3494261ec900-ab11954557
  [PASS] fatal_exceptions                   0 FATAL EXCEPTION in crash buffer
  [PASS] idle_load                          loadavg1=0.18 (<0.5)
  [PASS] task_count                         tasks=373 (<385)
  [PASS] bloat_absent                       10 stripped packages absent
  [PASS] essential_apps                     10 essential packages present
  [PASS] stripped_binaries                  10 userdebug tools absent
  [PASS] media_trimmed                      ringtones=1 (<=3 kept)
  [PASS] vndk_trimmed                       no com.android.vndk.v3x.apex on /system_ext
  [PASS] statsd_apex                        com.android.os.statsd APEX mounted
  [PASS] bluetooth_kept                     com.android.bluetooth present (BT HAL)
  [PASS] codename                           ro.build.version.codename=VanillaIceCream
  [PASS] round_marker                       ro.droidless.round=18 (>=13)
  [PASS] auto_settings                      wifi_scan_always_enabled=0 captive_portal_mode=0
  [PASS] selinux_boot_audit                 kernel.log: 0 SELinux permission check failed
  [PASS] ui_defaults                        animations=0.5x, window blur off
  [PASS] background_defaults                location off (u0), open network notifications off
  [PASS] radio_features                     Bluetooth retained, NFC and UWB not advertised
  [PASS] camera_variant                     standard provider only, no fastscenecycle
  [PASS] customizer_tests                   customizer/test_server.py OK
  ---- 26/26 passed, 0 failed ----
```

#### bin/droidless-devcheck.sh — exit 0, stderr 0 B

```text
================ droidless-devcheck ================
-- device ---
product                      droidless
build                        droidless-v15.0-UNOFFICIAL
bootloader                   unknown
boot_completed               1

-- A/B slots ---
ro.boot.slot_suffix          _a
bootctl get-number-slots     2
current slot bootable        1
ro.boot.flash.locked         0
bootctl get-current-slot     0
bootctl get-active-boot-slot 0
bootctl get-suffix           _a
is-slot-marked-successful    1
slots present                a b

-- AVB / verified boot ---
ro.boot.verifiedbootstate    orange
ro.boot.vbmeta.digest        6ec574c9435c608ce13f11bcdb095037...
avbctl get-verity            verity is enabled on slot with suffix _a.
avbctl get-verification      verification is enabled on slot with suffix _a.
AVB / current slot           PASS
vbmeta partition             vbmeta_a
vbmeta image exists          1

-- partitions (dynamic super) ---
ro.boot.dynamic_partitions   true
lpdump logical partitions    product_a,product_b,system_a,system_b,system_ext_a,system_ext_b,system_dlkm_a,system_dlkm_b,odm_a,odm_b,vendor_a,vendor_b,vendor_dlkm_a,vendor_dlkm_b,odm_dlkm_a,odm_dlkm_b
A/B super layout             PASS
super device                 lrwxrwxrwx 1 root root 16 2026-12-31 08:56 /dev/block/by-name/super -> /dev/block/vda16
  by-name (first 24):
    boot_a
    boot_b
    bootconfig
    frp
    init_boot_a
    init_boot_b
    metadata
    misc
    super
    uboot_env
    userdata
    vbmeta
    vbmeta_a
    vbmeta_b
    vbmeta_system_a
    vbmeta_system_b
    vbmeta_system_dlkm_a
    vbmeta_system_dlkm_b
    vbmeta_vendor_dlkm_a
    vbmeta_vendor_dlkm_b
    vda
    vdb
    vendor_boot_a
    vendor_boot_b
  logical partitions:
    by-uuid
    com.android.adbd
    com.android.adservices
    com.android.appsearch
    com.android.art
    com.android.cellbroadcast
    com.android.configinfrastructure
    com.android.conscrypt
    com.android.crashrecovery
    com.android.extservices
    com.android.ipsec
    com.android.media
    com.android.media.swcodec
    com.android.mediaprovider
    com.android.neuralnetworks
    com.android.ondevicepersonalization
    com.android.permission
    com.android.profiling
    com.android.resolv
    com.android.scheduling

-- mounts ---
    /dev/block/dm-11 on /product type erofs (ro,seclabel,relatime,user_xattr,acl,cache_strategy=readaround)
    /dev/block/dm-13 on /vendor type erofs (ro,seclabel,relatime,user_xattr,acl,cache_strategy=readaround)
    /dev/block/dm-96 on /data type f2fs (rw,lazytime,seclabel,nosuid,nodev,noatime,background_gc=on,nogc_merge,discard,discard_unit=block,user_xattr,inline_xattr,acl,inline_data,inline_dentry,flush_merge,barrier,extent_cache,mode=adaptive,active_logs=6,reserve_root=32768,resuid=0,resgid=0,inlinecrypt,alloc_mode=reuse,checkpoint_merge,fsync_mode=posix,compress_algorithm=lz4,compress_log_size=2,compress_mode=fs,memory=normal,errors=continue)

-- fastboot / fastbootd readiness ---
sys.usb.config               adb
ro.fastbootd.enable          false
====================================================
```

### Round 19 handoff

1. Repeat unlocked HOME samples at matched uptimes and packages on multiple boots. Record early and settled gates separately. Compare actual executions and wakeups over the same idle window, not just registration counts.
2. Recheck CameraStats after 24 hours and a camera session for re-registration. Do not cancel entire namespaces or assume the Health Connect ID is stable. Keep Bluetooth, security and maintenance dependencies intact.
3. Exercise restoring the NFC client/JNI pair and Health Connect backup on a separate rebuild before claiming those configurations boot. Keep the controller, classpaths, WebView, native version derivation, camera and Cuttlefish AVB, slots and mount chain. Check new module mirrors and GitHub branch SHAs against the actual build inputs.

## Round 19

- Gated optional services and their clients together, including the BackgroundInstallControl crash fix.
- Moved first-boot defaults to SettingsProvider. The customizer exposes 11 API gates separately from package selection.
- Incremental build: `BUILD_EXIT=0`. Boot completed; Settings and Launcher3 both took focus. No `FATAL EXCEPTION` in the crash buffer; system_server stayed at PID 788.
- After returning Home: 280 named Binder services; system_server PSS 229,445 kB, Java Heap PSS 26,140 kB, 197 threads.
- Early task count exceeded the threshold; settled self-test passed 26/26. Devcheck reported slot `_a`, orange boot state, verity and verification enabled. Customizer: 28/28 passed.
- [Launcher](screenshots/round19-home.png) · [Settings](screenshots/round19-settings.png) · [Architecture](docs/ARCHITECTURE.md)

## Round 27 post-soak verification

The incremental build of `4496f3ffa` completed with `BUILD_EXIT=0` in 5m38s. Cuttlefish boot `f882ee03-d800-4cd7-aa35-4e92dce3e571` reached `sys.boot_completed=1`, Round 27, SELinux Enforcing. On 2027-01-02, `system_server` stayed PID 753 from 03:45:11 through 03:49:41 UTC (270 seconds including a 190-second sleep) and through the subsequent probes and screenshots. No restarts were observed.

The name-only Binder census counted 216 services after the soak and 217 after the APK probes (both below 220). The reference RIL interface `buried_eth0` was present. Ethernet reported `eth1` up but Android had no active default network. No cell-broadcast receiver process or start event was observed. The crash buffer was empty, with no crash/ANR events, SELinux AVC denials or audit-loss markers through the final capture.

`droidless-selftest.sh` passed 28/28 (358 tasks, one-minute load 0.07). `droidless-devcheck.sh` exited 0. The 14-project rebase audit reported `AUDIT_STATUS=clean`. All six target-SDK 27/35 NSC and disabled-client probes passed: legacy, modern, explicit allow and deny, domains and base. Both Zygotes skipped 600 classes. After UI capture, `system_server` had 183 threads, 209,046 KiB PSS and 388,152 KiB RSS. Fresh screenshots show the Launcher3 Home screen and Settings homepage.

Live screenshots: [Home](screenshots/droidless-round27-home.png) · [Settings](screenshots/droidless-round27-settings.png)

## Round 28 clean-boot acceptance

The final Round 28 image booted at 2027-01-02 11:00 UTC with boot ID `693f5849-c23b-4c31-bcab-bdc89e4bc3df`, `ro.droidless.round=28`, `sys.boot_completed=1`, SELinux Enforcing and boot animation stopped. During the 190-second settled soak, `system_server` remained PID 755 (156 threads; 213,313 KiB PSS, 383,472 KiB RSS). The self-test measured 381 tasks and one-minute load 0.28; the crash buffer contained zero fatal exceptions. `buried_eth0` remained present and no cell-broadcast receiver was running.

The acceptance gate passed 28/28, devcheck exited 0, and the Tier-10 configuration had 205 registered Binder services in the name-only census. The exact fresh-boot kernel log had zero AVC denials and zero audit-loss markers; the 15-project rebase audit reported `AUDIT_STATUS=clean`. Both Zygotes passed the preload check (`zygote64=530`, `zygote=531`, `skipped=653 each`). All six NSC probes passed: legacy, modern, allow, deny, domains and base. The Scudo zero-on-free probe passed at 64, 256, 1024 and 4096 bytes (`freed_nonzero=0` for every size).

Verified sysctls: `kernel.perf_event_paranoid=3`, `kernel.kptr_restrict=2`, `kernel.dmesg_restrict=1`, `kernel.unprivileged_bpf_disabled=0`, `kernel.sysrq=0`, `net.ipv4.conf.all.rp_filter=1`, IPv4 and IPv6 `accept_redirects=0`, and `net.ipv4.icmp_echo_ignore_broadcasts=1`. The lockscreen auto-reboot path was exercised; the kernel log records `reboot,droidless-lock-timeout`. Round 28 UI captures: [Home](screenshots/droidless-round28-home.png) · [Settings app-drawer launch screen](screenshots/droidless-round28-settings.png).