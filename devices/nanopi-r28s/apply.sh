#!/usr/bin/env bash
# Resolve maintained upstream branches and validate the complete port before writing.
set -euo pipefail
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
project=$(cd "$script_dir/../.." && pwd)
source "$project/scripts/lib/upstream.sh"
root=${OPENWRTROOT:-}
dry_run=0
for arg in "$@"; do
  case "$arg" in
    --openwrt-root=*) root=${arg#*=} ;;
    --dry-run) dry_run=1 ;;
    *) upstream_die "Unknown argument: $arg" ;;
  esac
done
[[ -n "$root" && -d "$root/target/linux/rockchip" ]] || upstream_die 'Specify an OpenWrt Rockchip tree with --openwrt-root=PATH'
root=$(cd "$root" && pwd)
if [[ -f "$root/.rexwrt/r28s/sources.json" ]]; then
  echo 'R28S adaptation already exists; use a fresh checkout to resolve newer sources.'
  exit 0
fi
for command in curl git jq awk; do command -v "$command" >/dev/null || upstream_die "Missing command: $command"; done
image=target/linux/rockchip/image/armv8.mk
boarddir=target/linux/rockchip/armv8/base-files/etc/board.d
for file in "$image" "$boarddir/01_leds" "$boarddir/02_network" package/kernel/mac80211/Makefile; do
  [[ -f "$root/$file" ]] || upstream_die "Missing R28S prerequisite: $file"
done
grep -q '^define Device/' "$root/$image" || upstream_die 'Unrecognized Rockchip image definitions'
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export REXWRT_UPSTREAM_CACHE=${REXWRT_UPSTREAM_CACHE:-$project/work/upstream-cache}
# An explicit source bundle permits offline replay of a previous discovery.
sources=${REXWRT_R28S_SOURCES:-$work/sources}
if [[ -z "${REXWRT_R28S_SOURCES:-}" ]]; then bash "$script_dir/discover.sh" "$sources"; fi
[[ -f "$sources/sources.json" && -s "$sources/sources.tsv" ]] || upstream_die 'Incomplete R28S source bundle'
bash "$script_dir/generate-kernel.sh" "$root" "$sources" "$work/kernel"
before=$work/before
after=$work/after
mkdir -p "$before" "$after"
for file in "$image" "$boarddir/01_leds" "$boarddir/02_network"; do
  mkdir -p "$before/$(dirname "$file")" "$after/$(dirname "$file")"
  cp "$root/$file" "$before/$file"
  cp "$root/$file" "$after/$file"
done

# Keep the R28S management AP available while LuCI adds or reconnects a station.
# Match the upstream statements so source drift stops the build before any edits.
patch_wifi_source() {
  local file=$1 anchor=$2 replacement=$3
  [[ -f "$root/$file" ]] || upstream_die "Missing R28S wireless source: $file"
  mkdir -p "$before/$(dirname "$file")" "$after/$(dirname "$file")"
  cp -p "$root/$file" "$before/$file"
  REXWRT_WIFI_ANCHOR="$anchor" REXWRT_WIFI_REPLACEMENT="$replacement" awk '
    BEGIN { anchor = ENVIRON["REXWRT_WIFI_ANCHOR"]; replacement = ENVIRON["REXWRT_WIFI_REPLACEMENT"] }
    {
      match($0, /^[[:blank:]]*/)
      indent = substr($0, 1, RLENGTH)
      if (substr($0, RLENGTH + 1) == anchor) {
        count++
        n = split(replacement, lines, "\n")
        for (i = 1; i <= n; i++) print indent lines[i]
      } else print
    }
    END { if (count != 1) exit 1 }
  ' "$before/$file" > "$work/wifi-source" || upstream_die "Unrecognized R28S wireless source: $file"
  cp -p "$before/$file" "$after/$file"
  cat "$work/wifi-source" > "$after/$file"
}

wifi_scripts=package/network/config/wifi-scripts
patch_wifi_source "$wifi_scripts/files/usr/share/hostap/common.uc" \
  'let reuse_ifname = find_reusable_wdev(phyidx);' \
  'let reuse_ifname = phy == "phy0" && data.mode == "sta" ? null : find_reusable_wdev(phyidx);'
patch_wifi_source "$wifi_scripts/files-ucode/lib/netifd/wireless/mac80211.sh" \
  'data.ap_start_disabled = true;' 'data.ap_start_disabled = data.phy != "phy0";'
patch_wifi_source package/network/services/hostapd/files/hostapd.uc \
  'if (!req.args.up) {' \
  $'if (!req.args.up) {\n\tif (phy == "phy0" && config.bss[0].ifname == "phy0-ap0")\n\t\treturn 0;'

bash "$script_dir/generate-packages.sh" "$sources" "$after"
kernel=$(cat "$work/kernel/kernel-version")
patch=target/linux/rockchip/patches-$kernel/999-rexwrt-r28s.patch
mkdir -p "$after/$(dirname "$patch")"
cp "$work/kernel/999-rexwrt-r28s.patch" "$after/$patch"

if grep -q '^define Device/friendlyarm_nanopi-r28s$' "$after/$image"; then
  # Preserve an upstream profile and its bootloader; add missing wireless packages.
  rm -rf "$after/package/boot/uboot-nanopi-r28s-fallback"
  awk '
    /^define Device\/friendlyarm_nanopi-r28s$/ {active=1; count++}
    active && /^endef$/ {
      print "  DEVICE_PACKAGES += kmod-aic8800-sdio kmod-r28s-bluetooth bluez-daemon bluez-utils wpad-basic-mbedtls"
      active=0
    }
    {print}
    END {if (count!=1 || active) exit 1}
  ' "$after/$image" > "$work/image.mk" || upstream_die 'Cannot extend upstream R28S profile'
  mv "$work/image.mk" "$after/$image"
