# Contributing

Use Swift 6+ on macOS. Run `bash scripts/test.sh --disable-sandbox`, `python3 -m unittest discover -s Tests/Packaging -v`, and `python3 scripts/check-public-source.py` before submitting a change. The publication checker reads only tracked files; stage new files first.

Keep the runtime free of third-party package dependencies. Custom in-app icons are SVG; the macOS application icon is ICNS. Both Russian and English interface strings must be maintained. Keep status based on helper/kernel evidence, and leave IP allowlist enforcement off until configured.

Never commit API credentials, account-specific gateway settings, local network names, personal home paths, test logs, captures or generated app bundles. Do not run `scripts/acceptance.py --run` on someone else's workstation: it changes network connections and explicitly requires `--allow-disruption` plus local parameters. Root installation/uninstallation and reboot/sleep tests require a dedicated disposable Mac or VM.

Preserve MIT attribution. In pull requests describe the problem, the resulting behavior, relevant validation and anything not verified.
