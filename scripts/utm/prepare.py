#!/usr/bin/env python3
"""Prepare a fresh, machine-bound UTM/Happ network kit without changing the live VM."""
import argparse
import base64
import json
import os
from pathlib import Path
import plistlib
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
RELAY_IP = "192.168.160.1"
GUEST_IP = "192.168.160.2"
RELAY_PORT = 49572
HAPP_PORT = 49574


def fail(message):
    raise ValueError(message)


def machine_details(package):
    if package.suffix.lower() != ".utm":
        fail("Select a .utm package")
    with (package / "config.plist").open("rb") as stream:
        config = plistlib.load(stream)
    if config.get("Backend") != "Apple":
        fail("The VM must use UTM's Apple backend")
    if config.get("System", {}).get("Boot", {}).get("OperatingSystem") != "macOS":
        fail("The VM must boot macOS")
    network = config.get("Network", [])
    if len(network) != 1 or network[0].get("Mode") != "Host":
        fail("The VM must have exactly one Host Only adapter")
    if config.get("Sharing"):
        fail("Remove shared folders before preparing the network kit")
    mac = network[0].get("MacAddress", "").lower()
    parts = mac.split(":")
    if len(parts) != 6 or any(len(p) != 2 or any(c not in "0123456789abcdef" for c in p) for p in parts):
        fail("Invalid VM MAC address")
    uuid = config.get("Information", {}).get("UUID")
    if not isinstance(uuid, str) or not uuid:
        fail("Missing VM UUID")
    return {"uuid": uuid, "package": str(package), "arpMAC": ":".join(format(int(p, 16), "x") for p in parts)}


def happ_credentials(path):
    data = json.loads(path.read_text())
    outbound = data.get("outbounds", [{}])[0]
    if (outbound.get("type"), outbound.get("server"), outbound.get("server_port")) != ("socks", "127.0.0.1", HAPP_PORT):
        fail("Happ configuration must expose the dedicated authenticated SOCKS port 49574")
    username, password = outbound.get("username"), outbound.get("password")
    if not username or not password:
        fail("Happ SOCKS credentials are missing")
    return username, password


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")
    path.chmod(0o600)


def copy_file(source, dest, mode):
    shutil.copyfile(source, dest)
    dest.chmod(mode)


def prepare(package, binary, license_file, profile, output):
    package = package.resolve(strict=True)
    details = machine_details(package)
    username, password = happ_credentials(profile)
    if output.exists():
        fail("Output already exists: " + str(output))
    if not binary.is_file() or not os.access(binary, os.X_OK):
        fail("sing-box binary is missing or not executable")
    if not license_file.is_file():
        fail("sing-box license file is missing")

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".utm-kit-", dir=output.parent) as temporary:
        root = Path(temporary)
        root.chmod(0o700)
        if stat.S_IMODE(root.stat().st_mode) != 0o700:
            fail("Output volume cannot protect the configuration files")
        host, guest = root / "host", root / "guest"
        host.mkdir(mode=0o700)
        guest.mkdir(mode=0o700)
        key = base64.b64encode(secrets.token_bytes(16)).decode()
        host_config = {
            "log": {"level": "warn"},
            "inbounds": [{"type": "shadowsocks", "tag": "guest", "listen": RELAY_IP,
                          "listen_port": RELAY_PORT, "network": "tcp",
                          "method": "2022-blake3-aes-128-gcm", "password": key}],
            "outbounds": [{"type": "socks", "tag": "happ", "server": "127.0.0.1",
                           "server_port": HAPP_PORT, "version": "5",
                           "username": username, "password": password}],
            "route": {"rules": [{"ip_is_private": True, "action": "reject"}], "final": "happ"},
        }
        guest_config = {
            "log": {"level": "warn"},
            "dns": {"servers": [{"type": "udp", "tag": "vpn-dns", "server": "1.1.1.1",
                                 "detour": "host-gateway"}], "final": "vpn-dns"},
            "inbounds": [{"type": "tun", "tag": "guest-tun", "interface_name": "utun19",
                          # This Happ profile has a working IPv4 exit. Advertising IPv6
                          # lets Chromium start TLS on a path the relay cannot complete.
                          "address": ["172.30.254.1/30"],
                          "mtu": 1400, "auto_route": True, "stack": "mixed"}],
            "outbounds": [{"type": "shadowsocks", "tag": "host-gateway", "server": RELAY_IP,
                           "server_port": RELAY_PORT, "bind_interface": "en0", "udp_over_tcp": True,
                           "method": "2022-blake3-aes-128-gcm", "password": key}],
            "route": {"rules": [{"port": 53, "action": "hijack-dns"},
                                {"ip_is_private": True, "action": "reject"}],
                      "final": "host-gateway"},
        }
        write_json(host / "host.json", host_config)
        write_json(host / "machine.json", details)
        write_json(guest / "guest.json", guest_config)
        for folder in (host, guest):
            copy_file(binary, folder / "sing-box", 0o755)
            copy_file(license_file, folder / "LICENSE", 0o644)
        for name in ("relay.py", "install-host.sh", "enable-microphone.sh"):
            copy_file(HERE / name, host / name, 0o755)
        for name in ("guest-network.sh", "guest.pf", "guest.plist", "setup-guest.sh",
                     "Install Guest Network.command", "check-guest.sh", "Check Guest Network.command",
                     "proof.pl"):
            copy_file(HERE / name, guest / name, 0o755 if name.endswith((".sh", ".command")) else 0o644)
        agent = {"Label": "com.vainberg.claude-schleuse.utm-relay", "RunAtLoad": True,
                 "KeepAlive": True, "ThrottleInterval": 10, "Umask": 0o77,
                 "ProcessType": "Background", "ProgramArguments": ["/usr/bin/python3",
                 str(Path.home() / "Library/Application Support/Claude Schleuse/UTM Network/relay.py")]}
        (host / "utm-relay.plist").write_bytes(plistlib.dumps(agent))
        for folder, config in ((host, "host.json"), (guest, "guest.json")):
            result = subprocess.run([str(folder / "sing-box"), "check", "-c", str(folder / config)],
                                    capture_output=True, text=True)
            if result.returncode:
                fail("sing-box rejected " + config + ": " + result.stderr[-500:])
        root.rename(output)
    print("Prepared", output)
    print("Host installer:", output / "host/install-host.sh")
    print("Share only this folder with the guest:", output / "guest")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--utm", required=True, type=Path, help="new UTM .utm package")
    parser.add_argument("--sing-box", required=True, type=Path, help="official sing-box executable")
    parser.add_argument("--license", required=True, type=Path, help="its LICENSE file")
    parser.add_argument("--happ-config", type=Path, default=Path.home() / "Library/Application Support/Claude Schleuse/UTM Network/host.json")
    parser.add_argument("--output", required=True, type=Path, help="new private output directory")
    args = parser.parse_args()
    try:
        prepare(args.utm, args.sing_box, args.license, args.happ_config, args.output)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print("Preparation failed:", error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
