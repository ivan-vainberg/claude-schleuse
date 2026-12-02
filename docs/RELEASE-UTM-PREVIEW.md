# Claude Schleuse 1.5 — UTM Preview

## Build 38 — IPv4 for new macOS guests

Build 38 fixes the guest route on which a Chromium-based browser (Claude Desktop also uses Chromium through Electron) could resolve a site and connect over TCP, then receive no reply during the TLS handshake. The new kit configures an IPv4-only sing-box tunnel and disables IPv6 on the guest Ethernet service. Guest TCP, DNS and UDP use the encrypted relay to the host’s Happ VPN. PF blocks direct internet access.

On Apple Silicon, download build 38 and generate a fresh kit from the UTM tab. Existing kits keep the settings of the build that created them. The guest network check now fails if the guest has a route to the public IPv6 test address. [Release downloads](https://github.com/ivan-vainberg/claude-schleuse/releases/tag/current) · [Guest setup guide](UTM-NEW-INSTALL.md)

CI passed on Apple Silicon and Intel. Local checks covered kit generation with sing-box 1.14.6 and the packaged app’s signature. A full installation in a fresh VM with Claude Desktop remains unverified. [Build 38 CI results](https://github.com/ivan-vainberg/claude-schleuse/actions/runs/46768638844)

## Build 37 — UTM integration

This preview replaces the experimental built-in macOS virtual machine with
[UTM](https://mac.getutm.app/) and keeps Claude Schleuse focused on host network
protection. The UTM tab opens a selected VM, checks that it uses the Apple backend
with one Host Only adapter, shows the host relay state, and provides a preparation
kit for the guest network.

## Included

- A macOS app for Apple Silicon, version 1.5 (37).
- A host relay that serves one selected UTM machine only while the Happ UTM
  profile and Claude Schleuse host protection are healthy.
- A preparation script that creates separate host and guest kits with a fresh
  machine-specific key. The guest installer configures a persistent sing-box TUN,
  private gateway, DNS and PF rules. A guest-side check tests HTTPS, DNS, UDP and
  blocking of direct Ethernet.
- [New installation guide](UTM-NEW-INSTALL.md) in Russian.

## Requirements and limits

UTM, Happ and sing-box are separate software; this archive does not include their
binaries or create a Happ VPN profile. The network kit expects the documented
full-tunnel Happ UTM profile, a Host Only macOS VM and manual execution of the
guest installer. The app cannot read the guest's tunnel state: verify it inside
the guest before relying on it. The tested VPN exit appeared as London/GB to
IPinfo while Google classified the same address as Moscow. A macOS reinstall
does not change that classification.

This remains an **experimental preview**. The earlier host freeze has not been
attributed or reproduced, and full live acceptance for VPN loss, sleep/wake,
IPv6 and Intel GUI use remains incomplete. The app is ad-hoc signed and not
notarized. Existing browser and host protection remain IP-based, not process
isolation.

## Verification

- Public source and package-maintenance tests passed locally.
- Swift core tests passed locally (75 tests).
- Apple Silicon release build and strict/deep code-signature verification passed
  locally. [GitHub's Apple Silicon and Intel matrix](https://github.com/ivan-vainberg/claude-schleuse/actions/runs/46673041877)
  passed with 75 Swift and 14 packaging tests on each runner.

**По-русски:** сборка 37 переводит виртуальную среду на отдельное приложение
UTM. Вкладка показывает требования к машине и состояние шлюза; настройка
туннеля и проверка прямого выхода выполняются внутри гостевой macOS. Это
предварительная версия с незавершёнными испытаниями отказа VPN и сна Мака.
