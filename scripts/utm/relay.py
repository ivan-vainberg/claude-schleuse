#!/usr/bin/python3
"""Run the authenticated UTM Host Only relay while host protection is active."""
import json
import os
from pathlib import Path
import re
import subprocess
import socket
import time

DIRECTORY = Path.home() / "Library/Application Support/Claude Schleuse/UTM Network"


def output(args):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=3, text=True)


def profile_present():
    try:
        with socket.create_connection(("127.0.0.1", 49574), timeout=1) as peer:
            peer.sendall(bytes([5, 1, 2]))
            return peer.recv(2, socket.MSG_WAITALL) == bytes([5, 2])
    except OSError:
        return False


def status(profile):
    if output(["/usr/sbin/sysctl", "-n", "net.inet.ip.forwarding"]).strip() != "0" or output(
        ["/usr/sbin/sysctl", "-n", "net.inet6.ip6.forwarding"]).strip() != "0":
        return "forwarding", None
    state = json.loads(output(["/usr/local/bin/claude-schleuse", "status"]))["state"]
    if not (state.get("isVPN") and state.get("isGuardActive") and not state.get("isPaused")
            and not state.get("isBreached") and state.get("pfRuleCount", 0) > 0
            and state.get("leakProbePassed") is True and not state.get("lastError")
            and state.get("tunnelMode") == "TUN" and state.get("pfAttachMode") in ("com.apple/*", "main ruleset")):
        return "guard", None
    gate = state.get("ipGuard") or {}
    if gate.get("trafficBlocked") or ((gate.get("settings") or {}).get("enabled") and gate.get("status") != "matched"):
        return "guard", None
    # Only this dedicated full-tunnel Happ profile serves the authenticated port.
    # The relay itself has exactly one outbound, to this same loopback endpoint.
    if not profile_present():
        return "profile", None
    interfaces = output(["/sbin/ifconfig", "-a"])
    for block in re.split(r"\n(?=\S)", interfaces):
        bridge = re.match(r"(bridge\d+):", block)
        if not bridge or not re.search(r"\binet 192\.168\.160\.1 netmask 0xffffff00\b", block):
            continue
        members = re.findall(r"\bmember: (\S+)", block)
        if members and all(re.fullmatch(r"vmenet\d+", name) for name in members):
            # Match the provisioned adapter. The relay authenticates the guest
            # separately with its per-machine key.
            peers = output(["/usr/sbin/arp", "-an", "-i", bridge.group(1)])
            if any(" at " + profile["arpMAC"] + " on " in line for line in peers.splitlines()):
                return "ready", bridge.group(1)
            return "adapter", None
    return "bridge", None


def report(code, package):
    dst = DIRECTORY / "status.json"
    tmp = dst.with_suffix(".tmp")
    tmp.write_text(json.dumps({"status": code, "package": package, "time": time.time()}))
    os.replace(tmp, dst)


def stop(process):
    if process and process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()


def serve():
    profile = json.loads((DIRECTORY / "machine.json").read_text())
    template = json.loads((DIRECTORY / "host.json").read_text())
    child = None
    active_interface = None
    try:
        while True:
            try:
                reason, interface = status(profile)
            except (OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
                reason, interface = "unavailable:" + type(exc).__name__, None
                if isinstance(exc, OSError) and exc.filename:
                    reason += ":" + Path(exc.filename).name
            if child and (child.poll() is not None or interface != active_interface):
                stop(child)
                child = None
            if interface and child is None:
                template["inbounds"][0]["bind_interface"] = interface
                config = DIRECTORY / "bound.json"
                config.write_text(json.dumps(template))
                child = subprocess.Popen([DIRECTORY / "sing-box", "run", "-c", config],
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                active_interface = interface
            if child and child.poll() is None:
                reason = "relay"
            report(reason, profile["package"])
            time.sleep(3)
    finally:
        stop(child)


if __name__ == "__main__":
    os.umask(0o077)
    serve()
