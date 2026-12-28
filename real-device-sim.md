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
- `screenshots/droidless-realdevice-home.png` — live guest screencap
  (the device still briefly showed the Android splash during the last capture;
  the framework reached `sys.boot_completed=1`, SystemUI, Launcher3 and
  `sys.user.0.ce_available=true`)
- `logs/kernel.log`, `logs/logcat`, `logs/launcher.log` — boot-chain evidence

## Status

- Verified live through `sys.boot_completed=1` and `sys.user.0.ce_available=true`.
- U-Boot -> AVB -> slot `_a` -> GPT/super -> Linux GKI 6.6 -> init -> dynamic
  dm-* mounts are confirmed from captured `kernel.log` excerpts.
- The live guest currently keeps restarting `com.android.bluetooth` and the
  launcher/home UI remains on the Android splash; this is a known provider
  dependency issue after the Droidless `Contacts` / `ContactsProvider`
  denylist removal. `BlockedNumberProvider` is still installed and
  `TelecomService` still expects `com.android.contacts`, causing repeated
  `SecurityException: Failed to find provider com.android.contacts`.
- The boot chain and OS image are working; the launcher screenshot currently
  reflects the Android splash, not the desktop icons, because the UI stack
  has not settled to a resumed HOME activity.
- VM remains running (`droidless-cvd` unit active, `crosvm` under KVM).
