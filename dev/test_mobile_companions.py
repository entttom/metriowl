import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from mobile_companions import CONTRACTS, read_pins, verify_checkout


class CompanionTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.client = self.root / "client"
        self.manifest = self.root / "companions.json"
        self.pins = {"ios": "a" * 40, "android": "b" * 40}

    def test_strict_manifest(self):
        self.manifest.write_text(json.dumps(self.pins))
        self.assertEqual(read_pins(self.manifest), self.pins)
        for invalid in [
            [],
            {"ios": self.pins["ios"]},
            {**self.pins, "repository": "other/owner"},
            *({**self.pins, "android": pin} for pin in
              [None, 42, "main", "a" * 39, "0" * 40, "a" * 40 + "\nsha=other"]),
        ]:
            with self.subTest(invalid=invalid):
                self.manifest.write_text(json.dumps(invalid))
                with self.assertRaises(ValueError):
                    read_pins(self.manifest)

        self.manifest.write_text('{"ios": "bad",' + json.dumps(self.pins)[1:])
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            read_pins(self.manifest)

    @patch("mobile_companions.subprocess.check_output")
    def test_pin_and_both_contracts_for_each_platform(self, git):
        for platform, files in CONTRACTS.items():
            pin = self.pins[platform]
            git.return_value = pin + "\n"
            for name in files:
                path = self.client / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"fixture")
                (self.root / path.name).write_bytes(b"fixture")
            verify_checkout(platform, pin, self.client, self.root)
            with self.assertRaisesRegex(ValueError, "pinned commit"):
                verify_checkout(platform, "c" * 40, self.client, self.root)
            for name in files:
                path = self.client / name
                path.write_bytes(b"different")
                with self.assertRaisesRegex(ValueError, "does not match docs"):
                    verify_checkout(platform, pin, self.client, self.root)
                path.unlink()
                path.symlink_to(self.root / path.name)
                with self.assertRaisesRegex(ValueError, "symlink"):
                    verify_checkout(platform, pin, self.client, self.root)
                path.unlink()
                path.write_bytes(b"fixture")
