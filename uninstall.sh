#!/bin/bash
# Remove the session components before removing the system helpers.
set -euo pipefail
cd -- "$(dirname -- "$0")"

if (( $# )); then
  echo "usage: ./uninstall.sh"
  [[ $# == 1 && ( $1 == --help || $1 == -h ) ]] && exit 0
  exit 1
fi

if (( EUID != 0 )); then
  target="$HOME/.config/omarchy/plugins/zhelper.panel"
  if [[ -e $target || -L $target ]]; then
    omarchy plugin remove zhelper.panel
  fi
  if [[ -f /etc/systemd/user/zhelper-rotate.service ]]; then
    systemctl --user disable --now zhelper-rotate.service
  fi
  if [[ -x /usr/local/bin/zhelper-audio ]]; then
    /usr/local/bin/zhelper-audio off
  fi
  sudo -- "$PWD/uninstall.sh"
  systemctl --user daemon-reload
  exit
fi

if [[ -f /etc/limine-entry-tool.d/zhelper-gtt.conf ]]; then
  /usr/local/bin/zhelper gtt default
fi
if [[ -f /etc/systemd/system/zhelper.service ]]; then
  systemctl disable --now zhelper.service
fi
if [[ -f /etc/systemd/system/zhelper-apply.service ]]; then
  systemctl stop zhelper-apply.service
fi

# Release runtime overrides on the Z13. Persistent firmware choices stay set.
if [[ -x /usr/local/bin/zhelper ]] && grep -q GZ302 /sys/class/dmi/id/product_name; then
  for hw in /sys/class/hwmon/hwmon*; do
    [[ -r $hw/name && $(<"$hw/name") == asus_custom_fan_curve ]] || continue
    for f in "$hw"/pwm{1,2}_enable; do
      if [[ -w $f && $(<"$f") == 1 ]]; then echo 3 >"$f"; fi
    done
  done
  for policy in /sys/devices/system/cpu/cpufreq/policy*; do
    if [[ -w $policy/boost ]]; then echo 1 >"$policy/boost"; fi
    if [[ -w $policy/scaling_max_freq && -r $policy/cpuinfo_max_freq ]]; then
      cat "$policy/cpuinfo_max_freq" >"$policy/scaling_max_freq"
    fi
  done
  for dev in /sys/class/drm/card[0-9]*/device; do
    [[ -f $dev/mem_info_vram_total ]] || continue
    if [[ -w $dev/power_dpm_force_performance_level ]]; then
      echo auto >"$dev/power_dpm_force_performance_level"
    fi
    break
  done
fi

rm -f /usr/local/bin/zhelper /usr/local/bin/zhelper-display /usr/local/bin/zhelper-speaker-route /usr/local/bin/zhelper-audio \
  /usr/share/polkit-1/actions/org.omarchy.zhelper.policy \
  /etc/systemd/system/zhelper.service /etc/systemd/system/zhelper-apply.service \
  /etc/systemd/user/zhelper-rotate.service /etc/udev/rules.d/99-zhelper.rules \
  /usr/lib/systemd/system-sleep/zhelper \
  /usr/local/share/zhelper/audio/{presets.json,dynamic.conf,movie.conf,music.conf,game.conf,voice.conf}
rmdir --ignore-fail-on-non-empty /usr/local/share/zhelper/{audio,} 2>/dev/null || true
systemctl daemon-reload
udevadm control --reload
echo "ZHelper removed. Packages and saved preferences were kept."
