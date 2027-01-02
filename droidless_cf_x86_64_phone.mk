# droidless Cuttlefish x86_64 phone product — Android 15.
# Real-device boot chain: U-Boot -> AVB vbmeta_a/b -> A/B slots -> super dynamic
# partitions. Inherits the Cuttlefish phone target, then layers the droidless
# vendor/overlay/props stack on top (the package denylist is applied in
# build/make/core/product_config.mk after product-var expansion).
$(call inherit-product, device/google/cuttlefish/vsoc_x86_64/phone/aosp_cf.mk)
$(call inherit-product, vendor/droidless/config/common.mk)
$(call inherit-product, device/droidless/droidless_base.mk)

PRODUCT_NAME := droidless_cf_x86_64_phone
PRODUCT_DEVICE := vsoc_x86_64
PRODUCT_BRAND := droidless
PRODUCT_MODEL := Droidless Cuttlefish x86_64 phone
PRODUCT_MANUFACTURER := droidless

# Opt in only for the Droidless CF product, not the host or other products.
SOONG_CONFIG_NAMESPACES += droidless
SOONG_CONFIG_droidless += scudo_hardened
SOONG_CONFIG_droidless_scudo_hardened := true

PRODUCT_ENFORCE_ARTIFACT_PATH_REQUIREMENTS := relaxed
# vendor/droidless/config/build_helpers.mk installs sensitive_pn.xml into
# system/etc/, which generic_system.mk declares as its own artifact path.
PRODUCT_ARTIFACT_PATH_REQUIREMENT_ALLOWED_LIST += system/etc/sensitive_pn.xml
PRODUCT_ARTIFACT_PATH_REQUIREMENT_ALLOWED_LIST += product/etc/init/init.droidless.rc

# The Cuttlefish product selects its own BoardConfig; add init tracefs policy here.
PRODUCT_PRIVATE_SEPOLICY_DIRS += device/droidless/sepolicy/private

# shell_and_utilities_system requires tcpdump transitively, after the product
# denylist runs. Keep its other Android 15 members, including the ADB shell.
PRODUCT_PACKAGES += \
    auditctl awk bc bzip2 fsck.exfat ldd logwrapper mini-keyctl \
    mkfs.exfat mkshrc newfs_msdos reboot settaskprofile sh toolbox toybox ziptool

# --- round 3: Cuttlefish idle-load fixes ---
# The Cuttlefish product ships a vendor init.rc that launches a serial logcat
# forwarder (`logcat -b all -f /dev/hvc2 *:V`) as class main. On this guest it
# was the hottest process at idle (10% CPU, 178 MB of compose log). Drop the
# service name from the denylist's module list and kill the rc itself so no
# init service is defined at all.
PRODUCT_COPY_FILES := $(filter-out device/google/cuttlefish/shared/config/seriallogging.rc:%,$(PRODUCT_COPY_FILES))

# traced / traced_probes / heapprofd are started by perfetto.rc on
# persist.traced.enable. base_system.mk hard-sets that property to 1, so the
# droidless override in props.mk loses. Re-assert it here at the end of the
# product stack and stop the daemons if anything races us.
# Round 9: system-owned tracing keys must ride /product/etc/build.prop; in
# /vendor/build.prop init rejects them with "SELinux permission check failed".
PRODUCT_PRODUCT_PROPERTIES += \
    persist.traced.enable=0 \
    persist.traced_perf.enable=0 \
    persist.device_config.global_settings.sys_traced=0 \
    ro.statsd.enable=false

# Cuttlefish ships tombstone_transmit in product/etc/init/init.rc (copied from
# shared/config/init.product.rc). Same trick: the service is harmless but the
# daemon only exists to push tombstones to the host over vsock; no host
# consumer on this bench, so don't start it.
PRODUCT_COPY_FILES := $(filter-out device/google/cuttlefish/shared/config/init.product.rc:%,$(PRODUCT_COPY_FILES))

# Droidless 15 identity.
# NOTE (round 4): do NOT override ro.build.version.release / .codename /
# .all_codenames here. Forcing release=15 + codename=REL makes
# derive_classpath abort ("Artifact with a known codename VanillaIceCream
# must be recompiled with a finalized integer version"), so
# /data/system/environ/classpath is never written, BOOTCLASSPATH stays empty
# and zygote dies at boot. The tree's VanillaIceCream (pre-REL) codename is
# left untouched; only display id + flavor are branded.
# Brand keys belong in the product namespace (same init SELinux context).
PRODUCT_PRODUCT_PROPERTIES += \
    ro.build.display.id=droidless-v15.0-UNOFFICIAL \
    ro.build.version.incremental=droidless.20261231.a \
    ro.build.flavor=droidless_cf_x86_64_phone-userdebug

