#!/bin/bash
# Run from an Omarchy terminal. Only the system installation needs sudo.
set -euo pipefail
cd -- "$(dirname -- "$0")"

die() { echo "ZHelper: $*" >&2; exit 1; }

(( $# <= 1 )) || die "usage: ./install.sh [--power-only]"
case ${1:-} in
  --help|-h) echo "usage: ./install.sh [--power-only]"; exit ;;
  ""|--power-only) ;;
  *) die "usage: ./install.sh [--power-only]" ;;
esac

grep -q GZ302 /sys/class/dmi/id/product_name || die "requires an ASUS ROG Flow Z13 (GZ302)"

install_panel() {
  local plugins="$HOME/.config/omarchy/plugins"
  local target="$plugins/zhelper.panel"
  omarchy plugin validate plugin/zhelper.panel
  omarchy plugin list --json | jq -e 'type == "array"' >/dev/null ||
    die "run the installer in an Omarchy desktop session"
  if [[ -L $target || -e $target ]]; then
    if [[ -L $target || ! -d $target ]] || ! diff -qr --no-dereference plugin/zhelper.panel "$target" >/dev/null; then
      die "existing panel differs. Back up and remove $target before reinstalling."
    fi
  fi

  sudo -- "$PWD/install.sh"
  systemctl --user daemon-reload
  if [[ ! -d $target ]]; then
    mkdir -p "$plugins"
    stage=$(mktemp -d "$plugins/.zhelper.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    cp -R plugin/zhelper.panel/. "$stage/"
    mv -T -- "$stage" "$target"
    trap - EXIT
  fi

  omarchy-shell shell rescanPlugins >/dev/null
  for _ in {1..40}; do
    if omarchy plugin list --json | jq -e 'any(.[]; .id == "zhelper.panel")' >/dev/null; then
      omarchy plugin enable zhelper.panel
      return
    fi
    sleep 0.1
  done
  die "panel installed but not discovered. Run 'omarchy plugin enable zhelper.panel' after login."
}

if (( EUID != 0 )); then
  if [[ ${1:-} == --power-only ]]; then
    exec sudo -- "$PWD/install.sh" --power-only
  fi
  install_panel
  exit
fi

# Check the interfaces used on the first apply before installing any files.
for attr in ppt_pl1_spl ppt_pl2_sppt ppt_pl3_fppt; do
  [[ -w /sys/class/firmware-attributes/asus-armoury/attributes/$attr/current_value ]] ||
    die "missing asus-armoury power control: $attr"
done
busctl --json=short get-property net.hadess.PowerProfiles /net/hadess/PowerProfiles \
  net.hadess.PowerProfiles ActiveProfile | jq -e '.data == "power-saver" or .data == "balanced" or .data == "performance"' >/dev/null ||
  die "power-profiles-daemon is unavailable"

install_power() {
  install -Dm755 bin/zhelper /usr/local/bin/zhelper
  install -Dm644 system/zhelper.service /etc/systemd/system/zhelper.service
  systemctl daemon-reload
  systemctl reenable zhelper.service
  systemctl restart zhelper.service
  /usr/local/bin/zhelper apply
}

if [[ ${1:-} == --power-only ]]; then
  install_power
  exit
fi

echo "Installing rotation and speaker tuning dependencies"
pacman -S --needed iio-sensor-proxy lsp-plugins-lv2

echo "Installing ZHelper"
for helper in zhelper-display zhelper-speaker-route zhelper-audio; do
  install -Dm755 "bin/$helper" "/usr/local/bin/$helper"
done

install -Dm644 audio/presets.json /usr/local/share/zhelper/audio/presets.json
for preset in dynamic movie music game voice; do
  install -Dm644 "audio/tunings/$preset/filter-chain.conf" "/usr/local/share/zhelper/audio/$preset.conf"
done

install -Dm644 system/org.omarchy.zhelper.policy /usr/share/polkit-1/actions/org.omarchy.zhelper.policy
install -Dm644 system/zhelper-apply.service /etc/systemd/system/zhelper-apply.service
install -Dm644 system/zhelper-rotate.service /etc/systemd/user/zhelper-rotate.service
install -Dm644 system/99-zhelper.rules /etc/udev/rules.d/99-zhelper.rules
install -Dm755 system/zhelper.sleep /usr/lib/systemd/system-sleep/zhelper

udevadm control --reload
udevadm trigger --subsystem-match=input --action=change || true
install_power
/usr/local/bin/zhelper status | jq -c '{mode, profile, ppt: [.armoury.ppt_pl1_spl.value, .armoury.ppt_pl2_sppt.value, .armoury.ppt_pl3_fppt.value]}'
