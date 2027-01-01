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
#   FASTBOOT_SERIAL=tcp:... droidless-devcheck.sh --bootloader
#     Standalone getvar only; enter/leave the bootloader separately.
# Exit codes: 0 healthy AVB/current slot, 2 no device, 3 failed or unavailable checks.
set -u

PRODUCT="droidless_cf_x86_64_phone"
JSON=0
PRINT_FLASH=0
PROBE_FASTBOOT=0

# U-Boot does not run adbd. Require explicit selection; never reboot or
# continue implicitly, and distinguish unsupported variables from timeouts.
if [[ ${1:-} == --bootloader ]]; then
  [[ $# == 1 && -n ${FASTBOOT_SERIAL:-} ]] || {
    echo 'Use --bootloader alone and specify FASTBOOT_SERIAL' >&2; exit 64;
  }
  fb=${FASTBOOT:-fastboot}
  rc=0
  for key in current-slot is-userspace slot-count unlocked is-logical:system_a is-logical:system_b; do
    status=0
    value=$(timeout 6 "$fb" -s "$FASTBOOT_SERIAL" getvar "$key" 2>&1) || status=$?
    # Platform-tools 35 can return 0 for a remote FAILED response.
    if [[ $key != current-slot && $key != is-userspace && $status -le 1 &&
          $value == *"FAILED (remote: 'Variable not implemented')"* ]]; then
      printf '%s: unsupported (Variable not implemented)\n' "$key"
    elif (( status == 0 )) && [[ $value != *FAILED* ]]; then
      line=$(printf '%s\n' "$value" | grep -F "$key: " | head -1)
      printf '%s\n' "${line:-$key: invalid reply}"
      case "$line" in
        'current-slot: '[ab]|'is-userspace: no'|'slot-count: 2'|'unlocked: yes'|'unlocked: no'|is-logical:system_[ab]': yes'|is-logical:system_[ab]': no') ;;
        *) rc=3 ;;
      esac
    else
      printf '%s: %s\n' "$key" "${value:-timeout}" >&2
      exit 3
    fi
  done
  exit "$rc"
fi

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
adb_cmd=("${ADB:-adb}")
if [[ -n ${ANDROID_SERIAL:-} ]]; then
  adb_cmd+=(-s "$ANDROID_SERIAL")
fi
if ! "${adb_cmd[@]}" get-state >/dev/null 2>&1; then
  echo "droidless-devcheck: no adb device (is one attached/online?)" >&2
  exit 2
fi

sh() { "${adb_cmd[@]}" shell "$1" 2>/dev/null | tr -d '\r'; }
kv() { printf '%-28s %s\n' "$1" "$2"; }

# Only these read-only queries need block-device / boot HAL access. Never
# restart adbd or change slot metadata. Non-debuggable devices use shell.
priv=()
if [[ $(sh 'id -u') != 0 && $(sh 'getprop ro.debuggable') == 1 && $(sh 'su 0 id -u') == 0 ]]; then
  priv=(su 0)
