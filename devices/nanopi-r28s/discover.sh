#!/usr/bin/env bash
# Resolve official moving branches once without executing downloaded scripts.
set -euo pipefail
work=${1:?Output directory required}
project=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
source "$project/scripts/lib/upstream.sh"
mkdir -p "$work"
export UPSTREAM_MANIFEST=$work/sources.tsv
: > "$UPSTREAM_MANIFEST"
armbian=$(upstream_head armbian/build main "$work/armbian-head.json")
aic=$(upstream_head radxa-pkg/aic8800 main "$work/aic-head.json")
get_armbian() { upstream_required_file armbian/build "$armbian" "$1" "$work/armbian/$1"; }
board=config/boards/nanopi-r28s.csc
vendor=config/sources/families/include/rockchip_vendor_common.inc
for path in "$board" "$vendor" extensions/radxa-aic8800.sh; do get_armbian "$path"; done
[[ $(upstream_setting "$work/armbian/$board" AIC8800_TYPE) == sdio ]] || upstream_die 'R28S wireless bus changed upstream'
grep -q 'enable_extension "radxa-aic8800"' "$work/armbian/$board" || upstream_die 'Armbian wireless provider changed'
[[ $(upstream_setting "$work/armbian/$board" KERNEL_TARGET) == vendor ]] || upstream_die 'Armbian kernel family changed; review discovery rules'
vendorbranch=$(awk '/^[[:space:]]*vendor\)/ {active=1; next} active && /KERNELBRANCH=/ {sub(/^.*branch:/, ""); sub(/["\047].*$/, ""); print; exit}' "$work/armbian/$vendor")
[[ "$vendorbranch" =~ ^[a-zA-Z0-9._/-]+$ ]] || upstream_die 'Cannot discover Armbian vendor kernel branch'
vendorsha=$(upstream_head armbian/linux-rockchip "$vendorbranch" "$work/vendor-head.json")
upstream_required_file armbian/linux-rockchip "$vendorsha" drivers/bluetooth/hci_aic.c "$work/hci_aic.c"
upstream_required_file armbian/linux-rockchip "$vendorsha" arch/arm64/boot/dts/rockchip/rk3528.dtsi "$work/vendor-soc.dtsi"
fdt=$(upstream_setting "$work/armbian/$board" BOOT_FDT_FILE)
upstream_required_file armbian/linux-rockchip "$vendorsha" "arch/arm64/boot/dts/${fdt%.dtb}.dts" "$work/vendor-board.dts"
# Follow the complete bootloader recipe and patches selected by OpenWrt main.
openwrt=$(upstream_head openwrt/openwrt main "$work/openwrt-head.json")
# Keep an immutable official source bundle for stable backports and offline replay.
curl -fLSs --retry 3 --connect-timeout 20 --max-time 180 \
  "https://codeload.github.com/openwrt/openwrt/tar.gz/$openwrt" -o "$work/openwrt.tar.gz"
mkdir -p "$work/openwrt"
tar -xzf "$work/openwrt.tar.gz" -C "$work/openwrt" --strip-components=1 \
  "openwrt-$openwrt/target/linux/rockchip" "openwrt-$openwrt/target/linux/generic" \
  "openwrt-$openwrt/include" "openwrt-$openwrt/package/boot/uboot-rockchip" \
  "openwrt-$openwrt/package/boot/rkbin"
rm "$work/openwrt.tar.gz"
jq -n --arg armbian "$armbian" --arg aic "$aic" \
  --arg vendor "$vendorsha" --arg vendorbranch "$vendorbranch" --arg openwrt "$openwrt" \
  '{armbian:$armbian,aic:$aic,aic_repo:"radxa-pkg/aic8800",aic_branch:"main",vendor:$vendor,vendor_repo:"armbian/linux-rockchip",vendor_branch:$vendorbranch,openwrt:$openwrt}' > "$work/sources.json"
printf 'Discovered R28S sources; official OpenWrt main: %s\n' "$openwrt"
