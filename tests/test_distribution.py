"""Check the packaged speaker data and the permissions assigned to the panel."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]


class DistributionTest(unittest.TestCase):
    def test_speaker_configs_match_presets(self):
        audio = ROOT / "audio"
        data = audio / "presets.json"
        presets = json.loads(data.read_text())["presets"]
        self.assertEqual(set(presets), {"dynamic", "movie", "music", "game", "voice"})
        graph = [s["type"] for s in presets["dynamic"]["sections"]]
        for name, preset in presets.items():
            with self.subTest(name=name), tempfile.TemporaryDirectory() as temp:
                # Live switching updates controls without replacing the nodes.
                self.assertEqual([s["type"] for s in preset["sections"]], graph)
                subprocess.run([sys.executable, "-I", audio / "build_tuning.py", data, name, temp],
                               check=True)
                for filename in ("filter-chain.conf", "tuning.conf"):
                    generated = Path(temp) / filename
                    shipped = audio / "tunings" / name / filename
                    self.assertEqual(generated.read_bytes(), shipped.read_bytes())

    def test_panel_permissions(self):
        policy = ET.parse(ROOT / "system/org.omarchy.zhelper.policy")
        commands = []
        for action in policy.findall("action"):
            annotations = {a.get("key"): a.text for a in action.findall("annotate")}
            self.assertEqual(annotations["org.freedesktop.policykit.exec.path"], "/usr/local/bin/zhelper")
            commands.append(annotations["org.freedesktop.policykit.exec.argv1"])
            self.assertEqual(action.findtext("defaults/allow_active"), "yes")
            self.assertEqual(action.findtext("defaults/allow_inactive"), "auth_admin")
            self.assertEqual(action.findtext("defaults/allow_any"), "auth_admin")
        self.assertCountEqual(commands, ["mode", "custom", "fan-curve", "charge-limit",
                                         "panel-overdrive", "boot-sound"])
