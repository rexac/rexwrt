#!/bin/sh
# Requires Linux, iproute2, CAP_NET_ADMIN and an IPv6-enabled kernel.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")"/.. && pwd)
if [ "${1:-}" != --isolated ]; then
  ns=ipv6-uplink-test-$$
  ip netns add "$ns"
  trap 'ip netns del "$ns"' EXIT
  ip netns exec "$ns" sh "$0" --isolated
  exit 0
fi

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }
reconcile() (
  ACTION="${1:-ifupdate}"
  sleep() { :; }
  logger() { :; }
  . "$root/overlay/etc/hotplug.d/iface/95-ipv6-default"
)
fallback_routes() { ip -6 -o route show table all | grep -E ' table 4093( |$)' || :; }
owned_rules() { ip -6 -N rule show | grep -E ' lookup 4093 proto 242$' || :; }
assert_clean() {
  [ -z "$(fallback_routes)" ] || fail 'fallback table still has a route'
  [ -z "$(owned_rules)" ] || fail 'fallback rules remain'
}
assert_route() {
  pattern=$1; shift
  ip -6 route get "$destination" "$@" | grep -Eq "$pattern" || fail "route lookup ($*): $pattern"
}
ts_rules() {
  operation=$1 base=$2
  ip -6 rule "$operation" pref "$((base+10))" fwmark 0x80000/0xff0000 lookup main
  ip -6 rule "$operation" pref "$((base+30))" fwmark 0x80000/0xff0000 lookup default
  ip -6 rule "$operation" pref "$((base+50))" fwmark 0x80000/0xff0000 unreachable
  ip -6 rule "$operation" pref "$((base+70))" lookup 52
}
scoped() {
  ip -6 route "$1" default from "$2" via "$3" dev "$4" metric "$5"
}

destination=2001:db8:ffff::1
ip link set lo up
for dev in lan0 uplink0 uplink1; do
  ip link add "$dev" type dummy
  ip link set "$dev" up
done
sysctl -qw net.ipv6.conf.all.forwarding=1
ip -6 addr add fdff::1/64 dev lan0 nodad
ip -6 addr add fd00::9/64 dev uplink0 nodad
ip -6 addr add fd01::9/64 dev uplink1 nodad
scoped add fd00::/64 fe80::5 uplink0 100
scoped add fd00::9/128 fe80::6 uplink0 150
scoped add fd01::/64 fe80::7 uplink1 300

reconcile
assert_route 'via fe80::6 dev uplink0 table 4093 .*src fd00::9'
# Start Tailscale's rules after the interface event.
ts_rules add 5200
assert_route 'via fe80::6 dev uplink0 table 4093' mark 0x80000
assert_route 'via fe80::6 dev uplink0' mark 0x80000 connected
for mark_value in 0 0x80000; do
  if ip -6 route get "$destination" from fdff::2 iif lan0 mark "$mark_value" >/dev/null 2>&1; then
    fail "forwarded traffic used the fallback (mark $mark_value)"
  fi
done
ip -6 route add fd7a:115c:a1e0::/48 dev uplink1 table 52
ip -6 route get fd7a:115c:a1e0::42 | grep -q 'table 52' || fail 'Tailscale destination lost its VPN route'
ip -6 route del fd7a:115c:a1e0::/48 dev uplink1 table 52
before="$(owned_rules; fallback_routes)"
reconcile
[ "$before" = "$(owned_rules; fallback_routes)" ] || fail 'repeated hotplug changed policy'
pass 'local and marked traffic work, forwarding is excluded, and VPN routes win'

ts_rules del 5200
ts_rules add 1300
reconcile
owned_rules | grep -q '^1349:' || fail 'mwan3 priority was not selected'
if owned_rules | grep -q '^5249:'; then fail 'old Tailscale priority was left installed'; fi
assert_route 'via fe80::6 dev uplink0 table 4093' mark 0x80000
scoped del fd00::9/128 fe80::6 uplink0 150
scoped del fd00::/64 fe80::5 uplink0 100
reconcile ifdown
assert_route 'via fe80::7 dev uplink1 table 4093 .*src fd01::9' mark 0x80000
pass 'mwan3 priority and dual-uplink failover'

ip -6 route add default via fe80::8 dev uplink1 metric 65535
assert_route 'via fe80::8 dev uplink1' mark 0x80000
reconcile
assert_clean
assert_route 'via fe80::8 dev uplink1'
ip -6 route del default via fe80::8 dev uplink1 metric 65535
ip -6 route add unreachable default from fd01::9/128 metric 400
reconcile
assert_clean
ip -6 route del unreachable default from fd01::9/128 metric 400
pass 'ordinary defaults are preferred and a scoped reject is not bypassed'

ip -6 rule add pref 1349 from fdff::/64 lookup 5252
reconcile
assert_clean
ip -6 -N rule show | grep -q '1349:.*lookup 5252' || fail 'foreign rule was removed'
ip -6 rule del pref 1349 from fdff::/64 lookup 5252
ip -6 rule add pref 1350 from fdff::/64 unreachable
reconcile
assert_clean
ip -6 rule del pref 1350 from fdff::/64 unreachable
ip -6 rule add pref 20000 from fdff::/64 lookup 4093
reconcile
assert_clean
ip -6 rule del pref 20000 from fdff::/64 lookup 4093
ip -6 route add fd02::/64 dev uplink1 table 4093
foreign="$(fallback_routes)"
reconcile
[ "$foreign" = "$(fallback_routes)" ] && [ -z "$(owned_rules)" ] || fail 'foreign table was modified'
ip -6 route del fd02::/64 dev uplink1 table 4093
reconcile
assert_route 'via fe80::7 dev uplink1 table 4093'
# An administrator can add a duplicate-shaped rule after us. Cleanup must
# still distinguish ownership by protocol and leave their rule in place.
ip -6 rule add pref 1349 iif lo fwmark 0x80000/0xff0000 lookup 4093 protocol 243
reconcile
assert_clean
ip -6 -N rule show | grep -q '^1349:.*lookup 4093 proto 243' || fail 'foreign protocol rule was removed'
ip -6 rule del pref 1349 iif lo fwmark 0x80000/0xff0000 lookup 4093 protocol 243
reconcile
assert_route 'via fe80::7 dev uplink1 table 4093'
scoped del fd01::/64 fe80::7 uplink1 300
reconcile ifdown
assert_clean
pass 'foreign priorities, rules and routes are preserved; last uplink loss cleans up'
