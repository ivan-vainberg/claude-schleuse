#!/bin/bash
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]] || exit 1
APP_PATH=${1:?Application path required}
/usr/bin/codesign --verify --deep --strict "$APP_PATH"
CLI="$APP_PATH/Contents/MacOS/claude-schleuse"
SUPPORT='/Library/Application Support/Claude Schleuse'
OLD_PLIST='/Library/LaunchDaemons/com.vainberg.claude-schleuse.plist'
OLD_LABEL='com.vainberg.claude-schleuse'
BACKUP="$SUPPORT/legacy-launchdaemon.disabled.plist"
# Never retire the old job unless the *new socket* proves kernel blocking and VPN/TUN.
[[ -S /var/run/claude-schleuse.managed.sock ]] || exit 2
SCHLEUSE_MANAGED=1 "$CLI" test >/dev/null
/bin/launchctl print system/com.vainberg.claude-schleuse.network-guard >/dev/null
/bin/mkdir -p "$SUPPORT"
RETIRED=0
rollback() {
    if [[ "$RETIRED" == 1 && -f "$BACKUP" ]]; then
        /bin/cp "$BACKUP" "$OLD_PLIST"
        /bin/chmod 644 "$OLD_PLIST"
        /bin/launchctl enable "system/$OLD_LABEL" || true
        /bin/launchctl bootstrap system "$OLD_PLIST" || true
    fi
}
trap rollback ERR
if [[ -f "$OLD_PLIST" ]]; then
    /bin/cp "$OLD_PLIST" "$BACKUP"
    /bin/chmod 600 "$BACKUP"
    # Disable respawning first. SIGKILL preserves the live PF rules; the managed
    # component already owns the new socket and has proved those rules work.
    /bin/launchctl disable "system/$OLD_LABEL"
    RETIRED=1
    if /bin/launchctl print "system/$OLD_LABEL" >/dev/null 2>&1; then
        /bin/launchctl kill SIGKILL "system/$OLD_LABEL" || true
        /bin/launchctl bootout "system/$OLD_LABEL"
    fi
    /bin/rm -f "$OLD_PLIST" /var/run/claude-schleuse.pid
fi
SCHLEUSE_MANAGED=1 "$CLI" test >/dev/null
/usr/bin/install -o root -g wheel -m 755 "$CLI" /usr/local/bin/claude-schleuse.next
/bin/mv -f /usr/local/bin/claude-schleuse.next /usr/local/bin/claude-schleuse
trap - ERR
# No legacy executable or launch registration remains. Settings and credentials stay intact.
/bin/rm -f "$SUPPORT/claude-schleuse-daemon"
echo 'Встроенная защита работает. Старый отдельный компонент удалён.'