# Cuttlefish phone vendor sets default_network=9. Keep that value, and expose
# fastbootd rather than inheriting droidless's goldfish-only overrides.
PRODUCT_PROPERTY_OVERRIDES := $(filter-out ro.telephony.default_network=0 ro.fastbootd.enable=false,$(PRODUCT_PROPERTY_OVERRIDES))

# --- round 4: low-memory / process ceiling tuning (3 GB guest) ---
# Boot in a 3072 MB crosvm guest; AOSP's defaults target 4-8 GB devices.
# Keep heap small, capped cached-process count at 16 (already in config-perf),
# and shrink the activity-manager empty-process / background limits.
# Round 9: these are /system-owned ro./persist. keys. Written through
# PRODUCT_PROPERTY_OVERRIDES they land in /vendor/build.prop, where init parses
# under the vendor context and SELinux refuses them ("SELinux permission check
# failed"), so they silently never applied in rounds 4-8. /product/etc/build.prop
# is parsed under the init context and is accepted.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.activity_manager.max_cached_processes=16 \
    ro.config.low_ram=false \
    persist.sys.purgeable_assets=1 \
    ro.sys.fw.bg_apps_limit=4 \
    ro.sys.fw.bg_cached_max=2 \
    ro.sys.fw.bg_empty_proc_delay=5

# Round 4: ART / heap / LMKD tuning lives once in vendor/droidless/config/props.mk
# (a second assignment of the same key here is a fatal duplicate sysprop).

PRODUCT_SYSTEM_PROPERTIES += ro.droidless.target=droidless_cf_x86_64_phone

# Preserve the vendor post-fs-data rename to buried_eth0; reference RIL uses
# that interface name for its PPP path to the cellular modem.
# Round 9: ro.droidless.* must live in /product/etc/build.prop, which init loads
# with the init context. The copies in /vendor/build.prop (PRODUCT_PROPERTY_OVERRIDES)
# are rejected with "SELinux permission check failed" (vendor/build.prop is
# parsed under vendor context), which is why `getprop ro.droidless.round` read
# empty in rounds 6-8 even though the file carried the line.
PRODUCT_PRODUCT_PROPERTIES += \
    ro.droidless.sim=real_device \
    ro.droidless.round=29 \
    ro.droidless.harden_sysctls?=true \
    ro.droidless.footprint=minimal \
    ro.droidless.power.round=5 \
    ro.droidless.doze.tuned=1

# Round-3 stalls: droidless init extras (late_start stop of tracing/statsd/
# tombstone/seriallogging/update_engine + Cuttlefish sample HALs).
PRODUCT_COPY_FILES += \
    device/droidless/init.droidless.rc:$(TARGET_COPY_OUT_PRODUCT)/etc/init/init.droidless.rc \
    device/droidless/etc/droidless-preload-denylist.txt:$(TARGET_COPY_OUT_PRODUCT)/etc/droidless-preload-denylist.txt
# ================= ROUND 5: BOOT / POWER / WAKES =================
# Round 5 keeps every verified guardrail (Bluetooth HAL, ContactsProvider,
# statsd APEX, VanillaIceCream pre-REL codename) and adds only real,
# framework-read knobs:

# Doze tuning is a Settings.Global key (device_idle_constants), applied at
# late_start by init.droidless.rc (settings put global). We also pin the
# default light-idle/doze timeouts lower for this always-idle guest.

# Low-memory: round-4 ceilings stay single-sourced in vendor/droidless/
# config/props.mk. Round 5 adds lmkd reclaim aggressiveness for the 3 GB
# guest (real keys: ro.lmk.* read by lmkd/lowmemorykiller cmd).
PRODUCT_VENDOR_PROPERTIES += \
    ro.lmk.use_minfree_levels=true \
    ro.lmk.kill_timeout_ms=100

# Boot-time: skip boot animation and framework preload churn.
PRODUCT_SYSTEM_DEFAULT_PROPERTIES += \
    ro.config.fw_boot_anim=false

# Round 5 marker props (diagnostics only) live in PRODUCT_PRODUCT_PROPERTIES above.

# Round 5: two more init services stopped in init.droidless.rc at late_start
# (nfc_hal_service was restarting with no NFC hardware; mdnsd has no peers).
# Guardrail: Bluetooth HAL (GceEventReporter) is NOT touched here.

