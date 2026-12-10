#!/bin/bash
# Local development update: stage verified code before one administrator request
# replaces the installed app and its existing service. No settings are deleted.
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]] || exit 1
if /usr/bin/pgrep -f '^/Applications/Claude Schleuse.app/Contents/(MacOS/ClaudeSchleuse|Applications/Claude Schleuse.app/Contents/MacOS/ClaudeSchleuseVM)( |$)' >/dev/null; then
    echo 'Close Claude Schleuse before updating. No guest was stopped.' >&2
    exit 5
fi
SOURCE=${1:?Built application required}
APP='/Applications/Claude Schleuse.app'
SUPPORT='/Library/Application Support/Claude Schleuse'
[[ -d "$APP" && ! -L "$APP" && -d "$SOURCE" && ! -L "$SOURCE" ]] || exit 2
[[ $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$SOURCE/Contents/Info.plist") == com.vainberg.claude-schleuse.app ]] || exit 3
/usr/bin/codesign --verify --deep --strict "$SOURCE"
/bin/mkdir -p "$SUPPORT"
/usr/sbin/chown root:wheel "$SUPPORT"
/bin/chmod 700 "$SUPPORT"
STAGE=$(/usr/bin/mktemp -d "$SUPPORT/update.XXXXXX")
/usr/bin/ditto "$SOURCE" "$STAGE/new.app"
/usr/sbin/chown -R root:wheel "$STAGE"
/bin/chmod -R go-w "$STAGE"
/usr/bin/codesign --verify --deep --strict "$STAGE/new.app"
/bin/mv "$APP" "$STAGE/previous.bundle"
/bin/mv "$STAGE/new.app" "$APP"
if /bin/bash "$APP/Contents/Resources/install-bundled-helper.sh" "$APP"; then
    echo 'Application and existing service updated.'
else
    STATUS=$?
    # Earlier installers cannot retire the new job when restoring an older app.
    LABEL='com.vainberg.claude-schleuse.network-guard'
    if [[ ! -f "$STAGE/previous.bundle/Contents/Resources/$LABEL.plist" && -f "/Library/LaunchDaemons/$LABEL.plist" ]]; then
        if /bin/launchctl print "system/$LABEL" >/dev/null 2>&1; then
            /bin/launchctl kill SIGKILL "system/$LABEL" 2>/dev/null || true
            /bin/launchctl bootout "system/$LABEL"
        fi
        /bin/rm -f "/Library/LaunchDaemons/$LABEL.plist"
    fi
    /bin/mv "$APP" "$STAGE/failed.bundle"
    /bin/mv "$STAGE/previous.bundle" "$APP"
    /bin/bash "$APP/Contents/Resources/install-bundled-helper.sh" "$APP" || true
    echo 'Update failed; restored previous application and attempted service recovery.' >&2
    exit "$STATUS"
fi
