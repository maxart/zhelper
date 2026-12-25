#!/usr/bin/env python3
"""Render one preset of presets.json into an Omarchy-format speaker tuning
(tuning.conf + filter-chain.conf).

Usage: python3 -I build_tuning.py presets.json <preset> <out-dir>
"""
import json
import sys
from pathlib import Path

if len(sys.argv) != 4:
    sys.exit("Usage: build_tuning.py PRESETS.json PRESET OUTPUT_DIR")

data = json.loads(Path(sys.argv[1]).read_text())
preset = sys.argv[2]
if preset not in data["presets"]:
    sys.exit(f"Unknown preset: {preset}")
out = Path(sys.argv[3])
out.mkdir(parents=True, exist_ok=True)
p = data["presets"][preset]
sections = p["sections"]
g_in = p["g_in"]

label = {"highpass": "bq_highpass", "peaking": "bq_peaking", "lowshelf": "bq_lowshelf", "highshelf": "bq_highshelf"}


def node(name, s):
    ctl = f'"Freq" = {s["f"]:.1f} "Q" = {s["q"]:.4f}'
    if s["type"] != "highpass":
        ctl += f' "Gain" = {s["g"]:.2f}'
    return f'          {{ type = builtin name = {name:<8} label = {label[s["type"]]:<12} control = {{ {ctl} }} }}'


lines = []
for side in ("l", "r"):
    for i, s in enumerate(sections):
        lines.append(node(f"eq{i}_{side}", s))
    lines.append("")
links = []
for side in ("l", "r"):
    for i in range(len(sections) - 1):
        links.append(f'          {{ output = "eq{i}_{side}:Out" input = "eq{i + 1}_{side}:In" }}')
    links.append(f'          {{ output = "eq{len(sections) - 1}_{side}:Out" input = "limiter:in_{side}" }}')

conf = f'''# ASUS ROG Flow Z13 (GZ302) speaker tuning — {preset}
# Generated from audio/presets.json by audio/build_tuning.py.
# All presets share the same nodes so their controls can change during playback.

context.modules = [
  {{ name = libpipewire-module-filter-chain
    args = {{
      node.description = "Laptop Speakers"
      media.name       = "Laptop Speakers"

      filter.graph = {{
        nodes = [
{chr(10).join(lines)}
          {{ type   = lv2
            name   = limiter
            plugin = "http://lsp-plug.in/plugins/lv2/limiter_stereo"
            control = {{
              # Disable automatic gain. Use Herm Wide with a 20 ms release.
              "alr"   = 0
              "boost" = 0
              "mode"  = 1
              "rt"    = 20.0
              "g_in"  = {g_in}
              "th"    = 0.891
            }}
          }}
        ]

        links = [
{chr(10).join(links)}
        ]

        inputs  = [ "eq0_l:In" "eq0_r:In" ]
        outputs = [ "limiter:out_l" "limiter:out_r" ]
      }}

      audio.channels = 2
      audio.position = [ FL FR ]

      capture.props = {{
        node.name   = "omarchy_speaker_tuning"
        media.class = Audio/Sink
      }}
      playback.props = {{
        node.name     = "omarchy_speaker_tuning_output"
        node.passive  = true
        target.object = "@SPEAKER_SINK@"
        # Wait for the selected speakers if the physical sink disappears.
        node.dont-move     = true
        node.dont-fallback = true
        node.linger        = true
      }}
    }}
  }}
]
'''
(out / "filter-chain.conf").write_text(conf)

tuning = f'''# Static EQ fitted to the ASUS GZ302 speaker profile. The filter chain
# uses PipeWire biquads and the LSP limiter.
description="ASUS ROG Flow Z13 (GZ302) speakers — {preset}"
match_dmi=("GZ302")
sink_pattern='^alsa_output.*analog-stereo$'
derived_from="ASUS Dolby Atmos tuning v{data['tuning_version']} ({preset})"
'''
(out / "tuning.conf").write_text(tuning)
