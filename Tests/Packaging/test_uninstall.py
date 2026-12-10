"""Exercise the real shell control flow against a disposable filesystem/command boundary."""
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

PROJECT = Path(__file__).resolve().parents[2]
LABEL = 'com.vainberg.claude-schleuse.network-guard'
OLD_LABEL = 'com.vainberg.claude-schleuse.guard'


class UninstallTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.fs = self.root / 'fs'
        self.fs.mkdir()
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.home = self.fs / 'Home/tester'
        self.support = self.fs / 'Library/Application Support/Claude Schleuse'
        self.helper = self.fs / 'Library/PrivilegedHelperTools' / OLD_LABEL
        self.cli = self.fs / 'usr/local/bin/claude-schleuse'
        self.login = self.home / 'Library/LaunchAgents/com.vainberg.claude-schleuse.login.plist'
        self.settings = self.support / 'config.json'
        self.management_policy = self.support / 'management-client.json'
        self.document = self.home / 'Documents/completed-project.txt'
        self.secret = self.home / '.secrets/gateway.env'
        for p in [self.helper, self.login, self.settings, self.management_policy, self.document, self.secret]:
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text('preserve unless explicitly this product runtime')
        self.cli.parent.mkdir(parents=True)
        self.cli.write_text('#!/bin/bash\nprintf "%s\\n" "$1" >> "$FAKE_LOG"\nif [[ "$1" == disable && "${FAIL_CLI:-0}" == 1 ]]; then exit 1; fi\n')
        self.cli.chmod(0o755)
        self.digest = self.support / 'control.sha256'
        self.digest.write_text(hashlib.sha256(self.cli.read_bytes()).hexdigest() + '\n')
        self.jobs = self.root / 'jobs.json'
        self.jobs.write_text(json.dumps(['system/' + x for x in [LABEL, OLD_LABEL, 'com.vainberg.claude-schleuse', 'com.vainberg.claude-schleuse.acceptance']] + ['gui/1001/com.vainberg.claude-schleuse.login']))
        self.plist = self.fs / 'Library/LaunchDaemons' / (LABEL + '.plist')
        self.plist.parent.mkdir(parents=True)
        self.plist.write_text('fixture')
        self.log = self.root / 'log'
        stub = self.bin / 'stub'
        stub.write_text('''#!/usr/bin/env python3
import json,os,sys,shutil
from pathlib import Path
name=Path(sys.argv[0]).name;a=sys.argv[1:];root=Path(os.environ['FAKE_FS'])
with open(os.environ['FAKE_LOG'],'a') as log:log.write(name+' '+repr(a)+'\\n')
if name=='id':print('1001' if len(a)>1 else '0')
elif name=='ps':
 if os.environ.get('FAKE_GUI')=='1':print('/Applications/Claude Schleuse.app/Contents/MacOS/ClaudeSchleuse')
elif name=='stat':
 if a[1]=='%u':print(0)
 elif a[1]=='%Su':print('tester')
 else:
  p=Path(a[-1]);print(format(p.stat().st_mode & 0o777,'o') if p.is_relative_to(root) else '755')
elif name=='dscacheutil':print('dir: '+os.environ['FAKE_HOME'])
elif name=='launchctl':
 p=Path(os.environ['FAKE_JOBS']);jobs=json.loads(p.read_text());target=a[-1]
 if a[0]=='print':sys.exit(0 if target in jobs else 1)
 if a[0]=='bootout':
  if os.environ.get('FAIL_BOOTOUT')=='1':sys.exit(5)
  jobs=[j for j in jobs if j!=target];p.write_text(json.dumps(jobs))
elif name=='rm':
 for name in a:
  if name.startswith('-'):continue
  p=Path(name)
  if not p.is_relative_to(root):raise RuntimeError('Test boundary escape: '+name)
  if p.is_dir():shutil.rmtree(p)
  else:p.unlink(missing_ok=True)
''')
        stub.chmod(0o755)
        source = (PROJECT / 'scripts/uninstall-helper.sh').read_text()
        for command in ['id', 'ps', 'stat', 'dscacheutil', 'launchctl', 'rm']:
            p = self.bin / command
            p.symlink_to(stub)
            prefix = '/bin/' if command in ['ps', 'launchctl', 'rm'] else '/usr/bin/'
            source = source.replace(prefix + command, str(p))
        for prefix in ['/Library/', '/usr/local/', '/var/run/', '/Applications/']:
            source = source.replace(prefix, str(self.fs) + prefix)
        source = source.replace('$USER_HOME' + str(self.fs) + '/Library/', '$USER_HOME/Library/')
        self.script = self.root / 'uninstall.sh'
        self.script.write_text(source)
        self.env = dict(os.environ, FAKE_FS=str(self.fs), FAKE_LOG=str(self.log), FAKE_JOBS=str(self.jobs), FAKE_HOME=str(self.home), SUDO_USER='tester')

    def tearDown(self):
        self.temp.cleanup()

    def run_uninstall(self, *args, **env):
        return subprocess.run(['/bin/bash', str(self.script), *args], env=dict(self.env, **env), capture_output=True, text=True)

    def test_dry_run_executes_no_commands(self):
        r = self.run_uninstall('--dry-run')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(self.log.exists())
        self.assertTrue(self.helper.exists())

    def test_removes_current_and_old_jobs_but_keeps_documents_secrets_settings(self):
        r = self.run_uninstall()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(self.jobs.read_text()), [])
        for p in [self.helper, self.cli, self.login, self.plist, self.management_policy]:self.assertFalse(p.exists(), str(p))
        for p in [self.document, self.secret, self.settings]:self.assertTrue(p.exists(), str(p))
        log = self.log.read_text()
        self.assertLess(log.index('disable\n'), log.index('resume\n'))
        self.assertFalse(list(self.support.glob('uninstall.*')))

    def test_failed_firewall_teardown_keeps_service_and_recovery_files(self):
        r = self.run_uninstall(FAIL_CLI='1')
        self.assertEqual(r.returncode, 4, r.stderr)
        self.assertTrue(self.helper.exists())
        self.assertTrue(self.cli.exists())
        self.assertTrue(self.plist.exists())
        self.assertTrue(self.management_policy.exists())
        self.assertIn('system/' + LABEL, json.loads(self.jobs.read_text()))

    def test_failed_bootout_keeps_executable(self):
        r = self.run_uninstall(FAIL_BOOTOUT='1')
        self.assertEqual(r.returncode, 5, r.stderr)
        self.assertTrue(self.helper.exists())
        self.assertTrue(self.cli.exists())
        self.assertTrue(self.management_policy.exists())

    def test_modified_control_binary_never_executes(self):
        self.cli.write_text(self.cli.read_text() + '\n# unexpected change\n')
        r = self.run_uninstall()
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertNotIn('disable\n', self.log.read_text())
        self.assertTrue(self.helper.exists())

    def test_running_gui_refuses_uninstall(self):
        r = self.run_uninstall(FAKE_GUI='1')
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertTrue(self.helper.exists())

    def test_explicit_purge_only_removes_root_settings(self):
        r = self.run_uninstall('--purge-settings')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(self.settings.exists())
        self.assertTrue(self.document.exists())
        self.assertTrue(self.secret.exists())

    def test_legacy_root_owned_cli_supported_without_digest(self):
        self.digest.unlink()
        r = self.run_uninstall()
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_untrusted_legacy_cli_refuses_root_execution(self):
        self.digest.unlink()
        self.cli.parent.chmod(0o777)
        r = self.run_uninstall()
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertTrue(self.helper.exists())
        self.assertNotIn('disable\n', self.log.read_text())

    def test_second_uninstall_is_idempotent(self):
        self.assertEqual(self.run_uninstall().returncode, 0)
        r = self.run_uninstall()
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_boot_observer_uses_saved_owner_before_user_login(self):
        spec = importlib.util.spec_from_file_location('acceptance_fixture', PROJECT/'scripts/acceptance.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.ROOT = self.root/'acceptance'
        module.ROOT.mkdir()
        (module.ROOT/'config.json').write_text(json.dumps({'owner':1001,'vpn':'','interface':'en0'}))
        real_stat = os.stat
        def guard_console(path, *args, **kwargs):
            if str(path) == '/dev/console': raise AssertionError('No console owner lookup before login')
            return real_stat(path, *args, **kwargs)
        with patch.object(sys,'argv',['acceptance.py','--boot-check']), patch.object(module.os,'geteuid',return_value=0), patch.object(module.os,'stat',side_effect=guard_console), patch.object(module.os,'umask'), patch.object(module,'boot_check') as check:
            module.main()
        check.assert_called_once()
        self.assertEqual(module.OWNER,1001)

    def test_network_suite_requires_explicit_opt_in(self):
        r = subprocess.run([sys.executable, str(PROJECT/'scripts/acceptance.py'), '--run'], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        self.assertIn('--allow-disruption is required', r.stderr)


if __name__ == '__main__':
    unittest.main()
