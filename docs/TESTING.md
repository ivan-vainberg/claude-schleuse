# Validation matrix — 1.5 public preview

## Automated checks

| Check | Evidence |
|---|---|
| Swift core | 53 local tests passed before public packaging changes; rerun with every change |
| Uninstaller | 12 local disposable-filesystem/command-boundary tests passed: success, refusal on active GUI, failed teardown, failed unload, modified executable, explicit purge, repeated removal, dry-run |
| Source publication | Tracked-file scan for private/generated paths, personal home paths and common credential formats |
| Package | Fresh app staging, deep/strict ad-hoc signature verification; no legacy installer in the app |
| CI | [Passed on `macos-15` (arm64) and `macos-15-intel`](https://github.com/ivan-vainberg/claude-schleuse/actions/runs/46327500213) on 2026-11-30: each ran 53 Swift and 12 maintenance tests, built the app and verified deep/strict signing |
| Clean hosted VM | [Passed](https://github.com/ivan-vainberg/claude-schleuse/actions/runs/46327581256) on 2026-11-30: fresh helper install, default OFF state, repeat install/update registration, removal and absence of its launchd job |

Core and isolated maintenance tests do not use root or change the host's PF, VPN, startup jobs or sleep settings. The separate disposable-VM lifecycle test uses root only on its fresh hosted runner. No live API credentials are needed.

## Live checks on the development Mac

The installed 1.5 build 16 confirmed normal direct IPv4 blocking and isolated strict blocking of one target through TUN using kernel counters. The five public IP services agreed while allowlist enforcement was off. Notification Center delivery, RU/EN persistence, application identity handling for Codex, menu-bar window behavior and one system background-app entry were observed.

Public packaging build 17 changes maintenance/distribution files. It does not replace the running development installation. The rewritten uninstaller is tested in isolation, not by removing the user's active protection.

## Pending before recommending a stable binary release

- Interactive installation on a clean Mac, including actual authorization count, notifications permission and Gatekeeper behavior. Headless helper lifecycle has passed on the hosted VM.
- Live IPv6 on a suitable network.
- Actual VPN disconnect/reconnect and network handover on the final distribution build.
- Sleep/wake, reboot/login startup and background registration after reboot.
- Intel runtime verification, beyond building/testing in CI.

No disruptive tests were run as part of public-source preparation. Historical live tests are not presented as fresh verification of changed installation code.

## Optional disruptive recorder

`scripts/acceptance.py --help` documents all options. The `--run` suite requires explicit `--allow-disruption`, a VPN identifier, current and secondary SSIDs, and a valid physical interface. It changes connections and arms a reboot recorder; `--sleep` additionally sleeps the Mac. Review the entire script on a dedicated test machine before using it. Reboot itself is not performed automatically.

The observer saves local results and flags below `/Library/Application Support/Claude Schleuse/Acceptance`. Never publish its raw output without reviewing/redacting it. Runtime application use does not require this Python recorder.

The CI runner labels follow the [GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners). No CI run is represented as completed before publication.

A separate **Disposable Mac installation smoke test** workflow is manual-only, requires an explicit confirmation input and the main branch, refuses any existing installation, and runs on a fresh hosted VM. It exercises helper installation, reinstallation and removal without opening the GUI or enabling filtering. It [passed on a clean hosted Mac](https://github.com/ivan-vainberg/claude-schleuse/actions/runs/46327581256); it does not validate interactive authorization count, GUI behavior, VPN behavior or IPv6.

## Local VM networking branch

Build 30 adds a host-VPN-bound virtual NIC on macOS 26+, with 105 passing Swift
tests and 12 packaging tests. Its native DHCP/ARP/TCP-DNS transport and reconnect
were exercised with simulated guest frames. A disposable tunnel-loss test
observed no fallback onto other interfaces. These results do not complete
in-guest public-IP/DNS, full VPN-profile activation, real VPN restart or sleep/wake
acceptance. See [the VM evidence and limits](VIRTUAL-WORKSPACE.md#host-vpn-networking-build-30).
