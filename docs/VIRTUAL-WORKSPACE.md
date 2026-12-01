> Historical record of the retired built-in virtual machine through build 33. From build 34 onward, the app uses UTM. Networking observations below concern the retired implementation; use [the UTM installation guide](UTM-NEW-INSTALL.md) for the current workflow.

# Virtual workspace — local preview

> **Live acceptance interrupted (2026-12-01).** The host froze during the
> workspace/VPN-loss testing session and the user forced a restart with the power
> button. The resulting `forceReset` report records `btn_rst` in AppleM68Buttons;
> this identifies the reset mechanism, not the cause of the preceding freeze.
> A separate virtualization CPU-resource report is present, but does not establish
> causation. Host-VPN mode has not passed full live acceptance and must not be
> described as a stable, fully verified mode. Disruptive testing is suspended.
> After reboot, the VM was not running, the host VPN route was restored, and the
> native service reported active protection without a breach.


The optional Workspace page contains setup, installation and a single Start
workspace action for the last selected machine. Starting opens the guest in a
separate, regular AppKit window in the same Claude Schleuse application. There
is one GUI application, one Dock icon and one menu-bar item. The settings window
stays available. Closing the guest display keeps the guest running; Open workspace
window brings the same display back. The GUI receives
`com.apple.security.virtualization`; the privileged network helper does not.
Existing VM preferences and disk packages are reused. There is no additional
launch daemon, login job, third-party virtualizer, service subscription or model
API dependency.

At the time of this historical test, the previous working native app was tagged
`working-1.5.21-before-vm` and VM work was still unpublished. The UTM replacement
was subsequently published as [build 37](../README.md).

## Storage and lifecycle

Choose a storage directory on the Workspace page using the native macOS folder
picker. The selection is saved as a bookmark. Startup and download polling read
external files on background tasks; an absent privacy prompt cannot block the
main interface. Folder access can be selected again while a previous read waits. Installers are kept below
`Installers`; each machine is a unique `Machines/<UUID>.schleusevm` package.
Nothing formats or attaches the host's physical volume. Existing files are not
overwritten. A disconnected external volume causes an error rather than creating
a replacement directory on the internal disk.

Each package contains a JSON manifest, a RAW virtual disk, hardware model, unique
machine identifier and auxiliary storage. All files must remain together.
An advisory lock prevents two application instances from writing the same disk.
Symlinked and hard-linked device files, unsupported manifests and incorrectly
sized disks are rejected. Copy or move packages only while the guest is stopped.
New workspace does not delete the preceding package.

The Apple restore-image API selects a compatible macOS release. Downloads accept
Apple HTTPS sources without cookies or credentials and stream directly to the
selected storage. Local IPSW files can also be selected. Installation validates
Apple's hardware requirements before allocation. CPU, memory and network settings
can change only while the guest is stopped; disk resizing is not implemented.
The host retains at least 4 GiB of configured RAM headroom.

Start, pause, resume and graceful guest shutdown are provided. Force power off
requires explicit confirmation because guest data may be lost. Closing a window
does not silently terminate a running guest; quitting during a running VM or an
installation is refused. RAM-state persistence and snapshots are not implemented.

Build 29 moves the VZ display out of the SwiftUI layout to prevent guest display
resizing from increasing the main window's minimum size. The guest window has
Pause/Resume and Shut down controls. A shutdown request resumes a paused guest
first, shows a waiting state and, after 20 seconds without a stop callback, offers
explicit force power off. No timeout automatically discards guest state. The
current test VM was stopped manually after the user approved force power off;
the previous build's graceful shutdown had not completed and its display was
black. Build 29 subsequently booted the raw ExFAT-backed VM to the real Setup
Assistant in a separate, stable-size window. English was selected on the language
page; the assistant was not continued and no account or license step was completed.
Pausing from the main window worked. A graceful shutdown from pause resumed the
guest and visibly entered the waiting state. The initial toolbar labels required
a further fix after live inspection; the fix sets explicit toolbar item titles
and actions in addition to their native button views.

### Installation progress (build 28)

The progress panel stays above the settings form, outside its scroll area. It
shows the current operation in Russian or English: preparation, Apple restore,
copying, flushing disk writes, verification, finalization and completion. Only
measured work has a numeric percentage. Copy and verification also show bytes;
preparation, flushing and finalization are indeterminate. Late callbacks cannot
move the panel back to an earlier stage. The Start workspace button appears only
after the completed workspace has been committed. A ready manifest restores the
completed state on relaunch; a killed installation is reported as interrupted.