else
  grep -q '^define Device/rk3528$' "$after/$image" || upstream_die 'Missing upstream RK3528 image template'
  [[ -f "$sources/openwrt/$image" ]] || upstream_die 'Missing official R28S image profile'
  awk '
    /^define Device\/friendlyarm_nanopi-r28s$/ {active=1; count++}
    active && /UBOOT_DEVICE_NAME/ {print "  UBOOT_DEVICE_NAME := nanopi-r28s-fallback"; next}
    active {print}
    active && /^endef$/ {active=0}
    END {if (count!=1 || active) exit 1}
  ' "$sources/openwrt/$image" >> "$after/$image" || upstream_die 'Cannot import official R28S profile'
  printf '\nTARGET_DEVICES += friendlyarm_nanopi-r28s\n' >> "$after/$image"
  # The target's older U-Boot lacks R28S. Keep the isolated official U-Boot
  # fallback instead of replacing shared bootloader packages for other boards.
  sed '/^define Device\/friendlyarm_nanopi-r28s$/,/^endef$/s/^  DEVICE_PACKAGES :=/  DEVICE_PACKAGES := u-boot-nanopi-r28s-fallback kmod-aic8800-sdio kmod-r28s-bluetooth bluez-daemon bluez-utils wpad-basic-mbedtls/' \
    "$after/$image" > "$work/image.mk"
  mv "$work/image.mk" "$after/$image"
fi

# Import official case bodies only when the target lacks this board. Preserve
# native cases and unrelated boards rather than replacing entire base files.
import_board_case() {
  local file=$1 function=$2 rules=$work/board-case
  [[ -f "$root/$file" ]] || return 0
  mkdir -p "$before/$(dirname "$file")" "$after/$(dirname "$file")"
  [[ -f "$before/$file" ]] || cp "$root/$file" "$before/$file"
  [[ -f "$after/$file" ]] || cp "$root/$file" "$after/$file"
  if awk -v scope="$function" '
    /^[a-z_]+\(\)/ {current=$0; sub(/\(\).*/, "", current)}
    (scope=="" || current==scope) && /friendlyarm,nanopi-r28s/ {found=1}
    END {exit !found}
  ' "$after/$file"; then return 0; fi
  [[ -f "$sources/openwrt/$file" ]] || upstream_die "Missing official board setup: $file"
  awk -v scope="$function" '
    /^[a-z_]+\(\)/ {current=$0; sub(/\(\).*/, "", current)}
    (scope=="" || current==scope) && /friendlyarm,nanopi-r28s/ {active=1; count++}
    active && /;;/ {print; active=0}
    active && !/\|\\[[:space:]]*$/ && !/\)[[:space:]]*$/ {print}
    END {if (count!=1 || active) exit 1}
  ' "$sources/openwrt/$file" > "$rules" || upstream_die "Cannot extract official R28S case: $file:$function"
  awk -v scope="$function" -v rules="$rules" '
    /^[a-z_]+\(\)/ {current=$0; sub(/\(\).*/, "", current)}
    {print}
    (scope=="" || current==scope) && /^[[:space:]]*case .* in$/ {
      print "\tfriendlyarm,nanopi-r28s)"
      while ((getline line < rules)>0) print line
      close(rules); count++
    }
    END {if (count!=1) exit 1}
  ' "$after/$file" > "$work/board-file" || upstream_die "Cannot extend board setup: $file:$function"
  mv "$work/board-file" "$after/$file"
}
import_board_case "$boarddir/02_network" rockchip_setup_interfaces
import_board_case "$boarddir/02_network" rockchip_setup_macs
import_board_case "$boarddir/01_leds" ''
import_board_case target/linux/rockchip/armv8/base-files/etc/hotplug.d/net/40-net-smp-affinity ''
sh -n "$after/$boarddir/01_leds"
sh -n "$after/$boarddir/02_network"
state=$after/.rexwrt/r28s
mkdir -p "$state"
cp "$sources/sources.json" "$sources/sources.tsv" "$work/kernel/kernel-release" "$state/"
# Bundle discovered inputs for replay without resolving moving branches again.
mkdir -p "$state/upstream"
cp -R "$sources/boot" "$state/upstream/"
if [[ -d "$sources/openwrt" ]]; then cp -R "$sources/openwrt" "$state/upstream/"; fi
cp "$sources/sources.json" "$sources/sources.tsv" "$sources/hci_aic.c" "$sources/vendor-board.dts" "$state/upstream/"
cp "$sources/vendor-soc.dtsi" "$state/upstream/"
if command -v sha256sum >/dev/null 2>&1; then digest=(sha256sum); else digest=(shasum -a 256); fi
(cd "$state/upstream" && find . -type f -exec "${digest[@]}" {} + | LC_ALL=C sort) > "$state/inputs.sha256"
status=0
(cd "$work" && git diff --binary --no-index --no-renames --src-prefix= --dst-prefix= before after) > "$work/adaptation.patch" || status=$?
[[ "$status" == 1 ]] || upstream_die 'Cannot generate complete R28S adaptation'
git -C "$root" apply --check "$work/adaptation.patch"
if (( dry_run )); then
  printf 'R28S dynamic adaptation validated for Linux %s (dry run).\n' "$(cat "$state/kernel-release")"
else
  git -C "$root" apply --whitespace=nowarn "$work/adaptation.patch"
  printf 'Applied dynamic R28S adaptation; sources recorded in %s/.rexwrt/r28s/\n' "$root"
fi
