#!/usr/bin/env bash
set -euo pipefail
ROOT="${DROIDLESS_ROOT:-/var/lib/vz/droidless}"
CF_HOST="${CF_HOST:-$ROOT/cf-host}"
PRODUCT_OUT="${ANDROID_PRODUCT_OUT:-$ROOT/out/aosp/target/product/vsoc_x86_64}"
exec "$CF_HOST/bin/launch_cvd" \
  -system_image_dir="$PRODUCT_OUT" \
  -bootloader="$PRODUCT_OUT/bootloader" \
  -vm_manager=crosvm \
  -gpu_mode=guest_swiftshader \
  -start_webrtc=true \
  -enable_audio=false \
  -cpus=4 \
  -memory_mb=3072 \
  -console=false \
  -enable_kernel_log=true \
  -daemon=true \
  -report_anonymous_usage_stats=n \
  -resume=false \
  -enable_wifi=false \
  -vhost_net=false \
  -enable_sandbox=false
