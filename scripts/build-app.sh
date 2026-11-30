#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/work/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/work/module-cache"
swift build -c release -Xswiftc -file-prefix-map -Xswiftc "$PWD=/src/claude-schleuse" -Xswiftc -debug-prefix-map -Xswiftc "$PWD=/src/claude-schleuse" --disable-sandbox --cache-path work/swift-cache --config-path work/swift-config --security-path work/swift-security
BIN=$(swift build -c release --show-bin-path --cache-path work/swift-cache --config-path work/swift-config --security-path work/swift-security)
FINAL_APP="$PWD/outputs/Claude Schleuse.app"
[[ ! -L "$FINAL_APP" ]] || exit 1
mkdir -p "$PWD/work" "$PWD/outputs"
STAGE=$(/usr/bin/mktemp -d "$PWD/work/app-stage.XXXXXX")
APP="$STAGE/Claude Schleuse.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
for exe in ClaudeSchleuse claude-schleuse claude-schleuse-daemon claude-schleuse-login; do
    /usr/bin/ditto "$BIN/$exe" "$APP/Contents/MacOS/$exe"
done
/usr/bin/ditto scripts/install-bundled-helper.sh "$APP/Contents/Resources/install-bundled-helper.sh"
/usr/bin/ditto scripts/retire-legacy-helper.sh "$APP/Contents/Resources/retire-legacy-helper.sh"
mkdir -p "$APP/Contents/Library/LaunchDaemons"
/usr/bin/ditto assets/com.vainberg.claude-schleuse.guard.plist "$APP/Contents/Library/LaunchDaemons/com.vainberg.claude-schleuse.guard.plist"
mkdir -p "$APP/Contents/Library/LaunchAgents"
/usr/bin/ditto assets/com.vainberg.claude-schleuse.login.plist "$APP/Contents/Library/LaunchAgents/com.vainberg.claude-schleuse.login.plist"
/usr/bin/ditto scripts/uninstall-helper.sh "$APP/Contents/Resources/uninstall-helper.sh"
/usr/bin/ditto assets/Icons "$APP/Contents/Resources/Icons"
/usr/bin/ditto assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
/usr/bin/ditto LICENSE "$APP/Contents/Resources/LICENSE"
/usr/bin/ditto THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
# Virtualization runs in a separate, unprivileged nested app. The firewall GUI
# and root service do not acquire the virtualization entitlement.
VM_APP="$APP/Contents/Applications/Claude Schleuse.app"
mkdir -p "$VM_APP/Contents/MacOS" "$VM_APP/Contents/Resources"
/usr/bin/ditto "$BIN/ClaudeSchleuseVM" "$VM_APP/Contents/MacOS/ClaudeSchleuseVM"
/usr/bin/ditto assets/AppIcon.icns "$VM_APP/Contents/Resources/AppIcon.icns"
python3 - "$VM_APP" <<'PY'
from pathlib import Path
import plistlib,sys
p=Path(sys.argv[1])/'Contents/Info.plist'
p.write_bytes(plistlib.dumps({
 'CFBundleIdentifier':'com.vainberg.claude-schleuse.vm',
 'CFBundleName':'Claude Schleuse','CFBundleDisplayName':'Claude Schleuse',
 'CFBundleExecutable':'ClaudeSchleuseVM','CFBundlePackageType':'APPL',
 'CFBundleIconFile':'AppIcon.icns','CFBundleShortVersionString':'1.5','CFBundleVersion':'22',
 'LSMinimumSystemVersion':'13.0','NSHighResolutionCapable':True,
 'CFBundleDocumentTypes':[{'CFBundleTypeName':'Claude Schleuse Workspace','CFBundleTypeRole':'Editor','LSItemContentTypes':['com.vainberg.claude-schleuse.workspace']}],
 'UTExportedTypeDeclarations':[{'UTTypeIdentifier':'com.vainberg.claude-schleuse.workspace','UTTypeConformsTo':['com.apple.package'],'UTTypeTagSpecification':{'public.filename-extension':['schleusevm']}}]
}))
PY
/usr/bin/strip -S "$VM_APP/Contents/MacOS/ClaudeSchleuseVM"
/usr/bin/codesign --force --sign - --options runtime --entitlements assets/vm.entitlements.plist "$VM_APP"
python3 - "$APP" <<'PY'
from pathlib import Path
import plistlib,sys
p=Path(sys.argv[1])/'Contents/Info.plist'
p.write_bytes(plistlib.dumps({
 'CFBundleIdentifier':'com.vainberg.claude-schleuse.app',
 'CFBundleName':'Claude Schleuse','CFBundleDisplayName':'Claude Schleuse',
 'CFBundleIconFile':'AppIcon.icns','CFBundleExecutable':'ClaudeSchleuse','CFBundlePackageType':'APPL',
 'CFBundleShortVersionString':'1.5','CFBundleVersion':'22',
 'LSMinimumSystemVersion':'13.0','NSHighResolutionCapable':True,
 'NSHumanReadableCopyright':''
}))
PY
for exe in ClaudeSchleuse claude-schleuse claude-schleuse-daemon claude-schleuse-login; do
    /usr/bin/strip -S "$APP/Contents/MacOS/$exe"
done
for exe in claude-schleuse claude-schleuse-daemon claude-schleuse-login; do
    /usr/bin/codesign --force --sign - "$APP/Contents/MacOS/$exe"
done
/usr/bin/codesign --force --sign - --options runtime "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
# Refuse a package whose GUI cannot be pinned by the privileged installer.
"$APP/Contents/MacOS/claude-schleuse" management-identity "$APP" >/dev/null
if [[ -d "$FINAL_APP" ]]; then /bin/mv "$FINAL_APP" "$STAGE/previous.bundle"; fi
/bin/mv "$APP" "$FINAL_APP"
echo "Built: $FINAL_APP"
