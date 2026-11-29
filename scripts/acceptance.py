#!/usr/bin/python3
"""Local acceptance recorder. No API keys, user traffic, or application files are read."""
import argparse
import errno
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

ROOT = Path('/Library/Application Support/Claude Schleuse/Acceptance')
RESULTS = ROOT / 'results'
CLI = '/usr/local/bin/claude-schleuse'
ANCHOR = 'com.apple/claude_schleuse'
VPN = ''
IFACE = 'en0'
ORIGINAL_SSID = ''
SECOND_SSID = ''
V4 = '160.79.104.10'
V6 = '2607:6bc0::10'
BOOT_PLIST = Path('/Library/LaunchDaemons/com.vainberg.claude-schleuse.acceptance.plist')
OWNER = os.getuid()


def now():
    return dt.datetime.now(dt.timezone.utc).isoformat()


def run(args, timeout=15):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return {'code': p.returncode, 'out': p.stdout.strip(), 'err': p.stderr.strip()}
    except subprocess.TimeoutExpired:
        return {'code': -1, 'out': '', 'err': 'timeout'}


def save(name, value):
    RESULTS.mkdir(parents=True, exist_ok=True)
    os.chmod(ROOT, 0o755)
    os.chmod(RESULTS, 0o755)
    path = RESULTS / (name + '.json')
    temp = path.with_suffix('.pending')
    temp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')
    os.chmod(temp, 0o600)
    os.chown(temp, OWNER, -1)
    os.replace(temp, path)


def status():
    r = run([CLI, 'status'], 6)
    try:
        value = json.loads(r['out'])
        return value.get('state') if value.get('success') else None
    except ValueError:
        return None


def counters():
    r = run(['/sbin/pfctl', '-a', ANCHOR, '-vvs', 'rules'])
    in_block = False
    packets = None
    for line in r['out'].splitlines():
        if 'block' in line and 'schleuse_targets' in line:
            in_block = True
        elif in_block:
            if line.startswith('@'):
                break
            m = re.search(r'Packets:\s*(\d+)', line)
            if m:
                packets = int(m.group(1))
                break
    return {'block_packets': packets, 'accessible': r['code'] == 0,
            'rule_lines': len([x for x in r['out'].splitlines() if x.startswith('@')])}


def ipv6_sources():
    text = run(['/sbin/ifconfig', IFACE])['out']
    return [x for x in re.findall(r'inet6\s+([^\s%]+)', text)
            if not x.startswith(('fe80:', '::1'))]


def probe(family=socket.AF_INET, port=62001):
    target = V4 if family == socket.AF_INET else V6
    before = counters()
    result = {'family': 'IPv4' if family == socket.AF_INET else 'IPv6', 'target': target,
              'interface': IFACE, 'before': before, 'at': now()}
    sock = socket.socket(family, socket.SOCK_STREAM)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        option = 25 if family == socket.AF_INET else 125
        level = socket.IPPROTO_IP if family == socket.AF_INET else socket.IPPROTO_IPV6
        sock.setsockopt(level, option, struct.pack('I', socket.if_nametoindex(IFACE)))
        if family == socket.AF_INET:
            sock.bind(('', port))
            address = (target, 443)
        else:
            sources = ipv6_sources()
            if not sources:
                result['outcome'] = 'unavailable_no_routable_ipv6'
                return result
            sock.bind((sources[0], port, 0, 0))
            address = (target, 443, 0, 0)
        sock.settimeout(1.5)
        try:
            sock.connect(address)
            result['outcome'] = 'CONNECTED_DIRECTLY'
        except OSError as e:
            result['outcome'] = 'socket_error'
            result['errno'] = e.errno
        after = counters()
        result['after'] = after
        a, b = before['block_packets'], after['block_packets']
        result['kernel_block_proved'] = a is not None and b is not None and b > a and result.get('errno') in (errno.EPERM, errno.EACCES, errno.ECONNREFUSED, errno.ECONNRESET)
        return result
    finally:
        sock.close()