# ================= ROUND 6: PARTITION FOOTPRINT =================
# Media: AOSP's AllAudio.mk copies 219 ogg files into product/media/audio
# (~8.6 MB). The only three the firmware actually points at are
# ro.config.ringtone=Ring_Synth_04.ogg, ro.config.notification_sound=pixiedust.ogg
# and ro.config.alarm_alert=Alarm_Classic.ogg (verified live via `settings get
# system ...` → media/internal/audio/media/... canonical=1). Keep those three
# plus the ui/ keyclick set (24 files), drop the remaining 192 ringtones,
# notifications and alarms from PRODUCT_COPY_FILES.
# Round 6 marker props moved to PRODUCT_PRODUCT_PROPERTIES (see above).

# Round 9: incremental stamp is set once, above (duplicate broke post_process_props).

# Round 6: no legacy-VNDK compat APEXes. device/google/cuttlefish/shared/phone/
# device_vendor.mk sets PRODUCT_EXTRA_VNDK_VERSIONS := 30 31 32 33 34, which
# ships five com.android.vndk.v3x.apex bundles on /system_ext (374 MB of the
# 334 MB-compressed image). This target boots its own vendor (ro.vndk.version=35,
# ro.board.api_level=202504), so the 30..34 snapshots have no consumer here.
PRODUCT_EXTRA_VNDK_VERSIONS :=

_ROUND6_AUDIO_DROP := $(foreach f,$(PRODUCT_COPY_FILES),\
    $(if $(findstring /media/audio/,$(f)),\
        $(if $(or $(findstring /media/audio/ui/,$(f)),\
                  $(findstring Ring_Synth_04.ogg,$(f)),\
                  $(findstring pixiedust.ogg,$(f)),\
                  $(findstring Alarm_Classic.ogg,$(f))),,$(f))))
PRODUCT_COPY_FILES := $(filter-out $(_ROUND6_AUDIO_DROP),$(PRODUCT_COPY_FILES))

# ================= ROUND 7: FONT-FOOTPRINT TRIM =================
# handheld_system inherits external/noto-fonts/fonts.mk (~208 font modules,
# 86 MB in /system/fonts). The framework's FontListParser silently filters
# non-existing font files (allowNonExistingFile=false, parse returns null for
# missing), so dropping unreferenced script families is safe: keep what
# fonts.xml/font_fallback.xml name for en-US + emoji + CJK + the default
# Roboto/Droid fallbacks, drop the rest.
_ROUND7_KEEP_FONTS := AndroidClock.ttf DroidSans.ttf DroidSans-Bold.ttf DroidSansMono.ttf \
    Roboto-Regular.ttf RobotoStatic-Regular.ttf RobotoFlex-Regular.ttf \
    NotoColorEmoji.ttf NotoColorEmojiFlags.ttf NotoSansCJK-Regular.ttc \
    font_fallback.xml fonts.xml font_fallback_cjkvf.xml fonts_cjkvf.xml
_ROUND7_FONT_DROP := $(foreach f,$(PRODUCT_PACKAGES),\
    $(if $(filter %.ttf %.otf %.ttc,$(f)),\
        $(if $(filter-out $(_ROUND7_KEEP_FONTS),$(notdir $(f))),$(f))))
PRODUCT_PACKAGES := $(filter-out $(_ROUND7_FONT_DROP),$(PRODUCT_PACKAGES))

# Round 13: precompile system_server with the speed compiler filter.
# The Round-12 event profile shows the regression before PM scan (PM scan is
# only ~0.7 s); system_server startup is the largest controllable window.
# Keep boot jars, Bluetooth, ContactsProvider and all first-stage mounts intact.
PRODUCT_SYSTEM_SERVER_COMPILER_FILTER := speed

# Round 12: only the CF profile stops these virtual radios. Do not disturb
# the boot JARs, vendor VINTF declarations or the HALs used by Bluetooth.
PRODUCT_COPY_FILES += device/droidless/etc/droidless-unavailable-radios.xml:$(TARGET_COPY_OUT_PRODUCT)/etc/permissions/droidless-unavailable-radios.xml
PRODUCT_COPY_FILES += device/droidless/etc/droidless-cf-components.xml:$(TARGET_COPY_OUT_PRODUCT)/etc/sysconfig/droidless-cf-components.xml
PRODUCT_PACKAGE_OVERLAYS += device/droidless/overlay_cf
PRODUCT_ENFORCE_RRO_EXCLUDED_OVERLAYS += device/droidless/overlay_cf
