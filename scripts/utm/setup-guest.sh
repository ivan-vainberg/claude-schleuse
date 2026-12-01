#!/bin/sh
# Run inside the new macOS guest from the temporary read-only UTM share.
set -eu
stage=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
base='/Library/Application Support/Claude Schleuse Network'
label='com.vainberg.schleuse.guest-network'
nic='en0'
service=$(/usr/sbin/networksetup -listnetworkserviceorder | /usr/bin/awk '/^\([0-9]+\) / { svc=substr($0, index($0, ") ")+2) } /Device: en0\)/ { print svc; exit }')
test -n "$service" || { echo 'No Ethernet service for en0'; exit 1; }
test "$(/usr/sbin/networksetup -listallhardwareports | /usr/bin/awk '/Device: en[0-9]+/ { n++ } END { print n+0 }')" -eq 1 || {
    echo 'Expected exactly one Ethernet interface'; exit 1;
}
test -f "$stage/guest.json" && test -x "$stage/sing-box"

# Set the private gateway before starting the TUN. This also survives reboot.
/usr/sbin/networksetup -setmanual "$service" 192.168.160.2 255.255.255.0 192.168.160.1
/usr/sbin/networksetup -setv6off "$service"
/usr/sbin/networksetup -setdnsservers "$service" 1.1.1.1
/usr/bin/install -d -o root -g wheel -m 0755 "$base"
/usr/bin/install -o root -g wheel -m 0755 "$stage/sing-box" "$stage/guest-network.sh" "$base/"
/usr/bin/install -o root -g wheel -m 0644 "$stage/LICENSE" "$stage/guest.pf" "$base/"
/usr/bin/install -o root -g wheel -m 0600 "$stage/guest.json" "$base/guest.json"
/usr/bin/plutil -replace outbounds.0.bind_interface -string "$nic" "$base/guest.json"
/usr/bin/plutil -convert json "$base/guest.json"
/sbin/pfctl -D "guest_if=$nic" -nf "$base/guest.pf"
"$base/sing-box" check -c "$base/guest.json"
/usr/bin/install -o root -g wheel -m 0644 "$stage/guest.plist" "/Library/LaunchDaemons/$label.plist"
if /bin/launchctl print "system/$label" >/dev/null 2>&1; then
    /bin/launchctl kickstart -k "system/$label"
else
    /bin/launchctl bootstrap system "/Library/LaunchDaemons/$label.plist"
fi
echo "Guest network installed on $service ($nic)."
