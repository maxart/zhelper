#!/bin/bash
# Exercise the actual panel commands and helper against a disposable hardware tree.
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
cd "$test_dir"
export ZTEST="$test_dir"
export OMARCHY_POWERPROFILES_STATE_DIR="$test_dir/preferences"
export PATH="$test_dir/bin:$PATH"
mkdir -p bin preferences run etc/zhelper
helper=$test_dir/bin/zhelper
sed -e "s|/sys/|$test_dir/sys/|g" -e "s|=/etc/zhelper|=$test_dir/etc/zhelper|" \
    -e "s|/proc/cmdline|$test_dir/cmdline|g" -e "s|/proc/meminfo|$test_dir/meminfo|g" \
    -e "s|=/etc/limine-entry-tool.d/|=$test_dir/etc/limine-entry-tool.d/|" \
    -e "s|=/run/zhelper.lock|=$test_dir/run/lock|" -e '/^need_root() /cneed_root() { :; }' \
    "$OLDPWD/bin/zhelper" > "$helper"
sed -e "s|/sys/|$test_dir/sys/|g" -e "s|/usr/local/bin/zhelper|$helper|" \
    "$OLDPWD/plugin/zhelper.panel/power-profile" > bin/panel
cat > bin/busctl <<'MOCK'
#!/bin/bash
case " $* " in
  *" get-property "*) jq -Rce '{data:.}' "$ZTEST/profile" ;;
  *" set-property "*) echo "${!#}" >"$ZTEST/profile" ;;
  *) exit 1 ;;
