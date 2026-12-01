# Native hardening — development branch

Local development after the rollback checkpoint
`working-1.5-before-native-isolation` (`2d601d0`). These changes have not been
published to GitHub. Build 19 removed the manual permission checklist and its
launch gate. Build 21 limits optional automatic observations to readable system
records: Full Disk Access, Accessibility and Screen Recording.

## Management boundary

Mutating IPC commands now require root maintenance or the active user's exact,
root-pinned GUI build at its installed application path. The server obtains the
peer audit token from the kernel and checks dynamic code validity, CDHash,
identifier, hardened runtime, and unsafe entitlements. A console UID, application
name, matching bundle identifier, or a copy of the CLI is insufficient.

The installer atomically writes `management-client.json` in the protected support
directory. Invalid or missing pins do not enable a UID fallback. The GUI signature
uses hardened runtime without injection exceptions. Normal CLI requests remain
readable; changing commands require administrator privileges. Other local users'
status replies omit personal network/process configuration. Management sockets
are close-on-exec.

External AppleEvent quit requests leave the helper's protection running; they
cannot use the GUI's automatic exit policy to disable it. Interactive Cmd+Q/menu
actions retain the configured exit behavior. Arbitrary UI automation with broad
Accessibility permissions remains outside this protection.

The pin changes on each build. GUI and helper must be updated together. The
helper advertises management authorization version 1; the new GUI refuses
management and launch through a legacy helper until it is updated.
The installer, updater and rollback path still need disposable-host lifecycle
coverage for this authorization change. This is not a complete agent isolation boundary:
unrestricted Accessibility/Automation, root, an already compromised trusted GUI,
and tools running with unrestricted user permissions remain outside this change.

## Available automatic protections

Network filtering, optional
external IP verification, VPN-loss process suspension, and optional notifications
remain the actual automatic mechanisms. Their existing configuration is retained.
Launch still requires the selected service's network readiness, a successful
firewall probe and, when enabled, external IP verification.

The manual permission checklist was removed: it did not enforce restrictions.
Earlier user-owned `accessReview` preferences are ignored and cannot block launch.
There are no controls claiming to deny location, camera, microphone, screen
recording, local network, or disk access to another app. No TCC database edits,
signature changes to Claude, global privacy changes or VM setup are made. A
Developer ID/Endpoint Security component and the VM mode remain deferred.

## Automatic permission observations

Permissions has a separate opt-in and independent application selection. Every
30 seconds while enabled, the GUI reads only selected app bundle IDs and exact
main executable paths from the system TCC database. Only Full Disk Access,
Accessibility and Screen Recording are queried and displayed. The user database,
its protected container, camera, microphone, location, local network, files/folders,
app management and Apple Events are not queried or offered as checks.

Results stay in memory and are not sent to the daemon or network or persisted in
logs. Only the system SQLite library is linked; no third-party package is used.
This experimental reader observes a private macOS storage format, not a supported
TCC status API. A missing record is shown only after the system database was read
successfully. Inaccessible or unsupported databases show No data. Unknown values
and conflicting records cannot become a denial result.

The GUI may need Full Disk Access, granted by the user in macOS. The root service
is not used to bypass these checks. No database copies, TCC writes, permission
resets, automatic grants or edits to other applications occur. Stored decisions
can be stale, refer to an earlier code identity, or be overridden by device policy.
They do not attest effective access or enforce restrictions. See Apple's
explanation: https://developer.apple.com/forums/thread/835851.

## Validation before installation

- Core regression and negative IPC authorization tests.
- A real hardened signed fixture over a private Unix socket: inspect its audit
  token; compare exact signing identity; reject copies as installed GUI clients.
- Isolated maintenance tests, signing and package checks.
- Disposable-host install/update/rollback/removal, including direct raw IPC from
  an untrusted same-user process. The lifecycle script remains explicitly opt-in.
- Visual check that the manual Access section is absent and network settings remain.
- Build 18 installed with one administrator request, preserved configuration,
  rejected untrusted raw IPC, and accepted a GUI external IP check. Disposable-host
  rollback/removal and disruptive network checks were not performed by that update.

Network disconnect, IPv6, sleep, reboot and fast-user-switching scenarios remain
subject to the live validation matrix. Native filesystem enforcement for unrelated host applications is not implemented. The optional VM
mode now has its own development notes in `VIRTUAL-WORKSPACE.md`.

Build 18 validation: 65 Swift tests and 12 isolated maintenance tests passed.
The two tests solely for the removed manual checklist were removed with that
feature. Existing management authorization and network regression tests remain.

Build 20: 69 Swift tests passed, including exact-client/service filtering, SQL
parameter binding, partial sources, unsupported schemas, conflicting decisions,
future values, live WAL observation and result bounds. The preview correctly
showed No data when macOS denied database access, rather than a false denial.

Live build 20 follow-up: the user granted Full Disk Access. The installed GUI
then read the system database and displayed Claude's stored Accessibility grant.
The legacy per-user database path does not exist on the development Mac. The
user tccd has its database open below a ProtectedSystem container; a read-only
SQLite open of that discovered path returned authorization denied from the
FDA-enabled diagnostic environment. Merely discovering the new path is therefore
not a demonstrated solution. Camera, microphone, files and automation coverage
from this protected user store remains unavailable; do not promise that granting
FDA makes the whole permission list readable on this macOS version.
