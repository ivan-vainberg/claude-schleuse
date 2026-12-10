#!/bin/bash
# Remove only this product's jobs/runtime. Settings are preserved by default.
set -euo pipefail
DRY_RUN=0
PURGE_SETTINGS=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --purge-settings) PURGE_SETTINGS=1 ;;
        --help) echo 'Usage: sudo bash uninstall-helper.sh [--dry-run] [--purge-settings]'; exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done
SUPPORT='/Library/Application Support/Claude Schleuse'
HELPER='/Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard'
CLI='/usr/local/bin/claude-schleuse'
LABELS=(com.vainberg.claude-schleuse.network-guard com.vainberg.claude-schleuse.guard com.vainberg.claude-schleuse com.vainberg.claude-schleuse.acceptance)
if [[ "$DRY_RUN" == 1 ]]; then
    echo 'DRY RUN: no commands or files will be changed.'
    echo 'Require the GUI to be quit; disable protection and resume owned frozen processes.'
    printf 'Unload and remove only this product: %s\n' "${LABELS[@]}"
    echo 'Remove the console user login agent, protected guard, CLI and runtime sockets.'
    echo 'Keep the application, logs, user documents and API secrets.'
    if [[ "$PURGE_SETTINGS" == 1 ]]; then echo 'Remove only root config.json and guard.enabled.'; else echo 'Keep settings by default.'; fi
    exit 0
fi
[[ $(/usr/bin/id -u) == 0 ]] || { echo 'Run with administrator privileges.' >&2; exit 1; }
if /bin/ps -axo comm= | /usr/bin/grep -Eq '/Contents/MacOS/ClaudeSchleuse$'; then
    echo 'Quit Claude Schleuse with Cmd+Q before uninstalling. Closing its window is not quitting.' >&2
    exit 2
fi
# Check the file AND all ancestors: neither symlinks nor a writable parent may
# supply code or its expected digest to a root maintenance process.
trusted_path() {
    local item="$1" owner mode
    [[ -e "$item" ]] || return 1
    while [[ "$item" != / ]]; do
        [[ ! -L "$item" ]] || return 1
        owner=$(/usr/bin/stat -f '%u' "$item")
        mode=$(/usr/bin/stat -f '%OLp' "$item")
        [[ "$owner" == 0 ]] && (( (8#$mode & 022) == 0 )) || return 1
        item=$(/usr/bin/dirname "$item")
    done
}
ACTIVE=0
for label in "${LABELS[@]:0:3}"; do
    if /bin/launchctl print "system/$label" >/dev/null 2>&1; then ACTIVE=1; fi
done
if [[ -S /var/run/claude-schleuse.managed.sock || -S /var/run/claude-schleuse.sock ]]; then ACTIVE=1; fi
# Preserve recovery information if a crashed/unloaded helper left state behind.
if [[ -s /var/run/claude-schleuse.frozen || -s /var/run/claude-schleuse.pftoken || -f "$SUPPORT/guard.enabled" ]]; then ACTIVE=1; fi
STAGE=''
cleanup() { if [[ -n "$STAGE" ]]; then /bin/rm -rf "$STAGE"; fi; }
trap cleanup EXIT
if [[ "$ACTIVE" == 1 ]]; then
    if trusted_path "$SUPPORT/control.sha256"; then
        # Copy before verifying: the caller cannot replace the executable between
        # verification and exec, even if /usr/local/bin is group writable.
        STAGE=$(/usr/bin/mktemp -d "$SUPPORT/uninstall.XXXXXX")
        /bin/cp "$CLI" "$STAGE/control"
        /bin/chmod 500 "$STAGE/control"
        read -r EXPECTED < "$SUPPORT/control.sha256"
        ACTUAL=$(/usr/bin/shasum -a 256 "$STAGE/control" | /usr/bin/awk '{print $1}')
        [[ "$EXPECTED" =~ ^[a-f0-9]{64}$ && "$EXPECTED" == "$ACTUAL" ]] || { echo 'Control binary digest mismatch; nothing removed.' >&2; exit 3; }
        TOOL="$STAGE/control"
    elif [[ -x "$CLI" ]] && trusted_path "$CLI"; then TOOL="$CLI"
    else echo 'No trusted control binary. Repair/update the installation, then retry; nothing removed.' >&2; exit 3
    fi
    "$TOOL" disable || { echo 'Firewall teardown failed; keeping recovery files.' >&2; exit 4; }
    "$TOOL" resume || { echo 'Process resume failed; keeping recovery files.' >&2; exit 4; }
fi
for label in "${LABELS[@]}"; do
    if /bin/launchctl print "system/$label" >/dev/null 2>&1; then
        /bin/launchctl disable "system/$label"
        /bin/launchctl bootout "system/$label" || { echo 'Could not unload service; keeping executable files.' >&2; exit 5; }
    fi
    /bin/rm -f "/Library/LaunchDaemons/$label.plist"
done
ACCOUNT=${SUDO_USER:-$(/usr/bin/stat -f '%Su' /dev/console)}
if [[ "$ACCOUNT" != root && "$ACCOUNT" != loginwindow ]]; then
    USER_ID=$(/usr/bin/id -u "$ACCOUNT")
    USER_HOME=$(/usr/bin/dscacheutil -q user -a name "$ACCOUNT" | /usr/bin/awk -F': ' '/^dir:/{print $2;exit}')
    [[ "$USER_HOME" == /* && "$USER_HOME" != / && "$USER_HOME" != /var/root ]] || { echo 'Cannot resolve user home; keeping recovery files.' >&2; exit 6; }
    if /bin/launchctl print "gui/$USER_ID/com.vainberg.claude-schleuse.login" >/dev/null 2>&1; then
        /bin/launchctl bootout "gui/$USER_ID/com.vainberg.claude-schleuse.login" || exit 5
    fi
    APP_BIN='/Applications/Claude Schleuse.app/Contents/MacOS/ClaudeSchleuse'
    if [[ -x "$APP_BIN" ]] && [[ $(/usr/bin/plutil -extract CFBundleVersion raw -o - '/Applications/Claude Schleuse.app/Contents/Info.plist') -ge 45 ]]; then
        /bin/launchctl asuser "$USER_ID" /usr/bin/sudo -H -u "$ACCOUNT" "$APP_BIN" --unregister-login
    fi
    /bin/rm -f "$USER_HOME/Library/LaunchAgents/com.vainberg.claude-schleuse.login.plist"
fi
/bin/rm -f "$HELPER" "$CLI" "$SUPPORT/claude-schleuse-daemon" "$SUPPORT/management-client.json"
/bin/rm -f /var/run/claude-schleuse.managed.sock /var/run/claude-schleuse.managed.pid /var/run/claude-schleuse.sock /var/run/claude-schleuse.pid /var/run/claude-schleuse.frozen /var/run/claude-schleuse.pftoken
if [[ "$PURGE_SETTINGS" == 1 ]]; then /bin/rm -f "$SUPPORT/config.json" "$SUPPORT/guard.enabled" "$SUPPORT/control.sha256"; fi
echo 'Claude Schleuse services removed. Application, logs, user files and API secrets were kept.'
