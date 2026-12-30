#!/usr/bin/env bash
# droidless-devcheck — real-device custom-ROM developer workflow helper.
#
# Works on a live Android device via adb (or a locally-built image tree)
# and reports, in one pass:
#   1. Partition / filesystem layout (by-name super, dynamic partitions)
#   2. A/B slot state           (ro.boot.slot_suffix, bootctl, slot metadata)
#   3. AVB / verified-boot state (avbctl, vbmeta digest, locked/unlocked)
#   4. fastboot / fastbootd readiness and the exact flash command sequence
#
# Usage:
#   droidless-devcheck.sh                 # inspect the adb-attached device
#   droidless-devcheck.sh --json          # machine-readable report
#   droidless-devcheck.sh --print-flash   # emit flash_all commands for droidless
#   droidless-devcheck.sh --fastboot      # also probe `fastboot devices`
#
# Exit codes: 0 ok, 2 no device, 3 adb error.
set -u

PRODUCT="droidless_cf_x86_64_phone"
JSON=0
PRINT_FLASH=0
PROBE_FASTBOOT=0

for arg in "$@"; do
  case "$arg" in
    --json)         JSON=1 ;;
    --print-flash)  PRINT_FLASH=1 ;;
    --fastboot)     PROBE_FASTBOOT=1 ;;
    -h|--help)      sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 64 ;;
  esac
done

# ---- adb plumbing ----------------------------------------------------------
ADB="${ADB:-adb}"
SERIAL="${ANDROID_SERIAL:-}"
if [ -n "$SERIAL" ]; then
  ADB="$ADB -s $SERIAL"
fi

if ! $ADB get-state >/dev/null 2>&1; then
  echo "droidless-devcheck: no adb device (is one attached/online?)" >&2
  exit 2
fi

sh() { $ADB shell "$1" 2>/dev/null | tr -d '\r'; }

kv() { printf '%-28s %s\n' "$1" "$2"; }

if [ "$JSON" -eq 1 ]; then
  python3 - "$ADB" << 'PY'
import json, subprocess, sys
adb = sys.argv[1].split()
def sh(cmd):
    try:
        return subprocess.run(adb + ["shell", cmd], capture_output=True,
                              text=True, timeout=20).stdout.strip()
    except Exception:
        return ""
def prop(k):
    return sh("getprop " + k)
rep = {
  "product": prop("ro.product.device"),
  "build": prop("ro.build.display.id"),
  "slot_suffix": prop("ro.boot.slot_suffix"),
  "bootloader": prop("ro.bootloader"),
  "verified_boot_state": prop("ro.boot.verifiedbootstate"),
  "vbmeta_digest": prop("ro.boot.vbmeta.digest"),
  "apex": prop("ro.apex.updatable"),
  "dynamic_partitions": prop("ro.boot.dynamic_partitions"),
  "boot_completed": prop("sys.boot_completed"),
  "avb": sh("avbctl get-verity 2>/dev/null || avbctl --help 2>&1 | head -2"),
  "slot": sh("bootctl get-current-slot 2>/dev/null; bootctl get-active-boot-slot 2>/dev/null"),
  "by_name": sh("ls -l /dev/block/by-name 2>/dev/null | head -40"),
  "mounts": sh("mount | grep -E ' /(system|vendor|product)| /data ' | head -10"),
}
print(json.dumps(rep, indent=2, sort_keys=True))
PY
  exit 0
fi

echo "================ droidless-devcheck ================"
echo "-- device ---"
kv "product"        "$(sh 'getprop ro.product.device')"
kv "build"          "$(sh 'getprop ro.build.display.id')"
kv "bootloader"     "$(sh 'getprop ro.bootloader')"
kv "boot_completed" "$(sh 'getprop sys.boot_completed')"

echo
echo "-- A/B slots ---"
SLOT_SUFFIX="$(sh 'getprop ro.boot.slot_suffix')"
kv "ro.boot.slot_suffix" "${SLOT_SUFFIX:-<none>}"
if [ -n "$SLOT_SUFFIX" ]; then
  case "$SLOT_SUFFIX" in
    _a) CUR=a; OTHER=b ;;
    _b) CUR=b; OTHER=a ;;
    *)  CUR="?"; OTHER="?" ;;
  esac
  kv "active slot" "$CUR"
  kv "next slot (flash target)" "$OTHER"
