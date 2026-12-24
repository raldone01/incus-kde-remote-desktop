import contextlib
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "ansible"))
import inventory
import manage
from filter_plugins import desktop


class MigrationTests(unittest.TestCase):
    def setUp(self):
        self.obs = dict.fromkeys(desktop.FLAGS, False)
        self.obs["users"] = {"alice": {"width": 1920, "height": 1080, "scale": 1.25}}

    def test_inference_and_explicit_corrections(self):
        self.obs["password"] = "excluded"
        cfg = desktop.infer(self.obs, manage.settings(["docker=true", "width=2560"]))
        self.assertTrue(cfg["docker"])
        self.assertEqual(cfg["width"], 2560)
        self.assertEqual(cfg["scale"], 1.25)
        self.assertNotIn("password", cfg)

    def test_ambiguous_or_missing_user(self):
        self.obs["users"]["bob"] = {}
        for override in ({}, {"user": "unknown"}, {"user": "bob"}):
            with self.assertRaises(ValueError):
                desktop.infer(self.obs, override)
        self.assertEqual(desktop.infer(self.obs, {"user": "alice"})["user"], "alice")

    def test_optional_tmpfs_limit(self):
        self.assertNotIn("tmpfs_size_mib", desktop.infer(self.obs, {}))
        overrides = manage.settings(["tmpfs_size_mib=512"])
        self.assertEqual(desktop.infer(self.obs, overrides)["tmpfs_size_mib"], 512)
        unlimited = manage.settings(["tmpfs_size_mib=0"])
        self.assertEqual(desktop.infer(self.obs, unlimited)["tmpfs_size_mib"], 0)
        for size in (-1, True, False, 1.5, "512", None):
            with self.subTest(size=size), self.assertRaises(ValueError):
                desktop.infer(self.obs, {"tmpfs_size_mib": size})
        self.assertIn("tmpfs", manage.command(["--update", "desk", "--tags", "tmpfs"]))

    def test_untrusted_manifest(self):
        cfg = desktop.infer(self.obs, {})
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
                desktop.validate({**cfg, key: bad})

    def test_atomic_enrollment(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "manifest"
            cmd = [
                sys.executable,
                "-c",
                (
                    Path(manage.__file__).parent / "roles/enrollment/files/record.py"
                ).read_text(),
                str(path),
            ]
            subprocess.run(cmd, input=b"one", check=True)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertNotEqual(
                subprocess.run(
                    cmd, input=b"two", check=False, capture_output=True
                ).returncode,
                0,
            )
            self.assertEqual(path.read_bytes(), b"one")

    def test_typed_ansible_values(self):
        class TaggedInt(int):
            pass

        cfg = desktop.infer(self.obs, {})
        cfg["schema"] = TaggedInt(1)
        cfg["width"] = TaggedInt(1920)
        self.assertEqual(desktop.validate(cfg), cfg)
        with self.assertRaises(ValueError):
            desktop.validate({**cfg, "schema": True})

    def test_reject_broad_or_empty_limit(self):
        for name in ("", "all", "incus_desktops", "*", "desk,other", "desk:other"):
            with (
                self.subTest(name=name),
                contextlib.redirect_stderr(io.StringIO()),
                self.assertRaises(SystemExit),
            ):
                manage.command(["--update", name])

    def test_inventory(self):
        items = [
            {
                "name": n,
                "type": t,
                "status": state,
                "expanded_config": {},
                "expanded_devices": {},
            }
            for n, t, state in [
                ("off", "container", "Stopped"),
                ("vm", "virtual-machine", "Running"),
                ("desk", "container", "Running"),
            ]
        ]
        group = inventory.inventory(items, "lab", "dev")["incus_desktops"]
        self.assertEqual(group["hosts"], ["desk"])
        self.assertEqual(group["vars"]["ansible_incus_project"], "dev")
        self.assertEqual(group["vars"]["ansible_incus_remote"], "lab")

    def test_opt_in_rpm_upgrades(self):
        for scope in (["--update", "desk"], ["--update-all"]):
            self.assertNotIn("--tags", manage.command(scope))
            for tags in ("upgrade", "all,upgrade"):
                cmd = manage.command([*scope, "--check", "--tags", tags])
                self.assertEqual(cmd[-2:], ["--tags", tags])
                self.assertIn("--check", cmd)

    def test_cli_scope(self):
        fleet = manage.command(["--update-all", "--check"])
        self.assertNotIn("--limit", fleet)
        self.assertIn("--check", fleet)
        self.assertIn("--limit", manage.command(["--update", "desk"]))
        self.assertFalse(
            json.loads(manage.command(["--inspect", "desk"])[-1])["enroll"]
        )
        self.assertTrue(json.loads(manage.command(["--adopt", "desk"])[-1])["enroll"])


if __name__ == "__main__":
    unittest.main()