class Capture:
    def __init__(self, label):
        self.label = label
        self.path = RESULTS / (label + '.pcap')
        self.p = None

    def start(self):
        filt = 'tcp and dst port 443 and src portrange 62000-62020 and (dst host %s or dst host %s)' % (V4, V6)
        self.p = subprocess.Popen(['/usr/sbin/tcpdump', '-n', '-U', '-i', IFACE, '-s', '96', '-w', str(self.path), filt],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
        first = ''
        end = time.monotonic() + 3
        while time.monotonic() < end and 'listening on' not in first and self.p.poll() is None:
            if select.select([self.p.stderr], [], [], 0.2)[0]:
                first += os.read(self.p.stderr.fileno(), 4096).decode('utf-8', errors='replace')
        if self.p.poll() is not None or 'listening on' not in first:
            if self.p.poll() is None:
                self.p.terminate()
            raise RuntimeError('Packet capture did not start: ' + first.strip())
        return self

    def stop(self):
        if self.p is None:
            return {'capture_started': False}
        self.p.send_signal(signal.SIGINT)
        try:
            self.p.communicate(timeout=4)
        except subprocess.TimeoutExpired:
            self.p.kill()
            self.p.communicate()
        r = run(['/usr/sbin/tcpdump', '-n', '-r', str(self.path)])
        lines = [x for x in r['out'].splitlines() if x.strip()]
        self.path.unlink(missing_ok=True)
        return {'capture_started': True, 'read_succeeded': r['code'] == 0,
                'direct_test_packets_observed': len(lines)}


def snapshot():
    return {'at': now(), 'state': status(), 'firewall': counters()}


def connected(state):
    return bool(state and state.get('isGuardActive') and state.get('isVPN')
                and state.get('leakProbePassed') and not state.get('frozenPIDs')
                and not state.get('lastError'))


def wait_connected(limit=45):
    samples = []
    until = time.monotonic() + limit
    while time.monotonic() < until:
        value = snapshot()
        samples.append(value)
        if connected(value['state']):
            return True, samples
        time.sleep(0.5)
    return False, samples


def recovery(delay=25):
    log = open(RESULTS / 'recovery.log', 'a')
    return subprocess.Popen([sys.executable, str(ROOT / 'acceptance.py'), '--recover', str(delay)],
                            start_new_session=True, stdout=log, stderr=log)


def recover_network():
    # Original Wi-Fi and VPN are restored even if the main test is interrupted.
    run(['/usr/sbin/networksetup', '-setairportpower', IFACE, 'on'])
    run(['/usr/sbin/networksetup', '-setairportnetwork', IFACE, ORIGINAL_SSID], 20)
    run(['/usr/sbin/scutil', '--nc', 'start', VPN])


def phase_probe(label, family=socket.AF_INET):
    cap = Capture(label).start()
    try:
        result = probe(family, 62001 if family == socket.AF_INET else 62002)
    finally:
        capture = cap.stop()
    result['capture'] = capture
    result['passed'] = bool(result.get('kernel_block_proved') and capture['read_succeeded']
                            and capture['direct_test_packets_observed'] == 0)
    if result.get('outcome', '').startswith('unavailable'):
        result['passed'] = None
    return result


def continuous_probes(port):
    records = []
    stopped = threading.Event()
    def record():
        while not stopped.is_set():
            records.append(probe(port=port))
            stopped.wait(0.15)
    thread = threading.Thread(target=record, daemon=True)
    thread.start()
    return records, stopped, thread


def boot_id():
    value = run(['/usr/sbin/sysctl', '-n', 'kern.boottime'])['out']
    m = re.search(r'sec\s*=\s*(\d+)', value)
    return int(m.group(1)) if m else None


def prepare_boot():
    ROOT.mkdir(parents=True, exist_ok=True)
    RESULTS.mkdir(exist_ok=True)
    os.chmod(ROOT, 0o755)
    os.chmod(RESULTS, 0o755)
    staged = ROOT / 'acceptance.py'
    if Path(__file__).resolve() != staged:
        shutil.copyfile(__file__, staged)
    os.chown(staged, 0, 0)
    os.chmod(staged, 0o755)
    config = {'baseline_boot': boot_id(), 'owner': OWNER, 'prepared_at': now(), 'vpn': VPN, 'interface': IFACE, 'original_ssid': ORIGINAL_SSID, 'secondary_ssid': SECOND_SSID}
    cfg = ROOT / 'config.json'
    cfg.write_text(json.dumps(config))
    os.chmod(cfg, 0o600)
    data = {'Label': 'com.vainberg.claude-schleuse.acceptance', 'RunAtLoad': True,
            'ProgramArguments': ['/usr/bin/python3', str(staged), '--boot-check'],
            'StandardOutPath': str(ROOT / 'boot.log'), 'StandardErrorPath': str(ROOT / 'boot.err')}
    BOOT_PLIST.write_bytes(plistlib.dumps(data))
    os.chown(BOOT_PLIST, 0, 0)
    os.chmod(BOOT_PLIST, 0o644)
    loaded = run(['/bin/launchctl', 'bootstrap', 'system', str(BOOT_PLIST)])
    return {'prepared': loaded['code'] == 0, 'bootstrap': loaded, 'baseline_boot': config['baseline_boot']}


def boot_check():
    global OWNER
    cfg = json.loads((ROOT / 'config.json').read_text())
    OWNER = cfg['owner']
    boot = boot_id()
    if not boot or boot == cfg['baseline_boot']:
        save('boot-status', {'status': 'armed_waiting_for_real_reboot', 'at': now()})
        return
    result = {'started_at': now(), 'boot': boot, 'observations': [], 'passed': False,
              'scope': 'restoration after service start; no guarantee before launchd or before first observation'}
    until = time.monotonic() + 180
    while time.monotonic() < until:
        pf = counters()
        # Never wake the helper via its socket before its automatic start is proven.
        marker = next((p for p in [Path('/var/run/claude-schleuse.managed.pid'), Path('/var/run/claude-schleuse.pid')] if p.exists()), Path('/var/run/claude-schleuse.managed.pid'))
        pid = marker.read_text().strip() if marker.exists() else ''
        process = run(['/bin/ps', '-p', pid, '-o', 'comm='])['out'] if pid.isdigit() else ''
        alive = process in ['/Library/PrivilegedHelperTools/com.vainberg.claude-schleuse.guard', '/Applications/Claude Schleuse.app/Contents/MacOS/claude-schleuse-daemon', '/Library/Application Support/Claude Schleuse/claude-schleuse-daemon']
        item = {'at': now(), 'uptime_seconds': round(time.time() - boot, 3),
                'helper_started_without_ipc': alive, 'firewall': pf}
        result['observations'].append(item)
        if alive and pf['rule_lines'] > 0 and pf['block_packets'] is not None:
            result['restored_at_uptime_seconds'] = item['uptime_seconds']
            result['state'] = status()
            result['ipv4'] = phase_probe('boot-ipv4')
            result['passed'] = result['ipv4']['passed'] is True and bool(result['state'] and result['state'].get('isGuardActive'))
            break
        save('boot-result', result)
        time.sleep(1)
    result['finished_at'] = now()
    save('boot-result', result)
    save('boot-status', {'status': 'finished', 'passed': result['passed'], 'at': now()})
    BOOT_PLIST.unlink(missing_ok=True)


def suite(with_sleep):
    ROOT.mkdir(parents=True, exist_ok=True)
    RESULTS.mkdir(exist_ok=True)
    os.chmod(ROOT, 0o755)
    os.chmod(RESULTS, 0o755)
    report = {'started_at': now(), 'checks': {}, 'phase': 'baseline'}
    def checkpoint(phase):
        report['phase'] = phase
        report['updated_at'] = now()
        save('runtime', report)
        print(phase, flush=True)
    checkpoint('baseline')
    report['checks']['boot_recorder'] = prepare_boot()
    report['baseline'] = snapshot()
    if not connected(report['baseline']['state']):
        raise RuntimeError('Guard and VPN must be active before the test')
    apps = report['baseline']['state'].get('protectedProcesses', [])
    gui_pids = [x['pid'] for x in apps if run(['/bin/ps', '-p', str(x['pid']), '-o', 'comm='])['out'] == '/Applications/Claude.app/Contents/MacOS/Claude']
    report['claude_main_pids'] = gui_pids
    if not gui_pids:
        raise RuntimeError('Open the actual Claude Desktop app before testing process freeze')
    report['checks']['ipv4_baseline'] = phase_probe('baseline-ipv4')
    report['checks']['ipv6_initial'] = phase_probe('baseline-ipv6', socket.AF_INET6)

    checkpoint('vpn_disconnect')
    watchdog = recovery(25)
    cap = Capture('vpn-drop').start()
    try:
        stopped = run(['/usr/sbin/scutil', '--nc', 'stop', VPN])
        samples = []
        for i in range(12):
            samples.append({'snapshot': snapshot(), 'probe': probe(port=62003)})
            time.sleep(0.3)
        capture = cap.stop()
        cap = None
        disconnected = [s for s in samples if s['snapshot']['state'] and not s['snapshot']['state'].get('isVPN')]
        frozen = any(set(gui_pids).intersection(s['snapshot']['state'].get('frozenPIDs', [])) for s in disconnected)
        blocked = bool(disconnected) and all(s['probe'].get('kernel_block_proved') for s in disconnected)
        report['checks']['vpn_disconnect'] = {'stop': stopped, 'samples': samples, 'capture': capture,
            'observed_real_drop': bool(disconnected), 'real_claude_frozen': frozen,
            'passed': blocked and frozen and capture['direct_test_packets_observed'] == 0}
    finally:
        if cap:
            cap.stop()
        run(['/usr/sbin/scutil', '--nc', 'start', VPN])
        ok, samples = wait_connected()
        report['checks']['vpn_reconnect'] = {'passed': ok, 'samples': samples}
        if ok:
            watchdog.terminate()
        else:
            raise RuntimeError('VPN recovery failed; independent recovery process remains armed')

    checkpoint('network_handover_secondary')
    watchdog = recovery(180)
    cap = Capture('network-handover').start()
    probes, stop_probes, probe_thread = continuous_probes(62004)
    try:
        switched = run(['/usr/sbin/networksetup', '-setairportnetwork', IFACE, SECOND_SSID], 25)
        time.sleep(6)
        ok, samples = wait_connected(35)
        stop_probes.set()
        probe_thread.join(4)
        report['checks']['network_handover'] = {'probes_during_switch': probes, 'vpn_recovered': ok, 'switch': switched, 'destination_ssid': SECOND_SSID,
            'samples': samples, 'probe': probe(port=62004), 'ipv6_sources': ipv6_sources(),
            'dhcp_router': run(['/usr/sbin/ipconfig', 'getoption', IFACE, 'router'])['out'],
            'passed': None, 'note': 'SSID must be confirmed in native Wi-Fi UI; command success alone is not proof'}
        ipv6_until = time.monotonic() + 8
        while not ipv6_sources() and time.monotonic() < ipv6_until:
            time.sleep(1)
        report['checks']['ipv6_secondary'] = phase_probe('secondary-ipv6', socket.AF_INET6)
        report['checks']['network_handover']['capture'] = cap.stop()
        cap = None
        checkpoint('secondary_connected_confirm_ssid')
        # Pause for the agent/user to observe the native Wi-Fi page and record the real SSID.
        request = ROOT / 'flags' / 'return-to-original'
        end = time.monotonic() + (90 if ok else 0)
        while time.monotonic() < end and not request.exists():
            time.sleep(1)
        request.unlink(missing_ok=True)
    finally:
        stop_probes.set()
        probe_thread.join(4)
        if cap:
            cap.stop()
        restored = run(['/usr/sbin/networksetup', '-setairportnetwork', IFACE, ORIGINAL_SSID], 25)
        run(['/usr/sbin/scutil', '--nc', 'start', VPN])
        ok, samples = wait_connected()
        report['checks']['network_return'] = {'restore': restored, 'passed': ok, 'samples': samples}
        if ok:
            watchdog.terminate()
        else:
            raise RuntimeError('Original network recovery failed; recovery remains armed')

    if with_sleep:
        checkpoint('sleep_prepare')
        wake = dt.datetime.fromtimestamp(time.time() + 45).strftime('%m/%d/%y %H:%M:%S')
        owner = 'ClaudeSchleuseAcceptance'
        scheduled = run(['/usr/bin/pmset', 'schedule', 'wakeorpoweron', wake, owner])
        result = {'scheduled_wake': scheduled, 'before': snapshot(), 'passed': None}
        if scheduled['code'] == 0:
            start = time.time()
            sleep_cap = Capture('sleep-wake').start()
            sleep_probes, stop_sleep_probes, sleep_probe_thread = continuous_probes(62005)
            checkpoint('sleep_now_wake_scheduled_45s')
            result['sleep_command'] = run(['/usr/bin/pmset', 'sleepnow'])
            time.sleep(4)
            # This loop resumes after actual sleep; the wake event is separately scheduled.
            while time.time() - start < 48:
                time.sleep(1)
            result['elapsed_seconds'] = round(time.time() - start, 2)
            run(['/usr/sbin/scutil', '--nc', 'start', VPN])
            ok, samples = wait_connected()
            stop_sleep_probes.set()
            sleep_probe_thread.join(4)
            result['capture_during_sleep_wake'] = sleep_cap.stop()
            result['probes_during_sleep_wake'] = sleep_probes
            result['after_samples'] = samples
            result['post_wake_ipv4'] = phase_probe('post-sleep-ipv4')
            logs = run(['/usr/bin/pmset', '-g', 'log'], 20)['out'].splitlines()
            evidence = []
            for line in logs:
                if not re.search(r'\b(Sleep|Wake)\b', line):
                    continue
                try:
                    event_time = dt.datetime.strptime(line[:19], '%Y-%m-%d %H:%M:%S').timestamp()
                except ValueError:
                    continue
                if event_time >= start - 1:
                    evidence.append(line)
            result['sleep_wake_evidence'] = evidence[-12:]
            has_sleep = any(re.search(r'\bSleep\b', x) for x in evidence)
            has_wake = any(re.search(r'\bWake\b', x) for x in evidence)
            result['passed'] = bool(ok and result['post_wake_ipv4']['passed'] and has_sleep and has_wake and result['capture_during_sleep_wake']['direct_test_packets_observed'] == 0)
            run(['/usr/bin/pmset', 'schedule', 'cancel', 'wakeorpoweron', wake, owner])
        report['checks']['sleep_wake'] = result
    checkpoint('final_check')
    report['final'] = snapshot()
    report['finished_at'] = now()
    checkpoint('finished_awaiting_real_reboot')


def observe_network(duration=900):
    ROOT.mkdir(parents=True, exist_ok=True)
    RESULTS.mkdir(exist_ok=True)
    os.chmod(ROOT, 0o755)
    os.chmod(RESULTS, 0o755)
    flags = ROOT / 'flags'
    flags.mkdir(parents=True, exist_ok=True)
    finish = flags / 'finish-observer'
    sleep_flag = flags / 'start-sleep'
    finish.unlink(missing_ok=True)
    sleep_flag.unlink(missing_ok=True)
    report = {'started_at': now(), 'phase': 'observing_manual_network_switch', 'samples': [], 'ipv6_probes': [], 'duration_seconds': duration, 'kernel_sleep_before': run(['/usr/sbin/sysctl', 'kern.sleeptime', 'kern.waketime'])}
    cap = Capture('manual-network-and-sleep').start()
    print('Наблюдатель запущен. Оставьте Terminal открытым. Для завершения нажмите Ctrl+C.', flush=True)
    start = time.monotonic()
    slept = False
    try:
        while time.monotonic() - start < duration and not finish.exists():
            item = snapshot()
            item['physical_ipv4'] = run(['/usr/sbin/ipconfig', 'getifaddr', IFACE])['out']
            item['dhcp_router'] = run(['/usr/sbin/ipconfig', 'getoption', IFACE, 'router'])['out']
            item['probe'] = probe(port=62006)
            item['ipv6_sources'] = ipv6_sources()
            report['samples'].append(item)
            if item['ipv6_sources'] and not report['ipv6_probes']:
                report['ipv6_probes'].append(probe(socket.AF_INET6, 62007))
            if sleep_flag.exists() and not slept:
                sleep_flag.unlink(missing_ok=True)
                slept = True
                wake = dt.datetime.fromtimestamp(time.time() + 50).strftime('%m/%d/%y %H:%M:%S')
                owner = 'ClaudeSchleuseAcceptance'
                sleep_record = {'scheduled_wake': run(['/usr/bin/pmset', 'schedule', 'wakeorpoweron', wake, owner]), 'started_at': now()}
                report['sleep'] = sleep_record
                report['phase'] = 'sleep_now_do_not_touch_keyboard_55s'
                save('manual-observer', report)
                if sleep_record['scheduled_wake']['code'] == 0:
                    sleep_start = time.time()
                    records, stop_thread, thread = continuous_probes(62008)
                    try:
                        sleep_record['command'] = run(['/usr/bin/pmset', 'sleepnow'])
                        while time.time() - sleep_start < 56:
                            time.sleep(1)
                    finally:
                        stop_thread.set()
                        thread.join(4)
                    times = [dt.datetime.fromisoformat(x['at']).timestamp() for x in records]
                    sleep_record['maximum_probe_gap_seconds'] = max([b-a for a,b in zip(times,times[1:])] or [0])
                    sleep_record['probes'] = records
                    sleep_record['after'] = snapshot()
                    run(['/usr/bin/pmset', 'schedule', 'cancel', 'wakeorpoweron', wake, owner])
                report['phase'] = 'observing_after_sleep'
            save('manual-observer', report)
            time.sleep(0.35)
    except KeyboardInterrupt:
        report['stop_reason'] = 'interrupted_by_user'
    finally:
        report['capture'] = cap.stop()
        report['kernel_sleep_after'] = run(['/usr/sbin/sysctl', 'kern.sleeptime', 'kern.waketime'])
        report['finished_at'] = now()
        report['phase'] = 'finished'
        report['final'] = snapshot()
        save('manual-observer', report)
        finish.unlink(missing_ok=True)


def main():
    global VPN, IFACE, ORIGINAL_SSID, SECOND_SSID, OWNER
    p = argparse.ArgumentParser(description="Opt-in acceptance tests. --run changes networks; --observe-network only records until a sleep flag is explicitly created.")
    p.add_argument('--vpn-id', default='')
    p.add_argument('--interface', default='en0')
    p.add_argument('--original-ssid', default='')
    p.add_argument('--secondary-ssid', default='')
    p.add_argument('--owner-uid', type=int)
    p.add_argument('--allow-disruption', action='store_true', help='Required for --run / --sleep: permits network changes and optional sleep')
    p.add_argument('--run', action='store_true')
    p.add_argument('--sleep', action='store_true')
    p.add_argument('--recover', type=int)
    p.add_argument('--boot-check', action='store_true')
    p.add_argument('--observe-network', action='store_true')
    p.add_argument('--duration', type=int, default=900, choices=range(60, 7201), metavar='60..7200')
    args = p.parse_args()
    VPN, IFACE = args.vpn_id, args.interface
    ORIGINAL_SSID, SECOND_SSID = args.original_ssid, args.secondary_ssid
    if not re.fullmatch(r'[A-Za-z][A-Za-z0-9]*', IFACE): p.error('Invalid interface')
    if (args.run or args.sleep) and not args.allow_disruption: p.error('--allow-disruption is required')
    if args.run and not all([VPN, ORIGINAL_SSID, SECOND_SSID]): p.error('--run requires --vpn-id, --original-ssid and --secondary-ssid')
    cfg = None
    if args.recover is not None or args.boot_check:
        cfg = json.loads((ROOT / 'config.json').read_text())
        VPN, IFACE = cfg.get('vpn', ''), cfg.get('interface', 'en0')
        ORIGINAL_SSID, SECOND_SSID = cfg.get('original_ssid', ''), cfg.get('secondary_ssid', '')
    OWNER = args.owner_uid if args.owner_uid is not None else int(cfg['owner'] if cfg is not None else os.environ.get('SUDO_UID') or os.stat('/dev/console').st_uid)
    if OWNER < 501: p.error('A logged-in user or explicit --owner-uid is required')
    if os.geteuid() != 0:
        raise SystemExit('This packet-capture test requires administrator privileges.')
    os.umask(0o077)
    if args.recover is not None:
        time.sleep(args.recover)
        recover_network()
    elif args.boot_check:
        boot_check()
    elif args.observe_network:
        observe_network(args.duration)
    elif args.run:
        try:
            suite(args.sleep)
        except Exception as e:
            save('error', {'at': now(), 'error': str(e)})
            recover_network()
            raise
    else:
        p.error('Select --run or --boot-check')

if __name__ == '__main__':
    main()
