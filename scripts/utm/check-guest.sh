#!/bin/sh
# Read-only checks inside the guest. No credentials are printed.
set -eu
stage=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
echo '=== private interface and firewall ==='
/sbin/ifconfig en0 | /usr/bin/head -12
/usr/bin/sudo /sbin/pfctl -s info | /usr/bin/grep 'Status: Enabled'
/usr/bin/sudo /sbin/pfctl -a com.apple/claude_schleuse_guest -s rules | /usr/bin/grep -E '49572|block drop quick on en0'
echo '=== public route ==='
/sbin/route -n get 1.1.1.1 | /usr/bin/grep -E 'gateway:|interface:'
echo '=== VPN exit ==='
ipinfo=$(/usr/bin/curl -4 -fsS --max-time 15 https://ipinfo.io/json)
printf '%s\n' "$ipinfo"
country=$(printf '%s' "$ipinfo" | /usr/bin/plutil -extract country raw -o - -)
test "$country" = GB || { echo "FAIL: exit country is $country, expected GB"; exit 1; }
echo
echo '=== DNS ==='
answer=$(/usr/bin/dig +time=3 +tries=1 +short example.com)
test -n "$answer" || { echo 'FAIL: DNS returned no answer'; exit 1; }
printf '%s\n' "$answer"
echo '=== UDP through VPN ==='
/usr/bin/perl "$stage/proof.pl"
echo '=== direct Ethernet must fail ==='
if /usr/bin/curl -4 --interface en0 -fsS --connect-timeout 3 --max-time 4 https://1.1.1.1/ >/dev/null 2>&1; then
    echo 'FAIL: direct Ethernet connected'
    exit 1
fi
echo 'PASS: direct Ethernet blocked'
echo '=== public IPv6 route must be absent ==='
if /sbin/route -n get -inet6 2606:4700:4700::1111; then
    echo 'FAIL: a public IPv6 destination has a route in the IPv4-only guest'
    exit 1
fi
echo 'PASS: no route to the public IPv6 test address'
