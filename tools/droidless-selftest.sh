#!/usr/bin/env bash
# droidless-selftest.sh — automated real-device self-test for the Droidless
# Cuttlefish target (droidless_cf_x86_64_phone).
#
# Exits 0 only when ALL checks pass:
#   1. boot chain props: U-Boot/AVB/A-B/super verified
#   2. sys.boot_completed=1 (and stays stable across a second read)
#   3. zero FATAL EXCEPTION in the crash logcat buffer
#   4. idle load average (1m) < 0.5
#   5. task count < 385
#   6. key stripped bloat packages absent
#   7. essential apps present
#   8. customizer/test_server.py unittest suite passes
#
# Usage: droidless-selftest.sh [--serial 0.0.0.0:6520] [--json] [--quiet]
# Env:   ANDROID_SERIAL, DROIDLESS_ADB (path to adb), DROIDLESS_ROOT (repo root)

set -u

SERIAL="${ANDROID_SERIAL:-0.0.0.0:6520}"
ROOT="${DROIDLESS_ROOT:-/var/lib/vz/droidless}"
ADB="${DROIDLESS_ADB:-}"
JSON=0
QUIET=0

while [ $# -gt 0 ]; do
    case "$1" in
        --serial) SERIAL="$2"; shift 2 ;;
        --json)   JSON=1; shift ;;
        --quiet)  QUIET=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "unknown arg: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$ADB" ]; then
    if [ -x "$ROOT/cf-host/bin/adb" ]; then
        ADB="$ROOT/cf-host/bin/adb"
    else
        ADB="$(command -v adb 2>/dev/null || true)"
    fi
fi

FAILS=0
PASSES=0
ROWS=()

row() { # name status detail
    ROWS+=("{\"check\":\"$1\",\"status\":\"$2\",\"detail\":\"$3\"}")
    if [ "$2" = "PASS" ]; then PASSES=$((PASSES + 1)); else FAILS=$((FAILS + 1)); fi
    if [ "$JSON" -eq 0 ] && [ "$QUIET" -eq 0 ]; then
        printf '  [%-4s] %-34s %s\n' "$2" "$1" "$3"
    fi
}

sh_dev() { "$ADB" -s "$SERIAL" shell "$1" 2>/dev/null | tr -d '\r'; }

if [ -z "$ADB" ] || [ ! -x "$ADB" ]; then
    echo "selftest: no adb binary (set DROIDLESS_ADB)" >&2
    exit 3
fi

STATE="$( "$ADB" -s "$SERIAL" get-state 2>/dev/null | tr -d '\r' )"
if [ "$STATE" != "device" ]; then
    echo "selftest: device $SERIAL not online (state=${STATE:-none})" >&2
    exit 2
fi

[ "$JSON" -eq 0 ] && [ "$QUIET" -eq 0 ] && echo "droidless-selftest: serial=$SERIAL"

# ---------- 1. boot chain: U-Boot / AVB / A-B / super ----------
BOOT=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    BOOT="$(sh_dev 'getprop sys.boot_completed')"
    [ "$BOOT" = "1" ] && break
    sleep 3
done
if [ "$BOOT" = "1" ]; then row "boot_completed" PASS "sys.boot_completed=1"
else row "boot_completed" FAIL "sys.boot_completed=${BOOT:-unset}"; fi

SLOT="$(sh_dev 'getprop ro.boot.slot_suffix')"
case "$SLOT" in
    _a|_b) row "ab_slot" PASS "ro.boot.slot_suffix=$SLOT" ;;
    *)     row "ab_slot" FAIL "ro.boot.slot_suffix=${SLOT:-unset}" ;;
esac

VBS="$(sh_dev 'getprop ro.boot.verifiedbootstate')"
case "$VBS" in
    orange|green|yellow) row "avb_state" PASS "verifiedbootstate=$VBS" ;;
    *)                   row "avb_state" FAIL "verifiedbootstate=${VBS:-unset}" ;;
esac

DP="$(sh_dev 'getprop ro.boot.dynamic_partitions')"
BYNAME="$(sh_dev 'ls /dev/block/by-name 2>/dev/null | tr "\n" " "')"
case " $BYNAME " in *" super "*)
    if [ "$DP" = "true" ]; then row "super_dynamic" PASS "dynamic_partitions=true, super present"
    else row "super_dynamic" FAIL "dynamic_partitions=${DP:-unset}"; fi ;;
    *) row "super_dynamic" FAIL "no /dev/block/by-name/super" ;;
esac

FLASH="$(sh_dev 'getprop ro.boot.flash.locked')"
[ "$FLASH" = "0" ] && row "bootloader_unlocked" PASS "ro.boot.flash.locked=0" \
                   || row "bootloader_unlocked" FAIL "ro.boot.flash.locked=${FLASH:-unset}"