esac
MOCK
cat > bin/omarchy-powerprofiles-set <<'MOCK'
#!/bin/bash
set -eu
file="$OMARCHY_POWERPROFILES_STATE_DIR/$1"
if [[ $# -eq 2 ]]; then echo "$2" > "$file"; fi
cat "$file" > "$ZTEST/profile"
MOCK
cat > bin/pkexec <<'MOCK'
#!/bin/bash
exec "$@"
MOCK
cat > bin/gdbus <<'MOCK'
#!/bin/bash
echo "The name net.hadess.PowerProfiles is owned by :1.42"
MOCK
chmod +x bin/*
arm=sys/class/firmware-attributes/asus-armoury/attributes
policy=sys/devices/system/cpu/cpufreq/policy0
gpu=sys/class/drm/card1/device
supply=sys/class/power_supply/AC0
mkdir -p "$policy" "$gpu" "$supply" sys/class/power_supply/BAT0
touch "$gpu/mem_info_vram_total" "$gpu/power_dpm_force_performance_level"
echo 1 > "${policy%/policy0}/boost"
echo 5100000 > "$policy/cpuinfo_max_freq"
touch "$policy/boost" "$policy/scaling_max_freq"
echo 0 > "$supply/online"
for attr in ppt_pl1_spl ppt_pl2_sppt ppt_pl3_fppt; do
  mkdir -p "$arm/$attr"
  touch "$arm/$attr/current_value"
done
echo balanced > profile
echo 'MemTotal: 33554432 kB' > meminfo
echo '{"variant":{"power-saver":"ecoplus"},"custom":{"base":"performance","pl1":60,"pl2":75,"pl3":86,"fanCurve":null},"chargeLimit":90}' > etc/zhelper/config.json
touch sys/class/power_supply/BAT0/charge_control_end_threshold
check() {
  local actual
  actual=$(cat "$1")
  [[ $actual == "$2" ]] || { echo "$1: expected $2, got $actual" >&2; exit 1; }
}
tuning() {
  check "$arm/ppt_pl1_spl/current_value" "$1"
  check "$arm/ppt_pl2_sppt/current_value" "$2"
  check "$arm/ppt_pl3_fppt/current_value" "$3"
  check "$policy/boost" "$4"
  check "$gpu/power_dpm_force_performance_level" "$5"
  check "$policy/scaling_max_freq" "$6"
}
# Bad panel input must be rejected before any preference or hardware write.
cp etc/zhelper/config.json original
for invalid in 'mode unknown' 'custom balanced 028 35 44' 'custom quiet 28 35 44' \
  'charge-limit 19' 'charge-limit 101' 'charge-limit 080' 'boot-sound 2' \
  'fan-curve 40:10,50:20,60:30,60:40,70:50,80:60,90:70,95:100'; do
  read -ra args <<< "$invalid"
  if zhelper "${args[@]}"; then echo "Accepted $invalid" >&2; exit 1; fi
  cmp original etc/zhelper/config.json
  check profile balanced
  [[ ! -s $policy/boost && ! -s sys/class/power_supply/BAT0/charge_control_end_threshold ]]
done

# First login after upgrading an existing installation with Eco+ saved on battery.
echo power-saver > preferences/battery
panel restore
check profile power-saver
# The finite monitor exits after announcing its owner, which must cause a restart.
if zhelper watch; then exit 1; fi
tuning 28 32 45 0 low 2000000
for mode in ecoplus eco silent balanced turbo custom; do
  panel mode "$mode"
  case $mode in
    ecoplus) expected=(28 32 45 0 low 2000000); base=power-saver ;;
    eco) expected=(28 32 45 0 low 5100000); base=power-saver ;;
    silent) expected=(38 45 60 1 auto 5100000); base=power-saver ;;
    balanced) expected=(52 62 75 1 auto 5100000); base=balanced ;;
    turbo) expected=(80 92 93 1 auto 5100000); base=performance ;;
    custom) expected=(60 75 86 1 auto 5100000); base=performance ;;
  esac
  tuning "${expected[@]}"
  check preferences/battery "$base"
  # Simulate a reboot that initializes PPD and hardware to other values.
  echo balanced > profile
  echo 0 > "$policy/scaling_max_freq"
  panel restore
  zhelper apply
  tuning "${expected[@]}"
  [[ $(zhelper status | jq -r .mode) == "$mode" ]]
done
# The daemon must restore independent controls, including explicit zero, and
# both fan curves after firmware loses its runtime settings.
for attr in panel_overdrive boot_sound; do
  mkdir -p "$arm/$attr"
  echo 0 >"$arm/$attr/current_value"
done
fan=sys/class/hwmon/hwmon1
mkdir -p "$fan"
echo asus_custom_fan_curve >"$fan/name"
for n in 1 2; do echo 2 >"$fan/pwm${n}_enable"; done
zhelper charge-limit 80
zhelper panel-overdrive 1
zhelper boot-sound 0
zhelper fan-curve '45:10,50:20,55:30,60:40,65:50,70:60,80:80,90:100'
echo 100 >sys/class/power_supply/BAT0/charge_control_end_threshold
echo 0 >"$arm/panel_overdrive/current_value"
echo 1 >"$arm/boot_sound/current_value"
for n in 1 2; do
  echo 2 >"$fan/pwm${n}_enable"
  echo 0 >"$fan/pwm${n}_auto_point6_pwm"
done
if zhelper watch; then exit 1; fi
check sys/class/power_supply/BAT0/charge_control_end_threshold 80
check "$arm/panel_overdrive/current_value" 1
check "$arm/boot_sound/current_value" 0
for n in 1 2; do
  check "$fan/pwm${n}_enable" 1
  check "$fan/pwm${n}_auto_point6_pwm" 153
  check "$fan/pwm${n}_auto_point6_temp" 70
done
zhelper fan-curve auto
zhelper charge-limit 90
# Moving Custom to another base while it is active keeps the custom limits.
panel custom power-saver 31 42 53
tuning 31 42 53 1 auto 5100000
check preferences/battery power-saver
panel mode ecoplus
echo 1 > "$supply/online"
panel mode silent
echo 0 > "$supply/online"
panel restore
zhelper apply
tuning 28 32 45 0 low 2000000
echo 1 > "$supply/online"
zhelper apply
tuning 38 45 60 1 auto 5100000
check sys/class/power_supply/BAT0/charge_control_end_threshold 90
# A rejected GPU write occurs after PPT and CPU changes. Earlier writes and
# the PPD profile must be restored, and neither preference file may change.
panel mode ecoplus
cp etc/zhelper/config.json previous-config
mv "$gpu/power_dpm_force_performance_level" "$gpu/saved-level"
for rejected in balanced silent; do
  if panel mode "$rejected"; then exit 1; fi
  cmp previous-config etc/zhelper/config.json
  check profile power-saver
  check preferences/ac power-saver
  check "$policy/boost" 0
  check "$policy/scaling_max_freq" 2000000
  check "$arm/ppt_pl1_spl/current_value" 28
done
mv "$gpu/saved-level" "$gpu/power_dpm_force_performance_level"
panel mode silent

# Exercise the boot configuration transaction without running a real rebuild.
mkdir -p etc/limine-entry-tool.d
dropin=etc/limine-entry-tool.d/zhelper-gtt.conf
cat > bin/limine-mkinitcpio <<'MOCK'
#!/bin/bash
if [[ -e "$ZTEST/fail-next-build" ]]; then
  rm "$ZTEST/fail-next-build"
  exit 1
fi
if [[ -f "$ZTEST/etc/limine-entry-tool.d/zhelper-gtt.conf" ]]; then
  cp "$ZTEST/etc/limine-entry-tool.d/zhelper-gtt.conf" "$ZTEST/built-entry"
else
  echo default > "$ZTEST/built-entry"
fi
MOCK
chmod +x bin/limine-mkinitcpio
echo 'KERNEL_CMDLINE[default]+=" ttm.pages_limit=14266403"' > etc/limine-entry-tool.d/amd-gpu-memory.conf
echo 'quiet ttm.pages_limit=14266403' > cmdline
zhelper status | jq -e '.memory | .gttConfiguredPages == 14266403 and .rebootPending == false' >/dev/null
touch fail-next-build
if zhelper gtt 4; then exit 1; fi
[[ ! -e $dropin ]]
check built-entry default
zhelper gtt 4
grep -q 'ttm.pages_limit=1048576' "$dropin"
zhelper status | jq -e '.memory.rebootPending == true' >/dev/null
echo 'quiet ttm.pages_limit=14266403 ttm.pages_limit=1048576' > cmdline
zhelper status | jq -e '.memory | .gttConfiguredPages == 1048576 and .rebootPending == false' >/dev/null
cp "$dropin" previous-dropin
for choice in 5 default; do
  touch fail-next-build
  if zhelper gtt "$choice"; then exit 1; fi
  cmp previous-dropin "$dropin"
  cmp previous-dropin built-entry
done
zhelper gtt default
[[ ! -e $dropin ]]
check built-entry default

# Daemon unavailable: no Balanced writes and no new selection is reported.
rm profile
if zhelper apply; then exit 1; fi
zhelper status | jq -e '.profile == "" and .mode == "" and has("batteryPower")' >/dev/null
tuning 38 45 60 1 auto 5100000
echo "Power mode and login restoration checks passed"
