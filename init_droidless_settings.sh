#!/system/bin/sh
# droidless round 5+6: Doze / App Standby / background-scan / privacy tuning.
# Runs at late_start (exec'd by init as system user). Waits until the settings
# provider actually answers with a value, then applies the Settings.Global and
# Settings.Secure keys. Idempotent; no daemon left behind.
#
# Round 6 adds the privacy hardening block: captive-portal detection off,
# crash-upload / app-error action off, instant-apps off, backup + auto-restore
# off, network recommendations off, adaptive battery off.

LOG_TAG=init_droidless_settings

# Gate on a real read, not on the command exit code: `settings get` returns
# 0 even before the provider is up (it just prints "null").
i=0
while [ $i -lt 60 ]; do
    v=$(settings get global device_idle_constants 2>/dev/null)
    if [ -n "$v" ] && [ "$v" != "null" ]; then
        break
    fi
    i=$((i + 1))
    sleep 1
done

# DeviceIdleController constants (Settings.Global.device_idle_constants):
# shorten light-idle warm-up and enter deep doze sooner on this idle guest.
settings put global device_idle_constants \
"light_after_inactive_to=30000,light_pre_idle_to=45000,inactive_to=600000,min_time_to_alarm=600000,max_idle_to=3600000,idle_after_inactive_to=600000"

# No Wi-Fi / BLE / GNSS radios exist on this Cuttlefish bench: keep the
# always-on scanners and wifi wakeup off.
settings put global wifi_scan_always_enabled 0
settings put global ble_scan_always_enabled 0
settings put global location_mode 0
settings put global wifi_sleep_policy 2
settings put global wifi_wakeup_enabled 0

# Don't let apps hold the device awake indefinitely in the background.
settings put global stay_on_while_plugged_in 0

# --- round 6: privacy / telemetry defaults ---
# Captive-portal detection: no lookup against connectivitycheck.gstatic.com
# (wifi is hard-disabled on this bench; the probe is dead weight + a phone-home).
settings put global captive_portal_mode 0
settings put global captive_portal_detection_enabled 0
# Android Error Reporting (crash upload) + per-app error actions off.
settings put global send_action_app_error 0
# Instant apps (network-pulled ephemeral apps) off.
settings put global instant_apps_enabled 0
# Backup transport + auto-restore + scheduled backup off (no backup backend).
settings put global backup_enabled 0
settings put secure backup_auto_restore 0
settings put global backup_scheduling_enabled 0
# Network recommendations (cloud hotspot suggestions) off.
settings put global network_recommendations_enabled 0
# Adaptive battery (Google app-usage model) off.
settings put secure adaptive_battery_management_enabled 0
# Touch exploration / display inversion a11y telemetry defaults off.
settings put secure touch_exploration_enabled 0
settings put secure accessibility_display_inversion_enabled 0

# --- round 8: idle/wakelock hardening ---
# Drop the remaining background sync/wakelock sources that have no consumer on
# this guest (no accounts, no network sync, no radios).
settings put global auto_time 0
settings put global auto_time_zone 0
settings put global wifi_wakeup_enabled 0
settings put global ble_scan_always_enabled 0
settings put global network_avoid_bad_wifi 0
settings put global low_power_trigger_level 0
settings put global bugreport_in_power_menu 0
settings put secure screensaver_enabled 0
settings put secure screensaver_activate_on_sleep 0
settings put secure screensaver_activate_on_dock 0
settings put global animator_duration_scale 0.5
settings put global transition_animation_scale 0.5
settings put global window_animation_scale 0.5

echo "$LOG_TAG: applied (settings) after $i polls" > /dev/kmsg 2>/dev/null
exit 0
