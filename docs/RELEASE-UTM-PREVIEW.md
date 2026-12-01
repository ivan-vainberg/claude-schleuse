# Claude Schleuse 1.5 — UTM Preview (37)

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