On a non-APFS storage volume the application prepares its own temporary APFS
sparse image under `.Installations/<UUID>`, with no physical partition changes.
Apple restoration runs offline inside that image. The app then copies allocated
raw-disk extents to the selected volume, flushes writes and verifies each copied
extent with SHA-256 before committing the workspace. Existing incomplete files
are moved aside; ready workspaces are never replaced. Failed staging images are
retained. Successful staging images are detached and removed; a cleanup failure
keeps the image and reports a notice without marking the installed VM as failed.
This path needs temporary space for both virtual disks; it checks the worst-case
budget before creating an image.

## Isolation defaults

- New workspaces have no network device. The optional Isolated LAN is an
  internal Ethernet link with no forwarding or Internet access. Unrestricted
  NAT has been removed; legacy `nat` settings load as disconnected.
- No shared directories, clipboard agent, camera, audio input, host disks, USB
  storage passthrough, virtual sockets, serial ports or bridged host interfaces.
- Only the package's virtual disk and virtual display/keyboard/pointing devices,
  plus a virtual entropy source.
- New guest hardware identity; no host account, Apple ID, browser profile, project
  folder or credentials are imported automatically.

The selected design keeps the VPN client on the host Mac. Only AI applications
and projects are installed inside guest macOS; no guest VPN client is required.
The guest sees a virtual Ethernet device. Host-side egress must enforce the VPN
path for all guest traffic, including DNS, and close that path on tunnel loss.

The existing workspace remains on **isolated LAN without Internet** until its
network mode is explicitly changed. Build 30 adds an optional host-VPN mode
(described below). Adding that mode does not change an existing workspace or
automatically activate a Happ profile. The LAN is a Unix datagram pair feeding a file-handle network
attachment. Its built-in responder provides DHCP, gateway ARP and gateway ping,
and refuses DNS queries locally. It does not use vmnet NAT, a physical bridge,
a host IPv4/IPv6 socket, host DNS or a forwarding route. Other IP traffic,
multicast and IPv6 frames are discarded. The private /24, guest address (.2)
and simulated gateway (.1) are shown in settings. Each workspace's link is
independent even when two guests use the same subnet.

Network changes are saved under the workspace lock while the guest is stopped.
Installation always runs without a guest NIC; the chosen LAN is used on a normal
boot. Host-VPN mode uses its own pinned vmnet transport; there is no
unrestricted NAT fallback.

Acceptance must demonstrate the guest's public IPv4/IPv6 exit, DNS path, blocked
physical-interface fallback, tunnel-loss behavior, VPN recovery, host sleep/wake
and local-network isolation. Packet blocking must not depend solely on polling
or pausing the guest after a leak is already possible.
The guest language is selected in Setup Assistant. The manifest does not set or
measure the guest language; no private NVRAM editing or fabricated OS-language
check is used.
Account passwords and license agreements remain user steps.

The VM disk is not encrypted by this application. ExFAT storage does not provide
APFS cloning or normal Unix permission enforcement. The first real installation
on ExFAT failed with `AMRestoreErrorDomain` 35 (`failed to clean NAND`); the VZ
disk service reported `Punch hole is not supported (err code 25)`. Configuration
validation alone did not detect this incompatibility. Direct installation on
ExFAT is therefore not supported by this preview. A temporary APFS sparse image
on the same external SSD completed installation successfully without repartitioning
or formatting the physical drive. Moving the completed raw-disk workspace back
to ExFAT requires a separate real boot check; it must not be inferred from the
configuration probe. The completed workspace has now been copied back, with
SHA-256 read-back verification of all 3,868 allocated source extents (25.16 GiB
of data), exact metadata comparisons, and zero-gap boundary checks. The raw disk
retains its 80 GiB logical size. The failed pre-install workspace and the APFS
staging image are retained until the first-boot check succeeds.
FileVault inside the guest,
external-drive removal, host sleep/wake, NAT/VPN failure cases and recovery from
host crashes require separate validation. No absolute isolation or account-ban
avoidance guarantee is made.

## Validation

