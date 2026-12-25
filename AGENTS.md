# ZHelper

ZHelper targets the ASUS ROG Flow Z13 (GZ302) on Omarchy.

- `plugin/zhelper.panel/` contains the Quickshell panel, English strings and user-side helpers. Keep display text in `i18n/en.json` and render external values as plain text.
- `bin/zhelper` owns privileged hardware writes and saved power settings. Keep `status` read-only. Validate inputs in the helper and keep the polkit actions in `system/` limited to panel controls.
- `bin/zhelper-display`, `bin/zhelper-audio` and `bin/zhelper-speaker-route` run in the desktop session. Keep user configuration out of the root installer.
- `audio/presets.json` supplies the speaker filters. Regenerate each changed preset with `python3 -I audio/build_tuning.py audio/presets.json NAME audio/tunings/NAME`. Keep vendor files and machine snapshots outside the checkout.

## Checks

Run from the repository root as a regular user. The tests use Bash, jq, Python 3.11+ and Bubblewrap. The check script also runs ShellCheck when available.

```bash
bash tests/check.sh
omarchy plugin validate plugin/zhelper.panel
```

Use disposable hardware trees and mock system commands for tests. Installation, firmware writes, service changes and boot configuration changes require a designated test system. Use `tests/installed-settings.py` only for read-only comparisons on an installed Z13.
