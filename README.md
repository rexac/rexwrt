# rexwrt

Customized OpenWrt builds for `nanopi-neo2-black`, `nanopi-r28s`, and `x86-64`.
Default LAN IP: `192.168.5.1` on R28S; `10.0.0.1` on other devices.
NEO2 Black board patches are generated from Armbian for the detected kernel and U-Boot versions; its CPU info patch is generated from the matching Linux source.
Go build recipes follow official OpenWrt `packages/master` on both stable and snapshot builds.

## Build

Requires Linux (Ubuntu 22.04/24.04).

```sh
bash ci/setup.sh

# Snapshot
./rexwrt build --device nanopi-r28s --branch main

# Stable release
./rexwrt build --device nanopi-r28s --branch v25.12.6
```

Firmware and SHA-256 checksums are saved to `release/DEVICE/VERSION/`.
Use `--no-prebuilt` to build tools and the toolchain from source.
Run `./rexwrt help` for commands and options, or `./rexwrt check` for offline checks.

## GitHub Actions

Run **Build** with a device name and OpenWrt branch/tag.
Device and release dropdowns are generated from `./rexwrt devices` and the five
latest official stable tags. **Sync build choices** updates them daily, on device
changes, or manually, using the existing `SEC_TOKEN` with contents and workflow
write access. Select `custom` to enter another OpenWrt branch or tag.
Use `mode: preflight` to compile only the kernel and device packages with verbose logs.
Full builds run this check first.
**Repo Dispatcher** triggers both snapshot and the latest stable release for each device;
it requires the `SEC_TOKEN` repository secret with dispatch permission.
**Cleanup workflow runs** uses GitHub's automatic token; no extra secrets are needed.
It runs daily, deleting completed runs older than 7 days
while keeping at least the latest 20 runs per workflow. It also supports manual dry runs.

## IPv6 uplink fallback

All RexWrt images include a hook for uplinks that install only IPv6 default
routes tied to a source prefix. It selects an address covered by a current
uplink route and supplies a fallback in a separate routing table for traffic
originating on the router, including Tailscale probes. Forwarded traffic keeps
its existing policy, and ordinary default routes take precedence. A unique
local address (ULA) can work if the upstream provides internet access for it.
If table 4093 or a required rule priority is already in use, the hook logs the
conflict and leaves the existing policy intact.

## NanoPi R28S

Stable and snapshot detect support from source content, without fixed version rules.
Native OpenWrt device trees, board settings and bootloaders are preserved.
Missing board support is dynamically backported from official OpenWrt `main`
to the selected OpenWrt kernel. Missing bootloader support imports the complete
U-Boot package, patches, `rkbin` and matching build helpers from the same main commit.
Each fresh build follows current OpenWrt, Armbian and Radxa branches.
RexWrt retains the Radxa AIC8800 driver, Armbian SDIO/UART Bluetooth integration
and AP/STA coexistence fixes. Missing vendor low CPU frequencies are added with
conservative voltages; existing frequencies and voltages are retained.
Resolved R28S revisions are saved with the build output.
GitHub Releases uploads only firmware images.
On first boot, `90-r28s-network` applies R28S network, wireless, and firewall
settings while keeping OpenWrt's DHCP and DNS defaults.
The default hostname and Wi-Fi SSID are both `DoorMix`. Connect using the
default Wi-Fi password `rexwrt-r28s` (WPA2-PSK), then open `192.168.5.1`.
Change the default Wi-Fi password after setup.
The board's wired LAN/WAN assignments are retained. Fresh installations do
not create a door intercom bridge or change the global firewall policy. Install
the standalone DoorMix plugin separately if the device is dedicated to intercom
use. On first install on an R28S, DoorMix takes over both Ethernet ports from
wired LAN/WAN.
For a live installation, use management Wi-Fi or another independent path;
any wired management session or uplink through those ports will be lost.
An upgrade that keeps settings keeps an existing intercom bridge and its IP.

This adaptation is experimental; full firmware and hardware validation, including
Wi-Fi, Bluetooth and eMMC boot, must be checked separately. Start with microSD.
