#!/bin/bash
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]] || exit 1
APP_PATH=${1:?Application path required}
[[ "$APP_PATH" == '/Applications/Claude Schleuse.app' && ! -L "$APP_PATH" ]] || exit 2
/usr/bin/codesign --verify --deep --strict "$APP_PATH"
LABEL='com.vainberg.claude-schleuse.network-guard'
OLD_LABEL='com.vainberg.claude-schleuse.guard'
PLIST="/Library/LaunchDaemons/$LABEL.plist"
SOURCE="$APP_PATH/Contents/Resources/$LABEL.plist"
[[ -f "$SOURCE" && -x "$APP_PATH/Contents/MacOS/claude-schleuse-daemon" ]] || exit 3
# Keep the installed app read-only for ordinary users. The root executable is
# installed below into a protected system directory, outside the writable Applications parent.
/usr/sbin/chown -R root:wheel "$APP_PATH"
/bin/chmod -RN "$APP_PATH"
/bin/chmod -R go-w "$APP_PATH"
/usr/bin/codesign --verify --deep --strict "$APP_PATH"
/bin/mkdir -p '/Library/Application Support/Claude Schleuse'
/usr/sbin/chown root:wheel '/Library/Application Support/Claude Schleuse'
/bin/chmod -N '/Library/Application Support/Claude Schleuse'
/bin/chmod 700 '/Library/Application Support/Claude Schleuse'
# Derive the management pin from the verified, hardened app before stopping the
# existing service. A missing/invalid pin fails closed, never falls back to UID.
MANAGEMENT_POLICY=$(/usr/bin/mktemp '/Library/Application Support/Claude Schleuse/management.XXXXXX')
trap '/bin/rm -f "$MANAGEMENT_POLICY"' EXIT
"$APP_PATH/Contents/MacOS/claude-schleuse" management-identity "$APP_PATH" > "$MANAGEMENT_POLICY"
/bin/chmod 600 "$MANAGEMENT_POLICY"
/bin/mv -f "$MANAGEMENT_POLICY" '/Library/Application Support/Claude Schleuse/management-client.json'
# One root-owned copy of the bundled component; no additional launchd job.
if [[ ! -d /Library/PrivilegedHelperTools ]]; then
    /usr/bin/install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
fi
/bin/mkdir -p /usr/local/bin
/usr/bin/install -o root -g wheel -m 755 "$APP_PATH/Contents/MacOS/claude-schleuse-daemon" /Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard.next
/bin/mv -f /Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard.next /Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard
/usr/bin/install -o root -g wheel -m 755 "$APP_PATH/Contents/MacOS/claude-schleuse" /usr/local/bin/claude-schleuse.next
/bin/mv -f /usr/local/bin/claude-schleuse.next /usr/local/bin/claude-schleuse
# Root-owned digest permits safe maintenance even when /usr/local/bin is writable.
/usr/bin/shasum -a 256 "$APP_PATH/Contents/MacOS/claude-schleuse" | /usr/bin/awk '{print $1}' > '/Library/Application Support/Claude Schleuse/control.sha256'
/bin/chmod 600 '/Library/Application Support/Claude Schleuse/control.sha256'
# Install the system plist before stopping the old service. Background Items
# must see the new registration under its own label, including after reboot.
OLD_PLIST="/Library/LaunchDaemons/$OLD_LABEL.plist"
/usr/bin/install -o root -g wheel -m 644 "$SOURCE" "$PLIST"
# The normal update never changes a user's Background Items approval.
# Both labels use the same socket. Keep the old plist until the new job loads.
for job in "$OLD_LABEL" "$LABEL"; do
    if /bin/launchctl print "system/$job" >/dev/null 2>&1; then
        /bin/launchctl kill SIGKILL "system/$job" 2>/dev/null || true
        /bin/launchctl bootout "system/$job"
    fi
done
if [[ $("$APP_PATH/Contents/MacOS/ClaudeSchleuse" --background-status) == requires-approval ]]; then
    # macOS starts it when the user grants permission in Background Items.
    if [[ -f "$OLD_PLIST" ]]; then
        /bin/launchctl disable "system/$OLD_LABEL"
        /bin/rm -f "$OLD_PLIST"
    fi
    echo 'Служба установлена. Разрешите фоновый запуск в настройках macOS.'
    exit 0
fi
/bin/launchctl enable "system/$LABEL"
# Wait for the previous bootout to finish. macOS can also load the new
# registration itself between the two launchctl calls.
for attempt in {1..20}; do
    if /bin/launchctl bootstrap system "$PLIST" 2>/dev/null || /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then break; fi
    /bin/sleep 0.5
done
if ! /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
    if [[ -f "$OLD_PLIST" ]]; then
        /bin/rm -f "$PLIST"
        /bin/launchctl bootstrap system "$OLD_PLIST" || true
    fi
    echo 'Не удалось загрузить системную службу Claude Schleuse.' >&2
    exit 3
fi
if [[ -f "$OLD_PLIST" ]]; then
    /bin/launchctl disable "system/$OLD_LABEL"
    /bin/rm -f "$OLD_PLIST"
fi
for attempt in {1..30}; do
    if SCHLEUSE_MANAGED=1 "$APP_PATH/Contents/MacOS/claude-schleuse" ping >/dev/null 2>&1; then
        echo 'Встроенная служба установлена.'
        exit 0
    fi
    /bin/sleep 0.5
done
echo 'SCHLEUSE_WAITING_FOR_SERVICE' >&2
exit 4