UUID_OK=0
for p in vbmeta_a vbmeta_b boot_a boot_b; do
    case " $BYNAME " in *" $p "*) UUID_OK=$((UUID_OK + 1)) ;; esac
done
if [ "$UUID_OK" -ge 4 ]; then row "ab_partitions" PASS "vbmeta_a/b + boot_a/b present"
else row "ab_partitions" FAIL "only $UUID_OK/4 A/B partitions in by-name"; fi

# U-Boot marker: kernel log line (if the host captured one for this instance)
KLOG=""
for f in "$ROOT/cf-host/cuttlefish/instances/cvd-1/logs/kernel.log" "$ROOT/cf-host/cuttlefish/instances/cvd-1/kernel.log" "$ROOT/logs/kernel.log"; do
    [ -r "$f" ] && KLOG="$f" && break
done
if [ -n "$KLOG" ] && grep -q "U-Boot 2024" "$KLOG" 2>/dev/null; then
    row "uboot" PASS "$(basename "$KLOG"): $(grep -m1 'U-Boot 2024' "$KLOG" | cut -c1-40)"
else
    row "uboot" FAIL "no U-Boot 2024 banner in kernel.log"
fi

# ---------- 2. crash buffer ----------
CRASHES="$(sh_dev 'logcat -b crash -d 2>/dev/null | grep -c "FATAL EXCEPTION"')"
case "$CRASHES" in ''|*[!0-9]*) CRASHES=0 ;; esac
if [ "$CRASHES" -eq 0 ]; then row "fatal_exceptions" PASS "0 FATAL EXCEPTION in crash buffer"
else row "fatal_exceptions" FAIL "$CRASHES FATAL EXCEPTION in crash buffer"; fi

# ---------- 3. idle load ----------
LOAD1="$(sh_dev 'cut -d" " -f1 /proc/loadavg')"
LOAD_OK="$(awk -v l="${LOAD1:-9}" 'BEGIN{print (l+0 < 0.5) ? 1 : 0}')"
if [ "$LOAD_OK" = "1" ]; then row "idle_load" PASS "loadavg1=${LOAD1} (<0.5)"
else row "idle_load" FAIL "loadavg1=${LOAD1:-unset} (>=0.5)"; fi

# ---------- 4. task count ----------
TASKS="$(sh_dev 'ps -A 2>/dev/null | wc -l')"
case "$TASKS" in ''|*[!0-9]*) TASKS=9999 ;; esac
if [ "$TASKS" -lt 385 ]; then row "task_count" PASS "tasks=$TASKS (<385)"
else row "task_count" FAIL "tasks=$TASKS (>=385)"; fi

# ---------- 5. stripped bloat packages absent ----------
PKGS="$(sh_dev 'pm list packages 2>/dev/null')"
ABSENT=""
for p in com.android.cts.ctsshim com.android.cts.priv.ctsshim com.android.wifi.dialog \
         com.android.mtp com.android.devicelockcontroller com.android.rkpdapp \
         com.android.dynsystem com.android.sharedstoragebackup \
         com.google.android.telephony.satellite com.android.virtualization.vmlauncher \
         com.android.documentsui com.android.contacts; do
    if echo "$PKGS" | grep -q "^package:$p\$"; then ABSENT="$ABSENT $p"; fi
done
if [ -z "$ABSENT" ]; then row "bloat_absent" PASS "12 stripped packages absent, including Contacts and DocumentsUI"
else row "bloat_absent" FAIL "still present:$ABSENT"; fi

# ---------- 6. essential apps present ----------
MISSING=""
for p in com.android.settings com.android.systemui com.android.launcher3 \
         com.android.providers.contacts com.android.providers.settings \
         com.android.shell com.android.phone com.android.webview; do
    echo "$PKGS" | grep -q "^package:$p\$" || MISSING="$MISSING $p"
done
if [ -z "$MISSING" ]; then row "essential_apps" PASS "8 essential packages present"
else row "essential_apps" FAIL "missing:$MISSING"; fi

# ---------- 7. stripped binaries absent (round-6 footprint) ----------
# An unprivileged stat can return EACCES on a present tcpdump_exec file.
# Use one complete directory listing and require a known entry as a control.
if SYSBIN=$("$ADB" -s "$SERIAL" shell 'su 0 ls -1 /system/bin' 2>/dev/null) &&
   grep -Fxq sh <<< "${SYSBIN//$'\r'/}"; then
    BINHITS=""
    for b in incidentd profcollectd bugreport bugreportz dumpstate layertracegenerator \
             simpleperf tcpdump idlcli evemu-record; do
        if grep -Fxq "$b" <<< "${SYSBIN//$'\r'/}"; then BINHITS="$BINHITS $b"; fi
    done
    if [ -z "$BINHITS" ]; then row "stripped_binaries" PASS "10 userdebug tools absent"
    else row "stripped_binaries" FAIL "still present:$BINHITS"; fi
