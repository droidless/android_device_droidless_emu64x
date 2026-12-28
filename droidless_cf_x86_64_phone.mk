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

PRODUCT_ENFORCE_ARTIFACT_PATH_REQUIREMENTS := relaxed
# vendor/droidless/config/build_helpers.mk installs sensitive_pn.xml into
# system/etc/, which generic_system.mk declares as its own artifact path.
PRODUCT_ARTIFACT_PATH_REQUIREMENT_ALLOWED_LIST += system/etc/sensitive_pn.xml

# Cuttlefish phone vendor sets default_network=9. Keep that value, and expose
# fastbootd rather than inheriting droidless's goldfish-only overrides.
PRODUCT_PROPERTY_OVERRIDES := $(filter-out ro.telephony.default_network=0 ro.fastbootd.enable=false,$(PRODUCT_PROPERTY_OVERRIDES))

PRODUCT_SYSTEM_PROPERTIES += ro.droidless.target=droidless_cf_x86_64_phone
PRODUCT_PRODUCT_PROPERTIES += ro.droidless.sim=real_device
