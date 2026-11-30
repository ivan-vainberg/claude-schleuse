# Native hardening — development branch

This is work in progress after the local rollback checkpoint
`working-1.5-before-native-isolation` (`2d601d0`). It is not the published preview
and has not replaced the installed application.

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
The installer, updater and rollback path must be exercised on a disposable Mac before
updating a working installation. This is not a complete agent isolation boundary:
unrestricted Accessibility/Automation, root, an already compromised trusted GUI,
and tools running with unrestricted user permissions remain outside this change.

## Optional access review

Access is a separate section, disabled by default, with an independent application
selection and an explicit action to copy network selections. Changing it never
changes PF profiles. macOS permission reviews are marked as **user reviewed**;
Schleuse does not claim to inspect or revoke other apps' TCC permissions.

When enabled for an app, opening through Schleuse requires a completed checklist.
App metadata changes invalidate that review. This is a reminder and launch gate,
not a security credential, automatic permission attestation, or a filesystem
sandbox. Finder, other launchers and already running apps are unaffected. Review
preferences are user-owned and must not be treated as tamper-resistant.

Full access limited to one folder is explicitly shown as unavailable. A Developer
ID/Endpoint Security component is deferred by the user's choice. No TCC database
edits, signature changes to Claude, global privacy changes or VM setup are made.

## Validation before installation

- Core regression and negative IPC authorization tests.
- A real hardened signed fixture over a private Unix socket: inspect its audit
  token; compare exact signing identity; reject copies as installed GUI clients.
- Isolated maintenance tests, signing and package checks.
- Disposable-host install/update/rollback/removal, including direct raw IPC from
  an untrusted same-user process. The lifecycle script remains explicitly opt-in.
- Visual check of the Access section in RU and EN using a separate preview bundle.
- Live GUI/helper pairing and permission prompts still require a safe installation
  test; passing isolated tests does not claim these have occurred.

Network disconnect, IPv6, sleep, reboot and fast-user-switching scenarios remain
subject to the live validation matrix. Full native filesystem isolation and the
later optional VM mode are not implemented by these changes.

Local candidate validation: 65 Swift tests and 12 isolated maintenance tests
passed. Build 18 passed deep/strict signature verification, management identity
inspection and a non-root CLI refusal check. The Access section was inspected in
Russian and English in a separate preview bundle with no service mutations. The
installed app and root service were not replaced; the disposable-host lifecycle
and installed GUI/helper pairing checks above remain pending for this candidate.
