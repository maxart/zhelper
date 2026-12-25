#!/bin/bash
# Exercise both sides of the installer with a disposable root and no host services.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
(( EUID != 0 )) || { echo "Run the install test as a regular user" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work"/{bin,home,etc,sys,local,systemd,polkit}

# Only the nested namespace sees uid 0. No test command can use host sudo.
cat > "$work/bin/sudo" <<'MOCK'
#!/bin/bash
echo sudo >>/work/calls
exec bwrap --unshare-user --uid 0 --gid 0 --die-with-parent --bind / / --dev /dev "$@"
MOCK
cat > "$work/bin/omarchy" <<'MOCK'
#!/bin/bash
set -eu
panel="$HOME/.config/omarchy/plugins/zhelper.panel"
case "$*" in
  "plugin validate plugin/zhelper.panel") jq -e '.id == "zhelper.panel"' "$3/manifest.json" >/dev/null ;;
  "plugin list --json")
    if [[ -f /work/rescanned ]]; then echo '[{"id":"zhelper.panel"}]'; else echo '[]'; fi ;;
  "plugin enable zhelper.panel") test -x "$panel/gpu-memory"; touch /work/enabled ;;
  "plugin remove zhelper.panel") mv "$panel" /work/removed; rm -f /work/enabled ;;
  *) exit 1 ;;
esac
MOCK
cat > "$work/bin/omarchy-shell" <<'MOCK'
#!/bin/bash
[[ $* == "shell rescanPlugins" ]] && touch /work/rescanned
MOCK
cat > "$work/bin/pacman" <<'MOCK'
#!/bin/bash
echo "packages $*" >>/work/calls
[[ ! -e /work/reject-packages ]]
MOCK
cat > "$work/bin/busctl" <<'MOCK'
#!/bin/sh
test ! -f /work/no-profiles || exit 1
echo '{"data":"balanced"}'
MOCK
cat > "$work/bin/systemctl" <<'MOCK'
#!/bin/sh
echo "systemctl $*" >>/work/calls
MOCK
cp "$work/bin/systemctl" "$work/bin/udevadm"
chmod +x "$work"/bin/*

bwrap --unshare-all --die-with-parent --clearenv \
  --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib /lib64 \
  --dev /dev --proc /proc --tmpfs /tmp --tmpfs /run --bind "$work" /work \
  --bind "$work/etc" /etc --bind "$work/sys" /sys --bind "$work/local" /usr/local \
  --bind "$work/systemd" /usr/lib/systemd --bind "$work/polkit" /usr/share/polkit-1 \
  --ro-bind "$PWD" /repo --chdir /repo --setenv HOME /work/home \
  --setenv PATH /work/bin:/usr/local/bin:/usr/bin -- bash -euo pipefail <<'TEST'
reject() {
  if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}

mkdir -p /sys/class/dmi/id
echo GZ301 >/sys/class/dmi/id/product_name
reject ./install.sh
[[ ! -f /work/calls ]]
echo "ROG Flow Z13 GZ302" >/sys/class/dmi/id/product_name
reject ./install.sh --unknown
panel="$HOME/.config/omarchy/plugins/zhelper.panel"
mkdir -p "$panel"
touch "$panel/local-edit"
reject ./install.sh
[[ ! -f /work/calls && -f $panel/local-edit ]]
rm "$panel/local-edit"
rmdir "$panel"

# Missing power controls must fail before pacman or any service changes.
reject ./install.sh
[[ ! -e $panel && ! -e /usr/local/bin/zhelper ]]
reject grep -q '^packages ' /work/calls

arm=/sys/class/firmware-attributes/asus-armoury/attributes
policy=/sys/devices/system/cpu/cpufreq/policy0
gpu=/sys/class/drm/card1/device
mkdir -p "$policy" "$gpu" /sys/class/power_supply/AC0 /etc/udev/rules.d
echo 1 >/sys/class/power_supply/AC0/online
echo 5100000 >"$policy/cpuinfo_max_freq"
touch "$policy/boost" "$policy/scaling_max_freq" "$gpu/mem_info_vram_total" "$gpu/power_dpm_force_performance_level"
for attr in ppt_pl1_spl ppt_pl2_sppt ppt_pl3_fppt; do
  mkdir -p "$arm/$attr"
  touch "$arm/$attr/current_value"
done
touch /work/no-profiles
reject ./install.sh
reject grep -q '^packages ' /work/calls
rm /work/no-profiles
touch /work/reject-packages
reject ./install.sh
grep -q '^packages -S --needed iio-sensor-proxy lsp-plugins-lv2$' /work/calls
[[ ! -e $panel && ! -e /usr/local/bin/zhelper ]]
rm /work/reject-packages
touch /etc/udev/rules.d/99-omarchy-asus-z13-touchpad.rules
./install.sh
test -e /work/enabled
diff -r plugin/zhelper.panel "$panel"
cmp system/org.omarchy.zhelper.policy /usr/share/polkit-1/actions/org.omarchy.zhelper.policy
cmp system/99-zhelper.rules /etc/udev/rules.d/99-zhelper.rules
test ! -s /etc/udev/rules.d/99-omarchy-asus-z13-touchpad.rules
test -x /usr/lib/systemd/system-sleep/zhelper
for program in bin/*; do cmp "$program" "/usr/local/$program"; done
for preset in dynamic movie music game voice; do
  cmp "audio/tunings/$preset/filter-chain.conf" "/usr/local/share/zhelper/audio/$preset.conf"
done
zhelper status | jq -e '.mode == "balanced" and .armoury.ppt_pl1_spl.value == 52' >/dev/null

./install.sh
mkdir -p /etc/zhelper
touch /etc/zhelper/config.json /usr/local/share/zhelper/unrelated
./uninstall.sh
[[ ! -e $panel && ! -e /work/enabled && ! -e /usr/local/bin/zhelper ]]
[[ ! -e /etc/systemd/system/zhelper.service && ! -e /etc/udev/rules.d/99-zhelper.rules ]]
[[ ! -e /usr/share/polkit-1/actions/org.omarchy.zhelper.policy && ! -e /usr/lib/systemd/system-sleep/zhelper ]]
[[ ! -e /usr/local/share/zhelper/audio && -e /usr/local/share/zhelper/unrelated ]]
[[ -e /etc/zhelper/config.json && -e /etc/udev/rules.d/99-omarchy-asus-z13-touchpad.rules ]]
grep -q '^systemctl --user disable --now zhelper-rotate.service$' /work/calls
./install.sh --power-only
[[ -x /usr/local/bin/zhelper && ! -e $panel && ! -e /usr/local/bin/zhelper-audio ]]
./uninstall.sh
echo "Install and removal checks passed"
TEST