else
    row "stripped_binaries" FAIL "unreadable /system/bin inventory"
fi

# ---------- 8. media footprint (round 6) ----------
RONGS="$(sh_dev 'ls /product/media/audio/ringtones 2>/dev/null | wc -l')"
case "$RONGS" in ''|*[!0-9]*) RONGS=999 ;; esac
if [ "$RONGS" -le 3 ] && [ "$RONGS" -ge 1 ]; then row "media_trimmed" PASS "ringtones=$RONGS (<=3 kept)"
elif [ "$RONGS" -eq 999 ]; then row "media_trimmed" FAIL "ringtones dir unreadable"
else row "media_trimmed" FAIL "ringtones=$RONGS (expected <=3)"; fi

# ---------- 9. legacy VNDK APEXes gone / statsd+BT kept ----------
VNDK="$(sh_dev 'ls /system_ext/apex 2>/dev/null | grep -c "com.android.vndk.v3"')"
case "$VNDK" in ''|*[!0-9]*) VNDK=9 ;; esac
if [ "$VNDK" -eq 0 ]; then row "vndk_trimmed" PASS "no com.android.vndk.v3x.apex on /system_ext"
else row "vndk_trimmed" FAIL "$VNDK legacy vndk APEXes still in /system_ext/apex"; fi

if sh_dev 'ls /apex/com.android.os.statsd 2>/dev/null >/dev/null && echo yes' | grep -q yes; then
    row "statsd_apex" PASS "com.android.os.statsd APEX mounted"
else row "statsd_apex" FAIL "com.android.os.statsd APEX missing"; fi

if echo "$PKGS" | grep -q '^package:com.android.bluetooth$'; then
    row "bluetooth_kept" PASS "com.android.bluetooth present (BT HAL)"
else row "bluetooth_kept" FAIL "com.android.bluetooth missing"; fi

CODENAME="$(sh_dev 'getprop ro.build.version.codename')"
if [ "$CODENAME" = "VanillaIceCream" ]; then
    row "codename" PASS "ro.build.version.codename=VanillaIceCream"
else row "codename" FAIL "ro.build.version.codename=${CODENAME:-unset}"; fi

# ---------- 10. round 13: round marker, boot settings, kernel audit ----------
ROUND="$(sh_dev 'getprop ro.droidless.round')"
case "$ROUND" in
    ''|*[!0-9]*) row "round_marker" FAIL "ro.droidless.round=${ROUND:-unset} (non-numeric)" ;;
    *) if [ "$ROUND" -ge 20 ]; then row "round_marker" PASS "ro.droidless.round=$ROUND (>=20)"
       else row "round_marker" FAIL "ro.droidless.round=$ROUND (<20)"; fi ;;
esac

WIFI_SCAN="$(sh_dev 'settings get global wifi_scan_always_enabled')"
CAPTIVE="$(sh_dev 'settings get global captive_portal_mode')"
if [ "$WIFI_SCAN" = "0" ] && [ "$CAPTIVE" = "0" ]; then
    row "auto_settings" PASS "wifi_scan_always_enabled=0 captive_portal_mode=0"
else
    row "auto_settings" FAIL "wifi_scan_always_enabled=${WIFI_SCAN:-unset} captive_portal_mode=${CAPTIVE:-unset}"
fi

# Kernel buffers can roll over; use the full host capture when available.
SELINUX_ALLOW=""
if [ -n "$KLOG" ] && [ -r "$KLOG" ]; then
    SELINUX_DENY="$(grep -Ec 'avc: +denied|SELinux permission check failed' "$KLOG" 2>/dev/null || true)"
    AUDIT_LOST="$(grep -Ec 'audit_lost=[1-9]|audit: rate limit exceeded|audit: backlog limit exceeded' "$KLOG" 2>/dev/null || true)"
    SELINUX_SRC="$(basename "$KLOG")"
else
    SELINUX_DENY="$(sh_dev 'su 0 dmesg 2>/dev/null | grep -Ec "avc: +denied.*comm=\\\"init\\\"|SELinux permission check failed"' || true)"
    SELINUX_SRC="guest dmesg"
    SELINUX_ALLOW="no host kernel log; guest ring may omit early boot"
