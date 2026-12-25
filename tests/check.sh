#!/bin/bash
# Local checks use mock system commands. Never install on the host as a test.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
(( EUID != 0 )) || { echo "Run the checks as a regular user" >&2; exit 1; }

scripts=(install.sh uninstall.sh bin/* plugin/zhelper.panel/power-profile tests/*.sh)
for script in "${scripts[@]}"; do bash -n "$script"; done
sh -n system/zhelper.sleep
if command -v shellcheck >/dev/null; then
  shellcheck "${scripts[@]}" system/zhelper.sleep
fi

python3 -B -m unittest discover -s tests -v

log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
for suite in tests/{install,audio-display,power-modes}.sh; do
  if ! bash "$suite" >"$log" 2>&1; then
    cat "$log" >&2
    echo "$suite failed" >&2
    exit 1
  fi
  tail -n 1 "$log"
done
