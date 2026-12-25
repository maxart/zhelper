#!/usr/bin/env python3
"""Print comparable zhelper preferences and hardware readbacks on an installed Z13."""

import json
import os
import subprocess
from collections import Counter
from pathlib import Path


def output(*command):
    return subprocess.check_output(command, text=True).strip()


def read(path):
    return path.read_text().strip()


def unit_state(unit, user=False):
    args = ["systemctl"]
    if user:
        args.append("--user")
    data = output(*args, "show", unit, "-p", "ActiveState", "-p", "UnitFileState")
    return dict(line.split("=", 1) for line in data.splitlines())


def snapshot():
    cfg = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    sources = Path(os.environ.get("OMARCHY_POWERPROFILES_STATE_DIR") or state / "omarchy/powerprofiles")
    status = json.loads(output("zhelper", "status"))
    memory = status["memory"]
    monitor = next(m for m in json.loads(output("hyprctl", "monitors", "-j")) if m["name"] == "eDP-1")
    layout = json.loads(read(cfg / "omarchy/shell.json"))["bar"]["layout"]
    panel = next((entry for section in layout.values() for entry in section
                  if isinstance(entry, dict) and entry.get("id") == "zhelper.panel"), {})
    config = Path("/etc/zhelper/config.json")
    policies = Path("/sys/devices/system/cpu/cpufreq").glob("policy[0-9]*")
    cpu = Counter((read(p / "boost"), read(p / "scaling_max_freq")) for p in policies)
    fan = next(p for p in Path("/sys/class/hwmon").glob("hwmon*") if read(p / "name") == "asus_custom_fan_curve")
    fans = {}
    for n in (1, 2):
        mode = read(fan / f"pwm{n}_enable")
        values = {"enable": mode}
        if mode == "1":
            values["points"] = [[int(read(fan / f"pwm{n}_auto_point{i}_{key}"))
                                 for key in ("temp", "pwm")] for i in range(1, 9)]
        fans[f"fan{n}"] = values

    return {
        "config": json.loads(read(config)) if config.is_file() else None,
        "sourceProfiles": {s: read(sources / s) if (sources / s).exists() else None
                           for s in ("ac", "battery")},
        "power": {key: status[key] for key in ("mode", "profile", "onAc", "gpuLevel", "chargeLimit")},
        "firmware": {name: attr["value"] for name, attr in status["armoury"].items()
                     if name != "charge_mode"},
        "cpuPolicies": [{"boost": int(boost), "maxKHz": int(freq), "count": count}
                        for (boost, freq), count in sorted(cpu.items())],
        "fans": fans,
        "display": {"refreshHz": monitor["refreshRate"], "transform": monitor["transform"],
                    "refreshRate": panel.get("refreshRate", "60")},
        "memory": {k: memory[k] for k in ("gttConfiguredPages", "gttBootPages", "rebootPending",
                                          "vramTotal", "gttTotal")},
        "audio": json.loads(output("zhelper-audio", "status")),
        "units": {"zhelper": unit_state("zhelper.service"),
                  **{u: unit_state(u + ".service", user=True)
                     for u in ("zhelper-rotate", "omarchy-speaker-tuning", "zhelper-speaker-route")}},
    }


if __name__ == "__main__":
    print(json.dumps(snapshot(), indent=2, sort_keys=True))
