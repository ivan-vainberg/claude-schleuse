"""Exercise the public preparation kit without touching a real VM or VPN."""
import importlib.util
import json
from pathlib import Path
import plistlib
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("utm_prepare", ROOT / "scripts/utm/prepare.py")
PREPARE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PREPARE)


class UTMPreparationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.package = self.root / "New macOS.utm"
        self.package.mkdir()
        self.config = {
            "Backend": "Apple",
            "Information": {"UUID": "11111111-2222-3333-4444-555555555555"},
            "System": {"Boot": {"OperatingSystem": "macOS"}},
            "Network": [{"Mode": "Host", "MacAddress": "5a:26:17:06:04:cc"}],
        }
        self.save_config()
        self.binary = self.root / "sing-box"
        self.binary.write_text("#!/bin/sh\nexit 0\n")
        self.binary.chmod(0o755)
        self.license = self.root / "LICENSE"
        self.license.write_text("test license\n")
        self.profile = self.root / "happ.json"
        self.profile.write_text(json.dumps({"outbounds": [{"type": "socks", "server": "127.0.0.1",
            "server_port": 49574, "username": "local-user", "password": "local-secret"}]}))
        self.output = self.root / "kit"

    def save_config(self):
        (self.package / "config.plist").write_bytes(plistlib.dumps(self.config))

    def prepare(self):
        PREPARE.prepare(self.package, self.binary, self.license, self.profile, self.output)

    def test_separates_host_secret_from_guest_kit_and_binds_machine(self):
        self.prepare()
        host = json.loads((self.output / "host/host.json").read_text())
        guest = json.loads((self.output / "guest/guest.json").read_text())
        machine = json.loads((self.output / "host/machine.json").read_text())
        self.assertEqual(host["inbounds"][0]["password"], guest["outbounds"][0]["password"])
        self.assertNotIn("local-secret", (self.output / "guest/guest.json").read_text())
        self.assertNotIn("local-user", (self.output / "guest/guest.json").read_text())
        self.assertEqual(machine["arpMAC"], "5a:26:17:6:4:cc")
        self.assertEqual(machine["package"], str(self.package.resolve()))
        self.assertEqual((self.output / "guest/guest.json").stat().st_mode & 0o777, 0o600)
        self.assertEqual((self.output / "host/host.json").stat().st_mode & 0o777, 0o600)
        self.assertTrue((self.output / "guest/Check Guest Network.command").exists())
        self.assertTrue((self.output / "host/enable-microphone.sh").stat().st_mode & 0o100)
        self.assertFalse((self.output / "guest/enable-microphone.sh").exists())

    def test_new_guest_tun_routes_only_ipv4_to_host_relay(self):
        self.prepare()
        guest = json.loads((self.output / "guest/guest.json").read_text())
        tun, = guest["inbounds"]
        self.assertEqual(tun["address"], ["172.30.254.1/30"])
        self.assertTrue(tun["auto_route"])
        relay, = guest["outbounds"]
        self.assertEqual((relay["server"], relay["server_port"]), ("192.168.160.1", 49572))
        self.assertEqual(guest["route"]["final"], relay["tag"])
        self.assertEqual(guest["dns"]["servers"][0]["detour"], relay["tag"])

    def test_rejects_nonisolated_adapter_and_existing_output(self):
        self.config["Network"] = [{"Mode": "Shared", "MacAddress": "5a:26:17:06:04:cc"}]
        self.save_config()
        with self.assertRaisesRegex(ValueError, "Host Only"):
            self.prepare()
        self.assertFalse(self.output.exists())
        self.config["Network"][0]["Mode"] = "Host"
        self.save_config()
        self.output.mkdir()
        marker = self.output / "keep"
        marker.write_text("existing")
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.prepare()
        self.assertEqual(marker.read_text(), "existing")


if __name__ == "__main__":
    unittest.main()
