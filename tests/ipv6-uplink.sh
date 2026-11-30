#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
hook=$root/overlay/etc/hotplug.d/iface/95-ipv6-default

# Use netifd/iproute2-style output. Capture every attempted route change.
ip() {
  case "$*" in
    '-6 route show table main default') printf '%s\n' "$routes";;
    '-6 route show table main default proto 242')
      printf '%s\n' "$routes" | awk '/proto 242/';;
    '-6 -o addr show dev uplink0 scope global') printf '%s\n' "$addresses";;
    '-6 route show table main default from match '*'/128')
      case "$9" in
        fd00::9/128) printf '%s\n' "$scoped";;
        2001:db8::9/128) printf '%s\n' "$global_route";;
      esac;;
    '-6 route add '*|'-6 route del '*) printf '%s\n' "$*";;
    *) return 1;;
  esac
}
sleep() { :; }
check() {
  got=$( . "$hook" )
  if [ "$got" != "$2" ]; then
    printf 'FAIL: %s\nexpected: %s\nactual: %s\n' "$1" "$2" "$got" >&2
    exit 1
  fi
}

ACTION=ifupdate INTERFACE=lan6
ula='2: uplink0 inet6 fd00::9/128 scope global'
gua='2: uplink0 inet6 2001:db8::9/64 scope global'
scoped='default from fd00::/64 via fe80::5 dev uplink0 proto static metric 640'
global_route=''
addresses="$(printf '%s\n%s\n' "$gua" "$ula")"
normal='default via fe80::5 dev uplink0 proto static metric 640'
managed='default via fe80::5 dev uplink0 proto 242 src fd00::9 metric 4093'
remove='-6 route del default table main proto 242 metric 4093'

routes="$normal"
check 'ordinary IPv6 default needs no changes' ''
routes="$(printf '%s\n%s\n' "$normal" "$managed")"
check 'ordinary IPv6 default supersedes the managed fallback' "$remove"
routes="$scoped"
check 'only an address covered by a scoped default is eligible' \
  '-6 route add default table main dev uplink0 src fd00::9 proto 242 metric 4093 via fe80::5'
global_route='default from 2001:db8::/64 via fe80::6 dev uplink0 proto static metric 640'
routes="$(printf '%s\n%s\n' "$scoped" "$global_route")"
check 'equally preferred uplink routes favor global unicast over ULA' \
  '-6 route add default table main dev uplink0 src 2001:db8::9 proto 242 metric 4093 via fe80::6'
addresses="$ula"
broad_scoped="$scoped"
scoped="$(printf '%s\n%s\n' "$broad_scoped" 'default from fd00::9 via fe80::6 dev uplink0 proto static metric 800')"
routes="$scoped"
check 'most specific source prefix wins even with higher metric' \
  '-6 route add default table main dev uplink0 src fd00::9 proto 242 metric 4093 via fe80::6'
scoped="$(printf '%s\n%s\n' "$broad_scoped" 'unreachable default from fd00::9 dev lo proto static metric 800')"
routes="$scoped"
check 'a scoped reject is not bypassed by the broader route' ''
scoped="$broad_scoped"
routes="$(printf '%s\n%s\n' "$scoped" "$managed")"
addresses="$ula"
check 'an unchanged fallback is left in place' ''
ACTION=ifdown
routes="$managed"
check 'a lost uplink removes only the managed route' "$remove"
printf 'PASS: shared IPv6 uplink fallback preserves ordinary routes and selects a covered source\n'
