#!/bin/sh
# Installed in the UTM guest only. The private Ethernet link carries the authenticated relay.
set -eu
base='/Library/Application Support/Claude Schleuse Network'
anchor=com.apple/claude_schleuse_guest
guest_if=$(/usr/bin/plutil -extract outbounds.0.bind_interface raw "$base/guest.json")
echo "$guest_if" | /usr/bin/grep -Eq '^en[0-9]+$' || exit 1
/sbin/pfctl -D "guest_if=$guest_if" -nf "$base/guest.pf"
/sbin/pfctl -D "guest_if=$guest_if" -a "$anchor" -f "$base/guest.pf"
/sbin/pfctl -s rules | /usr/bin/grep -Fq 'anchor "com.apple/*"' || exit 1
if ! /sbin/pfctl -s info | /usr/bin/grep -q 'Status: Enabled'; then /sbin/pfctl -E; fi
# Wait for the private Ethernet route before the tunnel installs its routes.
while ! /sbin/route -n get 192.168.160.1 2>/dev/null | /usr/bin/awk -v nic="$guest_if" '/interface:/ && $2 == nic { found=1 } END { exit !found }'; do
    /bin/sleep 1
done
# UTM Host Only can give macOS an on-link default route without a gateway.
# sing-box needs a gateway route to select the physical interface for its TUN.
# The PF rule above already blocks every direct destination except the relay.
if ! /usr/sbin/netstat -rn -f inet | /usr/bin/awk '$1 == "default" && $2 == "192.168.160.1" { found=1 } END { exit !found }'; then
    /sbin/route -n add -inet default 192.168.160.1 || /sbin/route -n change -inet default 192.168.160.1
fi
exec "$base/sing-box" run -c "$base/guest.json"
