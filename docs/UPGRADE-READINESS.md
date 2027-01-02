# Round 29 upgrade readiness

Target: droidless_cf_x86_64_phone, VanillaIceCream, SDK 35.

Keep DataLoaderManagerService enabled: native IncrementalService requires it.
Keep Scudo and bionic unchanged. Recheck the ConnectivityManager OEM_DENY_1
chain is dedicated to this policy on each platform upgrade. Preserve system
and shared UID exclusions and refresh membership on user/package changes.

Source check: camera2.marshal and camera2.utils bring prefix matches from
653 to 703. Classes remain loadable. This is not a runtime measurement.

Release checks pending: audit Binder dependencies before enabling cuts,
verify build exit and product marker, save early events for both Zygotes,
check stable boot ID and system_server PID over 190 seconds, check AVCs,
audit loss, crashes, selftest, devcheck, clipboard and network controls,
HOME and Settings rendering, source audit, and remote manifest pins.
