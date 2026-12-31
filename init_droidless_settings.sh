#!/system/bin/sh
# Boot completed implies SettingsProvider is ready. device_idle_constants
# is normally null on fresh userdata, so never poll it for readiness.
set -e
trap 'log -t init_droidless_settings -p e "settings failed"' ERR

# DeviceIdleController constants (Settings.Global.device_idle_constants):
# shorten light-idle warm-up and enter deep doze sooner on this idle guest.
settings put global device_idle_constants \
"light_after_inactive_to=30000,light_pre_idle_to=45000,inactive_to=600000,min_time_to_alarm=600000,max_idle_to=3600000,idle_after_inactive_to=600000"

# No Wi-Fi / BLE / GNSS radios exist on this Cuttlefish bench: keep the
# always-on scanners and wifi wakeup off.
settings put global wifi_scan_always_enabled 0
settings put global ble_scan_always_enabled 0
# Global.location_mode is not the per-user LocationManager switch.
cmd location set-location-enabled false --user 0
settings put global wifi_networks_available_notification_on 0
settings put global wifi_sleep_policy 2
settings put global wifi_wakeup_enabled 0

# Round 16: do not keep a speculative cellular request active alongside
# Ethernet. Cellular remains available on demand; do not modify proxy, tap,
# routing, ADB, or the user-facing mobile_data switch.
settings put global mobile_data_always_on 0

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
settings put global network_avoid_bad_wifi 0
settings put global low_power_trigger_level 0
settings put global bugreport_in_power_menu 0
settings put secure screensaver_enabled 0
settings put secure screensaver_activate_on_sleep 0
settings put secure screensaver_activate_on_dock 0

# Round 17: no per-app storage survey on this disposable CF image.
# DiskStatsLoggingService checks the setting only when it runs. Also drop
# its daily idle+charging job (0x4449534b), never the whole android queue.
settings put global enable_diskstats_logging 0
if cmd jobscheduler get-job-state -u 0 android 1145656139 >/dev/null 2>&1; then
    cmd jobscheduler cancel -u 0 android 1145656139 >/dev/null ||
        log -t init_droidless_settings -p w 'diskstats job cancellation failed'
fi

# Round 18: skip the daily camera usage dump, not the camera provider.
# CameraStatsJobService uses 0xCA3E7A in Android's default namespace.
if cmd jobscheduler get-job-state -u 0 android 13254266 >/dev/null 2>&1; then
    cmd jobscheduler cancel -u 0 android 13254266 >/dev/null ||
        log -t init_droidless_settings -p w 'camera stats job cancellation failed'
fi

# Round 12: avoid software-rendered cross-window blur on SwiftShader.
# Keep all three 0.5x transitions; do not disable animation callbacks.
settings put global disable_window_blurs 1
settings put global animator_duration_scale 0.5
settings put global transition_animation_scale 0.5
settings put global window_animation_scale 0.5

log -t init_droidless_settings 'applied boot defaults'
