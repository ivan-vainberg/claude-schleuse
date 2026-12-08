# Claude Schleuse

[Русский](README.ru.md) · [Testing](docs/TESTING.md) · [Security](SECURITY.md)

A native macOS menu bar app that blocks direct connections to selected AI services and optionally verifies the public egress IP against an IP/CIDR allowlist.

**Version 1.5 is an experimental public preview.** It is an IP-address firewall, not a process sandbox or an anonymity guarantee. It requires a separately configured VPN in TUN mode. The app does not include a VPN, sell model access, or require API keys.

## Features

- Independent profiles for Claude, Cursor, ChatGPT, Codex, Gemini, Antigravity, Copilot and other services.
- A separate browser profile for selected AI services. Rules are shared across processes; unrelated browser tabs are never paused or closed.
- Configurable gateway/direct domains and additional protected domains. Routing must also be configured in the VPN client.
- Public IP on Overview, refreshed even when allowlist enforcement is off. Five HTTPS sources provide primary and fallback checks; two independent sources must agree.
- Optional IPv4/IPv6 and CIDR allowlist enforcement. Mismatches, network changes and expired verification block protected traffic, including existing connections. Unverified IPv6 stays blocked when enforcement is enabled.
- Native notifications, Russian/English independent of the system language, launch at login and menu bar startup.
- Closing the window hides the Dock icon and keeps protection running. Cmd+Q follows the configured exit policy.
- One selected application is opened at a time after a fresh protection check. Selecting protection profiles does not launch applications.

## Requirements

- macOS 13 or later.
- A VPN that exposes a supported tunnel interface (`utun`, `ipsec`, `ppp` or `tun`).
- Administrator authorization to install or remove the privileged helper.
- For building: Swift 6+ in Xcode or Apple Command Line Tools, plus the developer tools' Python 3 for packaging/tests.

There are no third-party Swift package dependencies. Runtime components use native macOS frameworks and the system `curl`, PF and launchd tools. The downloadable [UTM preview](https://github.com/ivan-vainberg/claude-schleuse/releases/tag/current) is **arm64 (Apple Silicon)**.

## Build and install

```sh
bash scripts/test.sh --disable-sandbox
python3 -m unittest discover -s Tests/Packaging -v
bash scripts/build-app.sh
```

The output is `outputs/Claude Schleuse.app`. Move it to `/Applications`, launch it, and select **Connect protection**. The installer uses one administrator request. macOS notification permission is separate and requested only when enabling notifications.

The preview uses an **ad-hoc signature** and is not notarized. Downloaded binaries are subject to Gatekeeper. Prefer building from reviewed source; no instruction here disables Gatekeeper or certificate validation.

The installer keeps one privileged service at `/Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard`. On first launch from Applications, the app enables login startup for the current user. Turn it off under Application → Startup. The app remembers that choice across updates. The app itself is registered in macOS Login Items. At login it adds its menu bar icon and enables protection even if macOS has already reopened a protected client. API credentials are not read by Claude Schleuse.

For a local update, quit the GUI and run:

```sh
sudo bash scripts/deploy-local.sh "$PWD/outputs/Claude Schleuse.app"
```

The update script verifies signatures and retains the previous app for rollback. Only run privileged installation scripts from a source/build you trust.

## Uninstall

Quit Claude Schleuse with **Cmd+Q**. Closing the window alone keeps it running. Review the plan first:

```sh
bash scripts/uninstall-helper.sh --dry-run
sudo bash scripts/uninstall-helper.sh
```

This removes the current and legacy service jobs, the invoking/console user's login agent, the helper, CLI and runtime sockets. The app, logs, documents, API secrets and settings are kept. To additionally delete this app's root configuration, explicitly use `--purge-settings`.

The uninstaller refuses to discard recovery tools if firewall teardown, process resume, executable verification or service unloading fails. Older installations whose CLI is in a writable directory should be updated first. After successful service removal, remove `/Applications/Claude Schleuse.app` normally.

## Configuration and privacy

Use the GUI to select profiles and gateway addresses. `config/gateway.example.json` and `.env.example` are optional documentation templates, not live account settings. Keep real credentials outside Git; `.secrets/` and local environment files are ignored. Never attach raw local configuration or packet captures to public issues.

External IP requests disclose your egress address to public HTTPS services: ident.me, checkip.amazonaws.com, ipify, icanhazip.com and ifconfig.co. Checks use no cookies or API keys. IP changes are detected on the polling interval, not instantaneously. If the GUI fully quits while the helper remains active, filtering continues but native notifications require the GUI to be running.

The optional **Permissions** check reads saved system records for Full Disk Access, Accessibility and Screen Recording for independently selected apps every 30 seconds. It may require Full Disk Access for Claude Schleuse. Results remain in memory; permissions are not changed and launching is not gated by them. A missing record does not mean access is denied. This experimental reader uses a private macOS database format and cannot prove effective access. No other permission checks are offered.

## Limits and validation

The UTM tab opens the UTM library and a selected virtual machine package, including one on an external SSD. UTM manages guest installation, storage, and power.

If host IP forwarding blocks the UTM gateway, a warning appears on every tab. Open UTM settings and turn forwarding off to let the gateway reconnect. Changing IPv4 and IPv6 forwarding requires administrator approval and can affect Internet Sharing and other VMs using NAT.

For a fresh macOS VM, generate a new network kit from the UTM tab. The guest uses IPv4 through the host’s Happ VPN, and PF blocks direct internet access on the Host Only adapter. This avoids the IPv6 route on which the TLS handshake failed in Chromium (Claude Desktop uses Chromium through Electron). Kits generated with build 37 retain the earlier settings. [UTM setup and verification](docs/UTM-NEW-INSTALL.md)

Google filtering defaults to strict shared ranges. An optional [resolved-address mode](docs/GOOGLE-FILTERING.md) reduces collateral search blocks with explicitly reduced coverage.

Rules match IP addresses, not browser tabs or executable identities. Shared CDN ranges can affect other sites. Direct-domain exceptions cannot override an address still protected by another selected service. DNS, cookies and geolocation permissions are outside this app's scope. Protection is not guaranteed before the helper starts after boot.

Swift tests cover the host protection policies. Maintenance tests exercise the uninstaller against a disposable filesystem and mocked system commands. Live IPv4 blocking and a strict TUN block were confirmed with kernel counters on the development Mac. [Clean helper installation, reinstallation and removal passed on a disposable hosted Mac](https://github.com/ivan-vainberg/claude-schleuse/actions/runs/46327581256). Interactive authorization/Gatekeeper checks, live IPv6, Intel GUI runtime and the final build's disruptive network/sleep/reboot scenarios remain pending. See [the validation matrix](docs/TESTING.md).

## License and attribution

MIT. Original network-engine attribution is preserved in [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). This is an independent project, not an official Anthropic, OpenAI, Google or Rubilnik release.

[Vainberg](https://вайнберг.рф)