The signed capability probe confirmed virtualization support on the development
Apple silicon Mac and obtained Apple's compatible restore-image metadata. A real
workspace and disk were created on the selected external ExFAT SSD. Its platform,
storage and graphics configuration passed `VZVirtualMachineConfiguration.validate()`;
directory sharing, audio, console and socket arrays were checked empty. The new
isolated-LAN configuration also passed VZ validation with one file-handle network
attachment. Packet tests exercised real Unix socket transport and checked DHCP,
ARP, local DNS refusal, gateway ping, malformed-frame rejection and no responses
to Internet, host-LAN, spoofed or IPv6 traffic. Guest OS boot and DHCP negotiation
inside the guest are not claimed before installation.
Unit tests cover resource limits, non-overwrite behavior, invalid metadata,
device links and sizes, concurrent writers, absent volumes and download origins.
Guest installation and boot are recorded only after they have actually completed.

The downloaded Apple restore image passed a full ZIP CRC check (all entries),
not only a central-directory or file-length check. Its 25,595,954,706-byte size
matches the download manifest, and `VZMacOSRestoreImage` recognizes macOS 27.2.1
(26B131).
The offline installer then completed at 100% on APFS with 4 vCPUs, 6 GiB RAM and
an 80 GiB virtual disk. The saved plan retains isolated LAN for normal boot;
installation itself had no network device. Guest Setup Assistant and the English
language selection were later confirmed in build 29. In-guest DHCP, DNS, Internet
and full guest setup remain unverified. The selected LAN still has no Internet.

Build 28 has 97 passing Swift tests, including real sparse-file copies,
zero-filled gaps, read-back verification, intentional destination corruption,
preservation of previous files and rejection of busy or ready destinations.
The native progress component was rendered at 360 and 640 points in both themes
and languages. The new integrated APFS orchestration has not been used for a
second full macOS installation; the earlier successful installation used the
same Apple restore API and temporary-image approach through a local recovery
tool. Main-window interaction and installation of build 28 await an unlocked Mac.

