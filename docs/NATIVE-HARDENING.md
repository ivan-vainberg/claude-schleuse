# Native hardening — development branch

Local development after the rollback checkpoint
`working-1.5-before-native-isolation` (`2d601d0`). These changes have not been
published to GitHub. Build 18 was installed locally; build 19 removes the manual
permission checklist and its launch gate.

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

The UI contains Overview, Protection and Application. Network filtering, optional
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
subject to the live validation matrix. Full native filesystem isolation and the
later optional VM mode are not implemented by these changes.

Build 18 validation: 65 Swift tests and 12 isolated maintenance tests passed.
The two tests solely for the removed manual checklist were removed with that
feature. Existing management authorization and network regression tests remain.
