#
# droidless base definitions
# Aggressively stripped Android 15 core.
#
# NOTE: tuning/override props go through PRODUCT_PROPERTY_OVERRIDES (which the
# build dedupes against the base product). Only genuinely new ro.droidless.*
# keys may use PRODUCT_SYSTEM_PROPERTIES -- duplicates there are fatal.
#

# Identity (unique keys -- never set by the base product)
PRODUCT_SYSTEM_PROPERTIES += \
    ro.droidless.android_version=15 \
    ro.droidless.build=release \
    ro.droidless.stripped=1 \
    ro.droidless.telemetry=0 \
    ro.droidless.analytics=0

# Overrides (base product already defines some of these; overrides win)
PRODUCT_PROPERTY_OVERRIDES += \
    ro.build.display.id=droidless-15-x86_64 \
    ro.product.brand=droidless \
    ro.product.name=droidless \
    ro.product.device=droidless \
    ro.product.model=droidless \
    ro.product.manufacturer=droidless \
    ro.telephony.default_network=0 \
    telephony.lteOnCdmaDevice=0 \
    ro.carrier=unknown \
    ro.setupwizard.mode=DISABLED \
    ro.com.google.clientidbase= \
    ro.com.google.gmsversion= \
    ro.config.nocheckin=1 \
    ro.atd.telemetry=0 \
    ro.kernel.android.checkjni=0 \
    dalvik.vm.checkjni=false \
    ro.surface_flinger.has_wide_color_display=false \
    ro.surface_flinger.has_HDR_display=false \
    persist.sys.theme=dark \
    pm.dexopt.downgrade_after_inactive_days=1 \
    debug.atrace.tags.enableflags=0 \
    persist.traced.enable=0 \
    ro.statsd.enable=false \
    persist.traced_perf.enable=0 \
    ro.kernel.android.tracing=0 \
    persist.debug.dalvik.vm.jdwp.enabled=0 \
    debug.egl.trace=0 \
    debug.hwui.profile=false \
    debug.hwui.overdraw=false \
    debug.hwui.layout_measure=false \
    debug.layout=false \
    persist.debug.wfd.enable=0 \
    ro.telephony.default_cdma_sub=0 \
    persist.radio.multisim.config=none \
    dalvik.vm.dex2oat-filter=quicken \
    dalvik.vm.image-dex2oat-filter=quicken \
    persist.bluetooth.btsnooplogmode=disabled \
    ro.bluetooth.a2dp_offload.supported=false \
    ro.fastbootd.enable=false

# Minimal system packages only (adbd/init/linker64 come from the base product)
PRODUCT_PACKAGES += \
    sh \
    toolbox \
    toybox \
    ip \
    iptables \
    e2fsck \
    mke2fs

# Overlay for stripping unused system APIs / features
DEVICE_PACKAGE_OVERLAYS += device/droidless/overlay