Apple references: [macOS installation](https://developer.apple.com/documentation/virtualization/installing-macos-on-a-virtual-machine),
[Virtualization entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.virtualization),
[NAT attachment](https://developer.apple.com/documentation/virtualization/vznatnetworkdeviceattachment).

## Host VPN networking (build 30)

On macOS 26 or later the optional **Host Mac VPN** mode binds an Apple vmnet
shared network to one named system tunnel, including its current interface
index and IPv4 address. Automatic selection uses the system route to 1.1.1.1;
an explicit utun/tun/ppp/ipsec interface can be saved instead. Browser proxies
are insufficient. There is no physical bridge, global PF rewrite, host route
change, IP-forwarding toggle or guest VPN installation. CVMNet is this project's
own small bridge to the system vmnet framework, not a third-party dependency.

A Unix datagram NIC and a bounded packet gate separate the guest from vmnet.
The gate accepts its own guest MAC and IPv4 address only, drops IPv6 and reserved,
private, link-local and multicast destinations, and permits only local DHCP/ARP
and router ICMP errors as gateway exceptions. DHCP publishes explicit public DNS,
not the host resolver. Unknown DHCP options, host/search domains, WPAD and boot
file fields are removed. DNS-over-TCP mode returns a local truncated UDP reply
(RFC 7766) so the guest resolver retries through the same pinned network using
TCP. It does not open a host DNS socket. This is needed with the currently tested
VPN, where UDP queries time out even on the host while TCP DNS succeeds.

Interface checks run per frame and every 200 ms. They are an additional stop
condition, not the only barrier: vmnet itself pins egress to the selected
interface. After a lost/replaced tunnel, forwarding remains blocked until the
user reconnects. Native teardown finishes before creating a replacement on the
same subnet. Existing guest TCP sessions need to reconnect. A visible blocked
state, console subtitle and optional existing macOS notifications report loss.

The upstream VPN client must itself route all traffic through its remote VPN;
its own direct/bypass rules cannot be overridden by pinning packets to its TUN
interface. The UI states this limitation. The optional Happ action imports a
separate **Claude Schleuse VPN** full-routing profile using the documented
`happ://routing/add/` link, preserving an already active profile. Activation and
VPN reconnection are explicit. A full profile also changes host routing while
active. The prior routing profile and a private local backup are retained.

Observed checks on the development Mac:

- A disposable empty tunnel carried the control packet. After only that tunnel
  was deleted, five more test frames produced zero observed fallback packets on
  the physical interfaces and other host tunnels. The real VPN was not stopped.
- A positive test through the existing VPN observed the test frame on its exact
  selected tunnel and no other captured interface.
- The production CVMNet/VMHostVPN backend negotiated real DHCP Offer/ACK with the
  stable guest MAC and reserved address, answered gateway ARP, obtained a valid
  public TCP DNS answer with a matching transaction, and recreated the uplink
  while preserving the guest's Unix NIC. Public HTTP connectivity was also
  observed; the Cloudflare trace URL returned an HTTPS redirect, so this test
  does **not** establish the guest's public IP.
- 105 Swift tests cover the packet policy, malformed and truncated frames,
  private/reserved addresses, DNS sanitization, TCP fallback and old-plan
  compatibility, along with prior app checks. 12 packaging checks passed.
- The actual native settings component was rendered at 640/820 points in Russian
  and English, including the blocked/reconnect state. Installation and interaction
  in the installed build are recorded separately, after deployment.

These checks use simulated guest Ethernet frames, not a completed guest account.
Public IP inside guest macOS, its system resolver's TCP fallback, the chosen full
Happ profile, actual VPN restart, sleep/wake and recovery from host crashes still
require live acceptance. Existing Setup Assistant is deliberately not advanced.

## Follow-up hardening (build 31)

The cause of the host freeze remains unresolved. These changes are defensive,
not a claim that the freeze has been remediated:

- Tunnel loss closes the packet gate immediately but no longer starts vmnet
  teardown concurrently with the VPN provider removing its tunnel. The pinned
  uplink is retained, unused, until explicit reconnect or workspace stop.
- Network-object destruction is deferred until the stop callback has returned;
  completion is reported only after releasing the subnet reservation.
- A terminal Unix socket read error cancels its read source, preventing repeated
  readiness callbacks on a failed transport. EAGAIN and EINTR remain transient.
- A running guest is requested to pause after VPN loss. If pause fails, traffic
  still remains blocked and the application reports the pause failure. Reconnect
  does not resume the guest automatically; Continue is explicit and unavailable
  while the network is blocked.
- The Happ setup help now states that its routing-profile import does not apply
  to provider JSON configurations. On the development Mac a separate private
  JSON connection, Claude Schleuse VPN - UK, was imported before the freeze. Its
  proxy transport and authentication were preserved, freedom/direct outbounds
  removed, and TCP DNS routed through the proxy. The original subscription and
  ru profile remain available. It is a standalone copy, not subscription-managed.

The revised C lifecycle passed 12 local ARP-only creation/callback/stop cycles
under AddressSanitizer with all 12 callback contexts disposed. No VM or VPN
interruption was used for that check. The native paused/blocked settings view
was inspected in Russian and English at 640 and 820 points. Full live acceptance,
including pause after actual VPN loss, remains pending and is not replaced by
unit or component checks.

After the external SSD was reconnected, the existing ready workspace and IPSW
were found at their expected sizes. Native folder selection restored access to
the external SSD; no VM was recreated or disk formatted. Installed build
31 booted this raw ExFAT workspace to the real Setup Assistant welcome screen
through the existing utun7 tunnel. Pause was then confirmed both by the console
subtitle and the main settings' enabled Continue button. Guest setup was not
advanced and the host VPN was not interrupted. This bounded boot/pause check
passes, while the freeze cause and disruptive live acceptance remain unresolved.

## Language and region correction (build 32)

The previously displayed fixed English label was a requested preference, not a
measurement of the guest. It has been replaced with an explicit statement that
language and region are selected inside guest macOS. The unused guestLanguage
manifest field was removed; old JSON manifests still decode with that unknown
field ignored. The public VZMacOSInstaller API does not expose guest language or
region setters. No host global preferences, private NVRAM fields or guest disk
preferences are modified to pretend otherwise.

For the current guest, English was selected in Setup Assistant and the user's
chosen United Kingdom region was selected using its visible country selector.
The next migration page appeared, confirming advancement after that selection;
Set up as new was selected without importing host files. The earlier Russia
suggestion matched the host's en_RU locale, but its exact source was not traced.
This regional selection does not replace independent network egress validation.

## Host metadata boundary investigation (2026-12-01)

After the next boot, Setup Assistant again selected Russian. The previous GUI
check demonstrated a selection and advancement, not persistence or separation
from host regional metadata. It must not be treated as a verified isolation fix.

Read-only inspection found country override records in both the current guest's
auxiliary storage and the retained incomplete-installation package from before
guest Internet was enabled. A disposable auxiliary storage created through
`VZMacAuxiliaryStorage` alone, without an installer, VM start, or network, did not
contain those records. This narrows their introduction to a subsequent stage;
the exact write operation was not dynamically traced. Searching raw storage can
also find older records, so this is not a substitute for reading live guest
NVRAM variables.

Static inspection of the installed Apple Virtualization VM service found a
`CFLocaleCopyCurrent` / `CFLocaleGetValue(kCFLocaleCountryCode)` sequence copying
the country to offset 0xc4, and serialization of that same offset under
`host_country_code`. This is a host regional metadata channel in Apple's virtual
platform, independent of the application's directory-sharing and IP filters.
No supported switch for this field was found in the inspected public SDK.
No system binary, host locale, live guest firmware, or guest disk was modified.
The implementation must not claim complete host metadata anonymity.

A bounded diagnostic using the production `VMHostVPN` Ethernet backend obtained
the same public IPv4 as a separate HTTPS request from the host through its
current VPN. Its DHCP response contained the configured public DNS servers, and
its DNS query went through the pinned tunnel. This check used a separate test
NIC and subnet; it was not a request from inside the running guest OS and does
not complete guest acceptance or tunnel-loss testing. Exact local results and
binary inspection excerpts are kept in ignored `work/` and `outputs/` files.

The VM configuration still attaches no host directory, physical Wi-Fi adapter,
clipboard agent, camera, microphone, host disk, or guest socket service. Those
device choices do not suppress the virtual platform's country field. Apple also
documents that VM iCloud identities derive from host Secure Enclave information,
while remaining distinct from other VMs; this is another reason not to describe
Apple virtualization as making the host unidentifiable to Apple:
https://developer.apple.com/documentation/virtualization/using-icloud-with-macos-virtual-machines

### Post-setup guest observations and host self-test (build 33)

After the user completed setup, commands in the actual guest confirmed
`en_GB.UTF-8`, `Europe/London`, and live `SetupCountryOverride=RU` and
`lca_wifi_country_override=RU`. Guest System Settings was changed to English
(UK) as its only preferred language, British spelling, and UK-only dictation
language (dictation remains off). Region UK, British keyboard, London timezone,
and disabled Siri with a UK language/British voice were already selected.
Language persistence after a restart is still pending; no guest NVRAM was written
and the host's preferences were not changed.

An HTTPS request made in the actual guest returned the same public IPv4 as the
host and Happ's local SOCKS proxy. IPinfo identified that address as London/GB;
RIPE RDAP identified its /24 as GB. The guest Google search screenshot instead
showed Moscow "From your IP address". This discrepancy does not by itself prove
an origin-IP leak, nor does the UK registration prove physical server location.
Destination-specific routing and guest acceptance remain separate checks.
Inspection then found Happ's ordinary UK subscription server selected rather
than the prepared full-tunnel copy. A tunnel interface alone cannot establish
that the provider sends every destination through its proxy.

The host self-test also included vmnet's `bridge100` as a physical Internet
exit. A bound TCP attempt through Wi-Fi was refused immediately, while the
internal vmnet bridge timed out and invalidated the strict aggregate proof.
Build 33 excludes a bridge only when all its members are positively identified
as vmnet interfaces and its scoped default route has no upstream gateway.
Mixed, physical, routed, and unknown bridges remain included. Firewall rules
and kernel-counter requirements are unchanged. Failed proofs now report the
blocked/untested interfaces and before/after counters for diagnosis.
The 106-test suite passed. Build 33 was installed and its strict deep signature
check passed. With the real guest running and `bridge100` present, a fresh
application self-test returned `leakProbePassed=true`, 48 rules and no error.
No VPN-loss test was performed.

The guest did not acknowledge the graceful shutdown request and showed a black
display. The user explicitly approved force-stopping only the guest. While it
was stopped, Happ was switched to the existing `Claude Schleuse VPN - UK` copy;
the UI confirmed that exact profile selected. After the update the existing
guest booted and the user logged in manually. Guest Safari's IPinfo JSON showed
the same public address and London/GB; an independently opened WHOER page also
showed UK and Europe/London. A new private Safari window still showed Russia on
Google. Google's own `/sorry/` response inside that guest explicitly displayed
the same public IPv4, also matching a host SOCKS request. No CAPTCHA was solved.
These observations point to Google's IP geolocation differing from RIPE and
IPinfo, rather than an origin address exposed in these particular requests.
They do not establish every possible destination, protocol or failure case.
Changing Google's search region would change presentation, not this mapping;
another exit address or a correction by Google is needed for consistent UK
classification. Guest firmware country metadata remains a separate unresolved
boundary, and the host-freeze limitation above still applies.
