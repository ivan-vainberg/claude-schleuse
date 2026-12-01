#!/bin/sh
# Read-only checks inside the guest. No credentials are printed.
set -eu
stage=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
echo '=== private interface and firewall ==='
/sbin/ifconfig en0 | /usr/bin/head -12
/sbin/pfctl -s info 2>&1 | /usr/bin/grep 'Status:'
/sbin/pfctl -a com.apple/claude_schleuse_guest -s rules 2>&1 | /usr/bin/grep -E '49572|block drop quick on en0'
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
echo '=== IPv6 ==='
if /usr/bin/curl -6 -fsS --max-time 10 https://api64.ipify.org; then
    echo
    echo 'IPv6 is available: verify its country separately.'
else
    echo 'IPv6 has no public route.'
fi
