#!/usr/bin/env python3
"""Check the tracked publication set without reading ignored/private files."""
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN = {'.secrets', 'work', 'outputs', '.build', '.swiftpm', '__pycache__'}
PATTERNS = {
    'possible credential': re.compile(r'(?:sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----)'),
    'personal home path': re.compile(r'/Users/(?!me(?:/|\b)|example(?:/|\b)|you(?:/|\b)|tester(?:/|\b))[A-Za-z0-9_.-]+/'),
}

def main():
    result = subprocess.run(['git', 'ls-files', '-z'], cwd=ROOT, capture_output=True, check=True)
    files = [name for name in result.stdout.decode().split('\0') if name]
    if not files:
        raise SystemExit('No tracked files to inspect. Stage the intended public files first.')
    errors = []
    for name in files:
        p = Path(name)
        if FORBIDDEN.intersection(p.parts) or (p.name.startswith('.env') and p.name != '.env.example') or name == 'config/polza-setup.json' or p.suffix in {'.pcap', '.log', '.zip'}:
            errors.append(f'{name}: private/generated path')
            continue
        path = ROOT / p
        if path.is_symlink():
            errors.append(f'{name}: symlink not allowed in publication set')
            continue
        try:
            content = path.read_text()
        except UnicodeError:
            continue
        for line_number, line in enumerate(content.splitlines(), 1):
            for reason, pattern in PATTERNS.items():
                if pattern.search(line):
                    errors.append(f'{name}:{line_number}: {reason}')
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print(f'Public source check passed: {len(files)} tracked files. Ignored/private data was not read.')
    return 0

if __name__ == '__main__':
    raise SystemExit(main())
