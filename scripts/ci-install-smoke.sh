#!/bin/bash
# Dedicated disposable hosted Mac only. Never run against an existing installation.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${SCHLEUSE_DISPOSABLE_INSTALL_TEST:-}" == yes ]] || { echo 'Refusing: explicit disposable hosted-runner opt-in required.' >&2; exit 2; }
APP='/Applications/Claude Schleuse.app'
SUPPORT='/Library/Application Support/Claude Schleuse'
HELPER='/Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard'
CLI='/usr/local/bin/claude-schleuse'
LABEL=com.vainberg.claude-schleuse.network-guard
PLIST="/Library/LaunchDaemons/$LABEL.plist"
for path in "$PLIST" "$APP" "$SUPPORT" "$HELPER" "$CLI" /Library/LaunchDaemons/com.vainberg.claude-schleuse.guard.plist; do
    [[ ! -e "$path" ]] || { echo 'Refusing: this is not a clean installation target.' >&2; exit 3; }
done
cd "$(dirname "$0")/.."
/usr/bin/codesign --verify --deep --strict 'outputs/Claude Schleuse.app'
sudo -n /usr/bin/ditto 'outputs/Claude Schleuse.app' "$APP"
sudo -n /bin/bash "$APP/Contents/Resources/install-bundled-helper.sh" "$APP"
STATUS_FILE=$(mktemp "$RUNNER_TEMP/schleuse-status.XXXXXX")
trap 'rm -f "$STATUS_FILE"' EXIT
sudo -n "$CLI" status > "$STATUS_FILE"
python3 - "$STATUS_FILE" <<'PY'
import json,sys
s=json.load(open(sys.argv[1]))['state']
assert s['helperVersion']=='1.5'
assert s['managementAuthorizationVersion']==1
assert s['isGuardActive'] is False, 'A fresh helper must not enable filtering without the GUI'
assert s['ipGuard']['settings']['enabled'] is False
assert s['ipGuard']['settings']['allowedIPs']==''
PY
sudo -n test -s "$SUPPORT/control.sha256"
sudo -n test -s "$SUPPORT/management-client.json"
# CLI and direct same-user socket requests must both fail, without changing the
# default OFF state. Only the disposable runner's helper is contacted here.
if "$CLI" configure-claude; then echo 'Unprivileged CLI changed configuration' >&2; exit 5; fi
python3 - <<'PY'
import json,socket
with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as client:
    client.settimeout(5)
    client.connect('/var/run/claude-schleuse.managed.sock')
    client.sendall(b'{"disableGuard":{}}')
    client.shutdown(socket.SHUT_WR)
    data=b''
    while True:
        chunk=client.recv(8192)
        if not chunk:break
        data+=chunk
    assert json.loads(data)['success'] is False, 'Same-user raw IPC must not manage protection'
PY
# Exercise update registration without opening the GUI or changing network routes.
sudo -n /bin/bash "$APP/Contents/Resources/install-bundled-helper.sh" "$APP"
"$CLI" ping >/dev/null
# Reload the persistent system plist as launchd would at boot, then wake the
# idle service as a normal login user. No installer runs between these steps.
test ! -e "$APP/Contents/Library/LaunchDaemons"
test ! -e /Library/LaunchDaemons/com.vainberg.claude-schleuse.guard.plist
"$APP/Contents/MacOS/ClaudeSchleuse" --background-status | grep -qx enabled
sudo -n /bin/launchctl bootout "system/$LABEL"
# bootout can return while launchd is still removing an old job/socket.
# Background Task Management may independently reload the persistent plist.
for attempt in {1..20}; do
    if sudo -n /bin/launchctl bootstrap system "$PLIST" || sudo -n /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
        if "$CLI" ping >/dev/null; then break; fi
    fi
    sleep 0.5
done
"$CLI" ping >/dev/null
sudo -n /bin/launchctl print "system/$LABEL" | awk -v plist="$PLIST" '$1 == "path" && $3 == plist {found=1} END {exit !found}'
sudo -n /bin/bash scripts/uninstall-helper.sh --purge-settings
test ! -e "$HELPER"
test ! -e "$CLI"
test ! -e /Library/LaunchDaemons/com.vainberg.claude-schleuse.guard.plist
test ! -e "$PLIST"
if sudo -n /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then exit 4; fi
# App removal is deliberately separate from service removal.
sudo -n /bin/rm -rf "$APP"
echo 'Clean helper install/update/uninstall passed. GUI authorization, VPN and IPv6 were not tested.'
