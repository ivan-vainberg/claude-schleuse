#!/bin/sh
# Enable the host input on one stopped Apple-backend macOS VM.
set -eu
package=$(cd -- "${1:?Pass the .utm package path}" && pwd -P)
config="$package/config.plist"
read_key() { /usr/bin/plutil -extract "$1" raw -o - "$config"; }
test "$(read_key Backend)" = Apple && test "$(read_key System.Boot.OperatingSystem)" = macOS || {
    echo 'Select an Apple-backend macOS VM.' >&2; exit 1;
}
# For legacy configurations UTM couples input and output. Require the independent input setting.
input=$(read_key Virtualization.AudioInput) || {
    echo 'Open this VM in UTM, choose Virtualization > Sound and save the microphone setting.' >&2; exit 1;
}
case "$input" in true|false) ;; *) echo 'Invalid AudioInput setting.' >&2; exit 1;; esac
uuid=$(read_key Information.UUID)
/usr/bin/osascript - "$uuid" "$package" <<'APPLESCRIPT'
on run argv
    set vmID to item 1 of argv
    set packagePath to item 2 of argv
    set expectedPackage to (POSIX file packagePath) as alias
    set configPath to quoted form of (packagePath & "/config.plist")
    tell application id "com.utmapp.UTM"
        set vm to virtual machine id vmID
        set actualPackage to (file of vm) as alias
        if actualPackage is not expectedPackage then error "Selected package does not match the registered UTM machine."
        if status of vm is not stopped then error "Shut down the guest fully, then retry microphone setup."
    end tell
    set oldValue to do shell script "/usr/bin/plutil -extract Virtualization.AudioInput raw -o - " & configPath
    if oldValue is "false" then
        do shell script "/usr/bin/plutil -replace Virtualization.AudioInput -bool YES " & configPath
    end if
    try
        tell application id "com.utmapp.UTM" to reload configuration vm
    on error detail
        if oldValue is "false" then do shell script "/usr/bin/plutil -replace Virtualization.AudioInput -bool NO " & configPath
        error detail
    end try
end run
APPLESCRIPT
test "$(read_key Virtualization.AudioInput)" = true
echo 'UTM microphone input enabled. Allow UTM to use the microphone when macOS asks.'
