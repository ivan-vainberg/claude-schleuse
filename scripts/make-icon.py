from pathlib import Path
import subprocess

base = Path(__file__).resolve().parent.parent
source = base / 'assets' / 'app-icon.png'
assert source.is_file(), 'Missing selected icon asset'
iconset = base / 'work' / 'AppIcon.iconset'
iconset.mkdir(parents=True, exist_ok=True)
for size in (16, 32, 128, 256, 512):
    for factor in (1, 2):
        suffix = '@2x' if factor == 2 else ''
        output = iconset / f'icon_{size}x{size}{suffix}.png'
        subprocess.run(['/usr/bin/sips', '-z', str(size*factor), str(size*factor), str(source), '--out', str(output)], check=True, stdout=subprocess.DEVNULL)
subprocess.run(['/usr/bin/iconutil', '-c', 'icns', str(iconset), '-o', str(base / 'assets' / 'AppIcon.icns')], check=True)
