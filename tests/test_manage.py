import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ansible"))
import manage


class MigrationTests(unittest.TestCase):
    def setUp(self):
        self.obs = dict.fromkeys(manage.FLAGS, False)
        self.obs["users"] = {"alice": {"width": 1920, "height": 1080, "scale": 1.25}}

    def test_inference_and_explicit_corrections(self):
        self.obs["password"] = "excluded"
        cfg = manage.infer(self.obs, manage.settings(["docker=true", "width=2560"]))
        self.assertTrue(cfg["docker"])
        self.assertEqual(cfg["width"], 2560)
        self.assertEqual(cfg["scale"], 1.25)
        self.assertNotIn("password", cfg)

    def test_ambiguous_or_missing_user(self):
        self.obs["users"]["bob"] = {}
        for override in ({}, {"user": "unknown"}, {"user": "bob"}):
            with self.assertRaises(ValueError):
                manage.infer(self.obs, override)
        self.assertEqual(manage.infer(self.obs, {"user": "alice"})["user"], "alice")

    def test_untrusted_manifest(self):
        cfg = manage.infer(self.obs, {})
        for key, bad in (
            ("schema", 2),
            ("user", "../root"),
            ("user", "root"),
            ("docker", "yes"),
            ("width", True),
            ("scale", float("nan")),
            ("ansible_connection", "local"),
        ):
            with self.subTest(key=key), self.assertRaises(ValueError):
                manage.validate({**cfg, key: bad})

    def test_atomic_enrollment(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "manifest"
            cmd = [sys.executable, "-c", manage.WRITE, str(path)]
            subprocess.run(cmd, input=b"one", check=True)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertNotEqual(
                subprocess.run(
                    cmd, input=b"two", check=False, capture_output=True
                ).returncode,
                0,
            )
            self.assertEqual(path.read_bytes(), b"one")

    @patch.object(manage, "play")
    @patch.object(manage, "guest")
    @patch.object(manage, "incus")
    def test_fleet(self, incus, guest, play):
        incus.return_value = json.dumps(
            [
                {"name": name, "type": kind, "status": status}
                for name, kind, status in (
                    ("off", "container", "Stopped"),
                    ("vm", "virtual-machine", "Running"),
                    ("legacy", "container", "Running"),
                    ("managed", "container", "Running"),
                )
            ]
        )
        guest.side_effect = ["absent", json.dumps(manage.infer(self.obs, {}))]
        with patch.object(sys, "argv", ["manage", "--update-all", "--check"]):
            self.assertEqual(manage.main(), 0)
        self.assertEqual(guest.call_count, 2)
        play.assert_called_once()
        self.assertEqual(play.call_args.args[0], "managed")
        self.assertTrue(play.call_args.args[2].check)


if __name__ == "__main__":
    unittest.main()
