#!/bin/sh
# Install a prepared host relay for one UTM machine. Run on the host Mac.
set -eu
stage=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
dest="$HOME/Library/Application Support/Claude Schleuse/UTM Network"
plist="$HOME/Library/LaunchAgents/com.vainberg.claude-schleuse.utm-relay.plist"
replace=false
microphone=false
for option in "$@"; do
    case "$option" in
        --replace) replace=true ;;
        --microphone) microphone=true ;;
        *) echo 'Usage: install-host.sh [--replace] [--microphone]' >&2; exit 2 ;;
    esac
done
if test -e "$dest/machine.json" && test "$replace" = false; then
    echo 'A UTM relay is already installed. Stop the old VM, then rerun with --replace.' >&2
    exit 1
fi
test -f "$stage/host.json" && test -f "$stage/machine.json" && test -x "$stage/sing-box"
"$stage/sing-box" check -c "$stage/host.json"
/usr/bin/plutil -lint "$stage/utm-relay.plist" >/dev/null
if test "$microphone" = true; then
    package=$(/usr/bin/plutil -extract package raw -o - "$stage/machine.json")
    "$stage/enable-microphone.sh" "$package"
fi
/bin/mkdir -p "$dest" "$HOME/Library/LaunchAgents"
/bin/chmod 700 "$dest"
if test -e "$plist"; then
    /bin/launchctl bootout "gui/$(/usr/bin/id -u)" "$plist" 2>/dev/null || true
fi
/usr/bin/install -m 0755 "$stage/sing-box" "$stage/relay.py" "$dest/"
/usr/bin/install -m 0644 "$stage/LICENSE" "$dest/LICENSE"
/usr/bin/install -m 0600 "$stage/host.json" "$stage/machine.json" "$dest/"
/usr/bin/install -m 0644 "$stage/utm-relay.plist" "$plist"
/bin/launchctl bootstrap "gui/$(/usr/bin/id -u)" "$plist"
echo 'Host relay installed. Open the prepared UTM machine to activate its Host Only adapter.'
