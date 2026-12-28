"""Run with: python3 -m unittest discover tests"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "server"))
import server


class SameNameDevices(unittest.TestCase):
    def load(self, *entries):
        with tempfile.TemporaryDirectory() as tmp:
            for i, (dev_id, serial, day) in enumerate(entries):
                device = {"hostname": "MacBook Pro", "serialNumber": serial, "modelIdentifier": "Mac15,6"}
                if dev_id:
                    device["id"] = dev_id
                Path(tmp, f"{i}.json").write_text(json.dumps({
                    "collector": {"platform": "macos"}, "device": device,
                    "collectedAt": f"2026-12-{day:02d}T12:00:00+00:00", "flags": []}))
            devices, errors = server.load_devices(Path(tmp), 30)
            self.assertEqual(errors, [])
            return sorted((d["device"].get("id") or "old", d["device"]["serialNumber"]) for d in devices)

    def test_same_name_shows_both(self):
        self.assertEqual(self.load(("a", "S1", 20), ("b", "S2", 20)), [("a", "S1"), ("b", "S2")])

    def test_old_file_hidden_after_upgrade(self):
        self.assertEqual(self.load((None, "S1", 19), ("a", "S1", 20)), [("a", "S1")])

    def test_old_file_from_other_computer_kept(self):
        self.assertEqual(self.load((None, "S2", 19), ("a", "S1", 20)), [("a", "S1"), ("old", "S2")])


if __name__ == "__main__":
    unittest.main()
