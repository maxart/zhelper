"""Exercise the installed panel's memory boundary using disposable sysfs and mock polkit."""
import importlib.machinery
import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

helper = Path(__file__).resolve().parents[1] / "plugin/zhelper.panel/gpu-memory"
loader = importlib.machinery.SourceFileLoader("gpu_memory", str(helper))
gpu = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(gpu)


class MemoryTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        gpu.DRM = root / "drm"
        gpu.DMI = root / "dmi"
        gpu.DROPINS = root
        gpu.CMDLINE = root / "cmdline"
        gpu.STATE = root / "state/uma-request"
        gpu.BOOT = root / "boot"
        gpu.BOOT.write_text("first")
        self.uma = gpu.DRM / "card2/device/uma"
        self.uma.mkdir(parents=True)
        (self.uma.parent / "vendor").write_text("0x1002\n")
        (self.uma / "carveout").write_text("7\n")
        (self.uma / "carveout_options").write_text(
            "0: Minimum (512 MB)\n1:  (1 GB)\n6: Medium (32 GB)\n7: High (64 GB)\n")
        self.run_cmd = self.enterContext(patch.object(subprocess, "run"))

    def test_physical_memory_needs_complete_inventory(self):
        self.assertIsNone(gpu.status()["installedMiB"])
        data = "E:MEMORY_ARRAY_NUM_DEVICES=8\n" + "".join(
            f"E:MEMORY_DEVICE_{n}_SIZE={16 * 2**30}\n" for n in range(8))
        gpu.DMI.write_text(data)
        self.assertEqual(gpu.status()["installedMiB"], 128 * 1024)
        gpu.DMI.write_text(data.replace("DEVICE_6_SIZE", "DEVICE_6_VOLATILE_SIZE"))
        self.assertIsNone(gpu.status()["installedMiB"])

    def test_steps_follow_sizes_not_firmware_ids(self):
        (self.uma / "carveout_options").write_text(
            "7: High (64 GB)\n9: (8 GB)\n0: Minimum (512 MB)\n")
        self.assertEqual([o["index"] for o in gpu.status()["options"]], ["0", "9", "7"])

    def test_presets_use_supported_sizes_and_firmware_labels(self):
        self.assertEqual(gpu.status()["presets"], {"0": "auto", "6": "medium", "7": "high"})
        (self.uma / "carveout_options").write_text(
            "0: Minimum (1 GB)\n2: (4 GB)\n3: Medium (8 GB)\n7: High (16 GB)\n")
        self.assertEqual(gpu.status()["presets"], {"2": "default", "3": "medium", "7": "high"})
        self.run_cmd.assert_not_called()

    def test_status_does_not_write(self):
        result = gpu.status()
        self.assertEqual(result["current"], "7")
        self.assertEqual(result["options"][0], {"index": "0", "mib": 512})
        self.assertEqual(result["options"][2], {"index": "6", "mib": 32768})
        gpu.apply("7", "65536")
        self.run_cmd.assert_not_called()
        self.assertFalse(gpu.STATE.exists())

    def test_apply_and_reboot(self):
        gpu.apply("0", "512")
        prompt, write = self.run_cmd.call_args_list
        self.assertEqual(write.args[0], ["/usr/bin/pkexec", "--disable-internal-agent",
                                        "/usr/bin/tee", str(self.uma / "carveout")])
        self.assertEqual(prompt.args[0][-2], " ".join(write.args[0][2:]))
        self.assertEqual(write.kwargs["input"], "0\n")
        self.assertTrue(write.kwargs["check"])
        self.assertEqual(gpu.status()["pending"], "0")
        self.assertEqual(gpu.status()["current"], "7")
        with self.assertRaises(ValueError):
            gpu.apply("6", "32768")
        gpu.BOOT.write_text("next")
        self.assertEqual(gpu.status()["pending"], "")

    def test_rejected_or_cancelled(self):
        self.run_cmd.side_effect = [None, subprocess.CalledProcessError(126, "pkexec")]
        with self.assertRaises(subprocess.CalledProcessError):
            gpu.apply("6", "32768")
        self.assertFalse(gpu.STATE.exists())
        self.assertEqual(gpu.status()["pending"], "")

    def test_stale_invalid_or_ambiguous(self):
        for key, size in [("6", "16384"), ("3", "4096"), ("0\n7", "512")]:
            with self.assertRaises(ValueError):
                gpu.apply(key, size)
        (gpu.DRM / "card3").symlink_to(gpu.DRM / "card2")
        self.assertFalse(gpu.status()["options"])
        with self.assertRaises(ValueError):
            gpu.apply("0", "512")
        self.run_cmd.assert_not_called()

    def test_unsupported_or_malformed(self):
        options = self.uma / "carveout_options"
        options.write_text("0: <img src='x'>\n7: High (64 GB)\n")
        self.assertFalse(gpu.status()["options"])
        options.unlink()
        self.assertFalse(gpu.status()["options"])
        self.run_cmd.assert_not_called()

    def test_omarchy_default_and_override(self):
        self.assertFalse(gpu.status()["rebootPending"])
        (gpu.DROPINS / "amd-gpu-memory.conf").write_text(
            'KERNEL_CMDLINE[default]+=" ttm.pages_limit=14266403"\n')
        gpu.CMDLINE.write_text("quiet ttm.pages_limit=14266403")
        self.assertFalse(gpu.status()["rebootPending"])
        self.assertEqual(gpu.status()["omarchyPages"], 14266403)
        override = gpu.DROPINS / "zhelper-gtt.conf"
        override.write_text('# ignored ttm.pages_limit=1\nKERNEL_CMDLINE[default]+=" ttm.pages_limit=1048576"')
        self.assertTrue(gpu.status()["rebootPending"])
        gpu.CMDLINE.write_text("ttm.pages_limit=14266403 ttm.pages_limit=1048576 splash")
        self.assertFalse(gpu.status()["rebootPending"])
        self.assertEqual(gpu.status()["overridePages"], 1048576)
        override.unlink()
        self.assertTrue(gpu.status()["rebootPending"])


if __name__ == "__main__":
    unittest.main()