fi
bootctl_out="$(sh 'bootctl get-current-slot 2>/dev/null; bootctl get-active-boot-slot 2>/dev/null; bootctl get-slot-suffix 2>/dev/null')"
if [ -n "$bootctl_out" ]; then
  echo "  bootctl:"
  echo "$bootctl_out" | sed 's/^/    /'
fi
slot_suffixes="$(sh 'ls /dev/block/by-name/*_a 2>/dev/null | sed "s/.*_//" | sort -u | tr "\n" " "')"
kv "slots present" "${slot_suffixes:-<not a/b device>}"

echo
echo "-- AVB / verified boot ---"
kv "ro.boot.verifiedbootstate" "$(sh 'getprop ro.boot.verifiedbootstate')"
kv "ro.boot.vbmeta.digest"     "$(sh 'getprop ro.boot.vbmeta.digest' | cut -c1-32)..."
avbctl_out="$(sh 'avbctl get-verity 2>&1 | head -5')"
if echo "$avbctl_out" | grep -qi "avbctl\|verity"; then
  echo "  avbctl:"
  echo "$avbctl_out" | sed 's/^/    /'
else
  echo "  avbctl: not available in this build (use: fastboot getvar current-slot; fastboot flash vbmeta ...)"
fi
vbmeta="_a"
[ "$SLOT_SUFFIX" = "_b" ] && vbmeta="_b"
kv "vbmeta partition" "vbmeta${SLOT_SUFFIX:-}"
kv "vbmeta image exists" "$(sh "ls -l /dev/block/by-name/vbmeta${SLOT_SUFFIX:-} 2>/dev/null | wc -l")"

echo
echo "-- partitions (dynamic super) ---"
kv "ro.boot.dynamic_partitions" "$(sh 'getprop ro.boot.dynamic_partitions')"
kv "super device" "$(sh 'ls -l /dev/block/by-name/super 2>/dev/null')"
echo "  by-name (first 24):"
sh 'ls /dev/block/by-name 2>/dev/null' | head -24 | sed 's/^/    /'
echo "  logical partitions:"
sh 'ls /dev/block/mapper 2>/dev/null' | head -20 | sed 's/^/    /'

echo
echo "-- mounts ---"
sh 'mount | grep -E " /(system|vendor|product|data) " ' | sed 's/^/    /' | head -8

echo
echo "-- fastboot / fastbootd readiness ---"
fb_state="$(sh 'getprop sys.usb.config')"
kv "sys.usb.config" "$fb_state"
fb_ready="$(sh 'getprop ro.fastbootd.enable')"
kv "ro.fastbootd.enable" "${fb_ready:-<unset>}"
if [ "$PROBE_FASTBOOT" -eq 1 ]; then
  if command -v fastboot >/dev/null 2>&1; then
    echo "  fastboot devices:"
    fastboot devices 2>&1 | sed 's/^/    /'
  else
    echo "  fastboot not installed on PATH"
  fi
fi

if [ "$PRINT_FLASH" -eq 1 ]; then
  echo
  echo "-- flash sequence for $PRODUCT (slot ${SLOT_SUFFIX:-_a}) --"
  cat << FLASH
# 1) boot into bootloader, then fastbootd for logical partitions:
adb reboot bootloader
fastboot devices
fastboot getvar current-slot
# 2) boot the boot image for the active slot
fastboot flash boot${SLOT_SUFFIX:-}   out/aosp/target/product/vsoc_x86_64/boot.img
fastboot flash init_boot${SLOT_SUFFIX:-} out/aosp/target/product/vsoc_x86_64/init_boot.img
# 3) vendor_boot (contains vendor ramdisk + vendor_bootconfig)
fastboot flash vendor_boot${SLOT_SUFFIX:-} out/aosp/target/product/vsoc_x86_64/vendor_boot.img
# 4) dynamic partitions are written through fastbootd (userspace fastboot)
fastboot reboot fastboot
fastboot flash system   out/aosp/target/product/vsoc_x86_64/system.img
fastboot flash vendor   out/aosp/target/product/vsoc_x86_64/vendor.img
fastboot flash product  out/aosp/target/product/vsoc_x86_64/product.img
# 5) vbmeta last: disables verification/verity for the dev build (AVB stays
#    in the chain but the hash is re-stamped), slot-aware:
fastboot --disable-verity --disable-verification flash vbmeta${SLOT_SUFFIX:-} out/aosp/target/product/vsoc_x86_64/vbmeta.img
fastboot set_active ${SLOT_SUFFIX:-a}
fastboot reboot
FLASH
fi

echo "===================================================="
exit 0