fi
probe() {
  local out
  if out=$(timeout 20 "${adb_cmd[@]}" shell "${priv[@]}" "$@") && [[ -n $out ]]; then
    printf '%s' "${out//$'\r'/}"
  else
    printf 'unavailable'
    printf 'devcheck: %s unavailable\n' "$*" >&2
  fi
}
SLOT_SUFFIX=$(sh 'getprop ro.boot.slot_suffix')
count=$(probe bootctl get-number-slots)
bootable=unavailable
logical=
current=$(probe bootctl get-current-slot)
active=$(probe bootctl get-active-boot-slot)
suffix=unavailable
successful=unavailable
if [[ $current =~ ^[01]$ ]]; then
  suffix=$(probe bootctl get-suffix "$current")
  bootable=$(probe bootctl is-slot-bootable "$current")
  # Only parse partition rows; APEX mapper entries are not super partitions.
  logical=$(probe lpdump --slot="$current" | awk '
    /^Partition table:/ {parts=1; next}
    /^Block device table:/ {exit}
    parts && $1=="Name:" {print $2}' | paste -sd, -)
  successful=$(probe bootctl is-slot-marked-successful "$current")
fi
verity=$(probe avbctl get-verity)
verification=$(probe avbctl get-verification)
health=3
layout=PASS
for part in system system_ext product vendor; do
  for side in a b; do
    [[ ,$logical, == *",${part}_${side},"* ]] || layout=FAIL
  done
done
if [[ $count == 2 && $bootable == 1 && $layout == PASS && $active == "$current" && $active =~ ^[01]$ && $suffix =~ ^_[ab]$ && $suffix == "$SLOT_SUFFIX" &&
      $successful == 1 && $verity == "verity is enabled on slot with suffix $suffix." &&
      $verification == "verification is enabled on slot with suffix $suffix." ]]; then
  health=0
fi

if [ "$JSON" -eq 1 ]; then
  python3 - "$current" "$active" "$suffix" "$successful" "$verity" "$verification" \
    "$health" "$SLOT_SUFFIX" "$count" "$bootable" "$logical" "$layout" "${adb_cmd[@]}" << 'PY'
import json, subprocess, sys
current, active, suffix, successful, verity, verification, health, boot_suffix = sys.argv[1:9]
count, bootable, logical, layout = sys.argv[9:13]
adb = sys.argv[13:]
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
  "slot_suffix": boot_suffix,
  "bootloader": prop("ro.bootloader"),
  "verified_boot_state": prop("ro.boot.verifiedbootstate"),
  "vbmeta_digest": prop("ro.boot.vbmeta.digest"),
  "apex": prop("ro.apex.updatable"),
  "dynamic_partitions": prop("ro.boot.dynamic_partitions"),
  "boot_completed": prop("sys.boot_completed"),
  "avb": verity,
  "verification": verification,
  "slot": current + "\n" + active,
  "slot_count": count,
  "current_bootable": {"1": True, "0": False}.get(bootable),
  "logical_partitions": logical.split(",") if logical else [],
  "super_layout": layout,
  "flash_locked": prop("ro.boot.flash.locked"),
  "current_slot": current,
  "active_slot": active,
  "bootctl_suffix": suffix,
  "slot_successful": {"1": True, "0": False}.get(successful),
  "healthy": health == "0",
  "by_name": sh("ls -l /dev/block/by-name 2>/dev/null | head -40"),
  "mounts": sh("cat /proc/mounts | grep -E ' /(system|vendor|product)| /data ' | head -10"),
}
print(json.dumps(rep, indent=2, sort_keys=True))
PY
  rc=$?
  (( rc == 0 )) || exit "$rc"
  exit "$health"
fi

echo "================ droidless-devcheck ================"
echo "-- device ---"
kv "product"        "$(sh 'getprop ro.product.device')"
kv "build"          "$(sh 'getprop ro.build.display.id')"
kv "bootloader"     "$(sh 'getprop ro.bootloader')"
kv "boot_completed" "$(sh 'getprop sys.boot_completed')"

echo
echo "-- A/B slots ---"
kv "ro.boot.slot_suffix" "${SLOT_SUFFIX:-<none>}"
kv "bootctl get-number-slots" "$count"
kv "current slot bootable" "$bootable"
kv "ro.boot.flash.locked" "$(sh 'getprop ro.boot.flash.locked')"
kv "bootctl get-current-slot" "$current"
kv "bootctl get-active-boot-slot" "$active"
kv "bootctl get-suffix" "$suffix"
kv "is-slot-marked-successful" "$successful"
slot_suffixes="$(sh 'ls /dev/block/by-name/boot_[ab] 2>/dev/null | sed "s/.*_//" | sort -u | tr "\n" " "')"
kv "slots present" "${slot_suffixes:-<not a/b device>}"

echo
echo "-- AVB / verified boot ---"
kv "ro.boot.verifiedbootstate" "$(sh 'getprop ro.boot.verifiedbootstate')"
kv "ro.boot.vbmeta.digest"     "$(sh 'getprop ro.boot.vbmeta.digest' | cut -c1-32)..."
kv "avbctl get-verity" "$verity"
kv "avbctl get-verification" "$verification"
if (( health == 0 )); then kv "AVB / current slot" PASS; else kv "AVB / current slot" FAIL; fi
kv "vbmeta partition" "vbmeta${SLOT_SUFFIX:-}"
kv "vbmeta image exists" "$(sh "ls -l /dev/block/by-name/vbmeta${SLOT_SUFFIX:-} 2>/dev/null | wc -l")"

echo
echo "-- partitions (dynamic super) ---"
kv "ro.boot.dynamic_partitions" "$(sh 'getprop ro.boot.dynamic_partitions')"
kv "lpdump logical partitions" "$logical"
kv "A/B super layout" "$layout"
kv "super device" "$(sh 'ls -l /dev/block/by-name/super 2>/dev/null')"
echo "  by-name (first 24):"
sh 'ls /dev/block/by-name 2>/dev/null' | head -24 | sed 's/^/    /'
echo "  logical partitions:"
sh 'ls /dev/block/mapper 2>/dev/null' | head -20 | sed 's/^/    /'

echo
echo "-- mounts ---"
sh 'cat /proc/mounts | grep -E " /(system|vendor|product|data) " ' | sed 's/^/    /' | head -8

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
exit "$health"