#!/usr/bin/env bash
set -euo pipefail
ROOT="${DROIDLESS_ROOT:-/var/lib/vz/droidless}"
CF_HOST="${CF_HOST:-$ROOT/cf-host}"
PRODUCT_OUT="${ANDROID_PRODUCT_OUT:-$ROOT/out/aosp/target/product/vsoc_x86_64}"
# HOME must be the host-package root: launch_cvd/assemble_cvd read $HOME/etc/cvd_config.
export HOME="$CF_HOST"
export PATH="$CF_HOST/bin:$PATH"
export LD_LIBRARY_PATH="$CF_HOST/lib64:$CF_HOST/lib64/cuttlefish/lib64:${LD_LIBRARY_PATH:-}"
export ANDROID_PRODUCT_OUT="$PRODUCT_OUT"
# Cuttlefish's default metadata image is all-zero. Preformat the instance image
# so first-stage ext4 mount can use the superblock on a clean boot.
META_IMG="$CF_HOST/cuttlefish/instances/cvd-1/metadata.img"
mkdir -p "$(dirname "$META_IMG")"
if [[ ! -f "$META_IMG" ]]; then
  truncate -s 64M "$META_IMG"
fi
if ! /usr/sbin/blkid -p -s TYPE -o value "$META_IMG" 2>/dev/null | grep -qx ext4; then
  /usr/sbin/mke2fs -q -t ext4 -F -L metadata "$META_IMG"
fi
exec "$CF_HOST/bin/launch_cvd" \
  -system_image_dir="$PRODUCT_OUT" \
  -bootloader="$PRODUCT_OUT/bootloader" \
  -blank_metadata_image_mb=64 \
  -vm_manager=crosvm \
  -gpu_mode=guest_swiftshader \
  -start_webrtc=true \
  -enable_audio=false \
  -cpus=4 \
  -memory_mb=3072 \
  -console=false \
  -enable_kernel_log=true \
  -daemon=false \
  -report_anonymous_usage_stats=n \
  -data_policy=always_create \
  -blank_data_image_mb=4096 \
  -enable_wifi=false \
  -vhost_net=false \
  -enable_sandbox=false
