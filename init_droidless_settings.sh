#!/system/bin/sh
# droidless round 5: Doze / App Standby / background-scan tuning.
# Runs once at late_start (exec'd by init as system user). Waits for the
# settings provider to be reachable, then applies the Settings.Global keys.
# Idempotent; no daemon left behind.

LOG_TAG=init_droidless_settings

i=0
while [ $i -lt 30 ]; do
    if settings get global device_idle_constants >/dev/null 2>&1; then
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

echo "$LOG_TAG: applied (settings)" > /dev/kmsg 2>/dev/null
exit 0
