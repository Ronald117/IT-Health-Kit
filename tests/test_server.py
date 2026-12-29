"""Run with: python3 -m unittest discover tests"""
import http.client
import json
import sys
import tempfile
import threading
import time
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


class RunCheck(unittest.TestCase):
    """The page can start this computer's check, and nothing else can."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.httpd = server.Server(("127.0.0.1", 0), server.Handler)
        self.httpd.data_dir = Path(self.tmp.name)
        self.httpd.stale_days, self.httpd.verbose, self.httpd.demo = 30, False, False
        self.httpd.allow_remote_settings = True  # must not affect who can start a check
        self.use("import time; time.sleep(.3); print('  Saved to: /x/PC-1a2b.json')")
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)

    def use(self, code, timeout=30):
        self.httpd.runner = server.CheckRunner([sys.executable, "-c", code], timeout)

    def call(self, method, host="localhost", header=True):
        conn = http.client.HTTPConnection("127.0.0.1", self.httpd.server_port, timeout=5)
        headers = {"Host": host}
        if header:
            headers["X-IHK-Request"] = "1"
        conn.request(method, "/api/run", headers=headers)
        res = conn.getresponse()
        return res.status, json.loads(res.read())

    def finish(self):
        for _ in range(100):
            body = self.call("GET")[1]
            if not body["running"]:
                return body
            time.sleep(.05)
        self.fail("check never finished")

    def test_runs_once_and_reports_file(self):
        self.assertEqual(self.call("POST")[0], 202)
        self.assertEqual(self.call("POST")[0], 409)
        done = self.finish()
        self.assertEqual((done["ok"], done["file"]), (True, "PC-1a2b.json"))

    def test_refuses_other_sites(self):
        self.assertEqual(self.call("POST", header=False)[0], 403)
        self.assertEqual(self.call("POST", host="evil.example")[0], 403)
        self.assertEqual(self.call("GET", host="evil.example")[1]["available"], False)

    def test_failure_is_explained(self):
        self.use("import sys; sys.exit('disk is full')")
        self.call("POST")
        done = self.finish()
        self.assertFalse(done["ok"])
        self.assertIn("disk is full", done["message"])

    def test_timeout(self):
        self.use("import time; time.sleep(60)", timeout=.3)
        self.call("POST")
        self.assertIn("took longer", self.finish()["message"])

    def test_demo_cannot_run(self):
        self.httpd.runner = None
        self.assertEqual(self.call("POST")[0], 409)


if __name__ == "__main__":
    unittest.main()
