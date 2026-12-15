#!/usr/bin/env bash
# Generate isolated OpenWrt packages from this build's discovered revisions.
set -euo pipefail
sources=${1:?Discovered sources required}
output=${2:?Output directory required}
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$script_dir/../../scripts/lib/upstream.sh"
root=${3:?OpenWrt target tree required}
aic=$(jq -er .aic "$sources/sources.json")
[[ "$aic" =~ ^[0-9a-f]{40}$ ]] || upstream_die 'Invalid wireless source revision'
[[ $(jq -r '.aic_repo // "radxa-pkg/aic8800"' "$sources/sources.json") == radxa-pkg/aic8800 ]] || upstream_die 'Wireless source must be Radxa; rediscover incompatible source bundles'
# Native profiles retain their bootloader. Missing support uses the complete
# official recipe, patch series, rkbin package and matching build helpers.
profile=$root/target/linux/rockchip/image/armv8.mk
if ! grep -q '^define Device/friendlyarm_nanopi-r28s$' "$profile"; then
  profile=$sources/openwrt/target/linux/rockchip/image/armv8.mk
fi
boot_target=$(awk '
  /^define Device\/friendlyarm_nanopi-r28s$/ {active=1}
  active && /^endef$/ {active=0}
  active && /^[[:space:]]*UBOOT_DEVICE_NAME[[:space:]]*:=/ {print $3}
' "$profile")
[[ "$boot_target" =~ ^[a-zA-Z0-9_-]+$ ]] || upstream_die 'Cannot resolve the official R28S boot target'
supports_r28s() {
  [[ -f "$1" ]] || return 1
  awk -v target="$boot_target" '
    $0=="define U-Boot/" target {active=1}
    active && /^endef$/ {active=0}
    active && /friendlyarm_nanopi-r28s/ {found=1}
    END {exit !found}
  ' "$1"
}
if ! supports_r28s "$root/package/boot/uboot-rockchip/Makefile"; then
  for path in package/boot/uboot-rockchip package/boot/rkbin include/u-boot.mk include/trusted-firmware-a.mk; do
    [[ -e "$sources/openwrt/$path" ]] || upstream_die "Missing official boot source: $path"
    mkdir -p "$output/$(dirname "$path")"
    cp -Rp "$sources/openwrt/$path" "$output/$path"
  done
  supports_r28s "$output/package/boot/uboot-rockchip/Makefile" || upstream_die 'Official OpenWrt boot package does not match the selected R28S profile'
fi
wifidir=$output/package/kernel/aic8800-sdio
mkdir -p "$wifidir"
sed "s/@AIC@/$aic/g" "$script_dir/templates/wireless.mk" > "$wifidir/Makefile"
cp "$script_dir/prepare-wireless.sh" "$wifidir/prepare.sh"
cp "$script_dir/wireless-guards.awk" "$wifidir/"
