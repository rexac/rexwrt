#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
hook=$root/overlay/etc/hotplug.d/iface/95-ipv6-default
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Simulate iproute2 output and capture attempted route and rule changes.
ip() {
  case "$*" in
    '-6 route show table main default') printf '%s\n' "$routes";;
    '-6 -N rule show') cat "$work/rules";;
    '-6 -N -o route show table all') printf '%s\n' "$policy_routes";;
    '-6 -o addr show dev uplink0 scope global') printf '%s\n' "$addresses";;
    '-6 route show table main default from match '*'/128')
      case "$9" in
        fd00::9/128) printf '%s\n' "$ula_routes";;
        2001:db8::9/128) printf '%s\n' "$gua_routes";;
      esac;;
    '-6 rule add '*|'-6 rule del '*)
      case "$5" in
        4294967294) fixture=$local_rule;;
        5249) fixture=$mark_rule;;
        *) return 1;;
      esac
      if [ "$3" = add ]; then
        [ "$5" != 5249 ] || [ "$fail_mark_add" = 0 ] || return 1
        printf '%s\n' "$fixture" >> "$work/rules"
      else
        awk -v rule="$fixture" '$0!=rule' "$work/rules" > "$work/next"
        mv "$work/next" "$work/rules"
      fi
      printf '%s\n' "$*";;
    '-6 route add '*|'-6 route replace '*|'-6 route del '*) printf '%s\n' "$*";;
    *) return 1;;
  esac
}
sleep() { :; }
logger() { printf '%s\n' "$*"; }
check() {
  printf '%s\n' "$rules" > "$work/rules"
  got=$( . "$hook" )
  if [ "$got" != "$2" ]; then
    printf 'FAIL: %s\nexpected: %s\nactual: %s\n' "$1" "$2" "$got" >&2
    exit 1
  fi
}

ACTION=ifupdate
fail_mark_add=0
ula='2: uplink0 inet6 fd00::9/128 scope global'
gua='2: uplink0 inet6 2001:db8::9/64 scope global'
ula_default='default from fd00::/64 via fe80::5 dev uplink0 proto static metric 640'
gua_default='default from 2001:db8::/64 via fe80::6 dev uplink0 proto static metric 640'
ula_routes="$ula_default"
gua_routes=''
addresses="$(printf '%s\n%s\n' "$gua" "$ula")"
normal='default via fe80::5 dev uplink0 proto static metric 640'
managed='default via fe80::5 dev uplink0 table 4093 proto 242 src fd00::9 metric 4093'
local_rule='4294967294: from all iif lo lookup 4093 proto 242'
mark_rule='5249: from all fwmark 0x80000/0xff0000 iif lo lookup 4093 proto 242'
ts_unreachable='5250: from all fwmark 0x80000/0xff0000 7'
rules="$ts_unreachable"
policy_routes=''
delete_all='-6 rule del pref 4294967294 iif lo lookup 4093 protocol 242
-6 rule del pref 5249 iif lo lookup 4093 protocol 242 fwmark 0x80000/0xff0000
-6 route del default table 4093 proto 242 metric 4093'
add_rules='-6 rule add pref 4294967294 iif lo lookup 4093 protocol 242
-6 rule add pref 5249 iif lo lookup 4093 protocol 242 fwmark 0x80000/0xff0000'

routes="$normal"
check 'ordinary default needs no changes' ''
routes="$ula_default"
check 'fallback uses local-only policy and an eligible source' "$add_rules
-6 route add default table 4093 dev uplink0 src fd00::9 proto 242 metric 4093 via fe80::5"
rules="$(printf '%s\n%s\n%s\n' "$local_rule" "$mark_rule" "$ts_unreachable")"
gua_routes="$gua_default"
routes="$(printf '%s\n%s\n' "$ula_default" "$gua_default")"
check 'global unicast wins when route metrics and preference are equal' \
  '-6 route add default table 4093 dev uplink0 src 2001:db8::9 proto 242 metric 4093 via fe80::6'

addresses="$ula"
ula_routes="$(printf '%s\n%s\n' "$ula_default" 'default from fd00::9 via fe80::6 dev uplink0 proto static metric 800')"
routes="$ula_routes"
check 'most specific source prefix wins even at higher metric' \
  '-6 route add default table 4093 dev uplink0 src fd00::9 proto 242 metric 4093 via fe80::6'
ula_routes="$(printf '%s\n%s\n' "$ula_default" 'unreachable default from fd00::9 dev lo proto static metric 800')"
routes="$ula_routes"
policy_routes="$managed"
check 'a scoped reject is not bypassed' "$delete_all"
ula_routes="$ula_default"
routes="$ula_default"
check 'unchanged fallback is left in place' ''

routes="$normal"
check 'ordinary default removes only owned policy' "$delete_all"
ACTION=ifdown
routes=''
check 'a lost uplink removes only owned policy' "$delete_all"
ACTION=ifupdate
routes="$ula_default"
rules="$ts_unreachable"
policy_routes='fd02::/64 dev uplink0 table 4093 proto 4 metric 1024'
check 'a conflicting table is not modified' \
  '-t ipv6-default reserved IPv6 fallback table or rule priority is in use; leaving existing policy intact'
policy_routes=''
fail_mark_add=1
check 'a failed second rule rolls back the first without adding a default' \
  '-6 rule add pref 4294967294 iif lo lookup 4093 protocol 242
-6 rule del pref 4294967294 iif lo lookup 4093 protocol 242
-t ipv6-default could not install local IPv6 fallback rules'
[ "$(cat "$work/rules")" = "$ts_unreachable" ] || exit 1
printf 'PASS: shared IPv6 uplink fallback respects local, source and ownership constraints\n'