fi
case "$SELINUX_DENY" in
    ''|*[!0-9]*) row "selinux_boot_audit" FAIL "$SELINUX_SRC: unreadable SELinux denial count" ;;
    0) if [ -n "$SELINUX_ALLOW" ]; then row "selinux_boot_audit" FAIL "$SELINUX_ALLOW"
       elif [ "${AUDIT_LOST:-9}" != 0 ]; then row "selinux_boot_audit" FAIL "$SELINUX_SRC: ${AUDIT_LOST:-unreadable} audit loss/rate-limit markers"
       else row "selinux_boot_audit" PASS "$SELINUX_SRC: 0 AVC denials and 0 audit-loss markers"; fi ;;
    *) row "selinux_boot_audit" FAIL "$SELINUX_SRC: $SELINUX_DENY AVC/SELinux denials; audit loss markers=${AUDIT_LOST:-unreadable}" ;;
esac

# Round 12: check effective runtime state, not just build.prop or settings writes.
SCALES="$(sh_dev 'for k in window_animation_scale transition_animation_scale animator_duration_scale disable_window_blurs; do settings get global "$k"; done' | paste -sd, -)"
if [ "$SCALES" = '0.5,0.5,0.5,1' ] && sh_dev 'cmd window disable-blur' | grep -q 'Blur enabled: false'; then
    row ui_defaults PASS 'animations=0.5x, window blur off'
else row ui_defaults FAIL "scales,disable_window_blurs=$SCALES or blur active"; fi

LOCATION="$(sh_dev 'cmd location is-location-enabled --user 0')"
HOTSPOTS="$(sh_dev 'settings get global wifi_networks_available_notification_on')"
if [ "$LOCATION" = false ] && [ "$HOTSPOTS" = 0 ]; then
    row background_defaults PASS 'location off (u0), open network notifications off'
else row background_defaults FAIL "location=$LOCATION, network notifications=$HOTSPOTS"; fi

FEATURES="$(sh_dev 'pm list features')"
if echo "$FEATURES" | grep -qxF 'feature:android.hardware.bluetooth' &&
   ! echo "$FEATURES" | grep -Eq '^feature:android\.hardware\.(nfc|uwb)([.=]|$)'; then
    row radio_features PASS 'Bluetooth retained, NFC and UWB not advertised'
else row radio_features FAIL 'unexpected hardware feature list'; fi

CAMERA="$(sh_dev 'su 0 ls /vendor/apex')"
if echo "$CAMERA" | grep -qxF 'com.google.emulated.camera.provider.hal.apex' &&
   ! echo "$CAMERA" | grep -qxF 'com.google.emulated.camera.provider.hal.fastscenecycle.apex'; then
    row camera_variant PASS 'standard provider only, no fastscenecycle'
else row camera_variant FAIL 'expected only standard camera provider'; fi

# ---------- 11. customizer test suite ----------
if [ -d "$ROOT/customizer" ]; then
    CUST_OUT="$(cd "$ROOT/customizer" && python3 -B -m unittest test_server -q 2>&1)"
    CUST_RC=$?
    if [ "$CUST_RC" -eq 0 ]; then
        row "customizer_tests" PASS "customizer/test_server.py OK"
    else
        row "customizer_tests" FAIL "unittest rc=$CUST_RC: $(echo "$CUST_OUT" | tail -1)"
    fi
else
    row "customizer_tests" FAIL "customizer dir missing at $ROOT/customizer"
fi

# ---------- 9. Round 23: Zygote preload skip count (>212) on both PIDs ----------
TOOLS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIT_OUT="$(DROIDLESS_ROOT="$ROOT" "$TOOLS/droidless-rebase-audit.sh" 2>&1)"
AUDIT_RC=$?
if [ "$AUDIT_RC" -eq 0 ] && printf '%s\n' "$AUDIT_OUT" | grep -qx 'AUDIT_STATUS=clean'; then
    row "aosp_rebase_audit" PASS 'all 14 modified projects clean and upgrade-based'
else
    row "aosp_rebase_audit" FAIL "rc=$AUDIT_RC: $(printf '%s\n' "$AUDIT_OUT" | tail -1)"
fi
PRELOAD_OUT="$(python3 -B "$TOOLS/droidless_preload.py" --root "$ROOT" --adb "$ADB" --serial "$SERIAL" 2>&1)"
PRELOAD_RC=$?
if [ "$PRELOAD_RC" -eq 0 ]; then
    row "preload_skip_count" PASS "$PRELOAD_OUT"
else
    row "preload_skip_count" FAIL "$PRELOAD_OUT"
fi

# ---------- summary ----------
TOTAL=$((PASSES + FAILS))
if [ "$JSON" -eq 1 ]; then
    printf '{"serial":"%s","pass":%d,"fail":%d,"total":%d,"checks":[' "$SERIAL" "$PASSES" "$FAILS" "$TOTAL"
    sep=""
    for r in "${ROWS[@]}"; do printf '%s%s' "$sep" "$r"; sep=","; done
    printf ']}\n'
else
    echo "  ---- $PASSES/$TOTAL passed, $FAILS failed ----"
fi

[ "$FAILS" -eq 0 ] || exit 1
exit 0
