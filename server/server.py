#!/usr/bin/env python3
"""
IT Health Kit - local dashboard server.

Reads the <hostname>-<id>.json files that the collectors write into a shared folder and
serves a dashboard, a printable monthly report, a CSV export, and a settings page
that writes checks.conf back into the same folder.

Standard library only (Python 3.8+). No pip install needed.

    python3 server.py --data /path/to/health-data
    python3 server.py --data \\\\fileserver\\IT\\health-data --port 8080 --open

By default it listens on 127.0.0.1 (this computer only). Use --host 0.0.0.0 to let
other computers on your network view it; settings can still only be changed from
this computer unless you add --allow-remote-settings. Checks can only ever be started
from this computer.
"""

import argparse
import csv
import errno
import http.client
import io
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import threading
import webbrowser
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

VERSION = "1.2.0"
STATIC_DIR = Path(__file__).resolve().parent / "static"
COLLECTORS_DIR = Path(__file__).resolve().parent.parent / "collectors"
MAX_FILE_BYTES = 2 * 1024 * 1024
DEFAULT_PORT = 8080
CHECK_TIMEOUT = 15 * 60  # seconds; update checks can be slow

# --- Flag catalog: severity, plain-English meaning, and what to do -----------
FLAGS = {
    "NOT_ENCRYPTED":    ("high",   "Disk isn't encrypted", "If this computer is lost or stolen, anyone can read the files on it.", "Turn on BitLocker (Windows), FileVault (Mac), or LUKS (Linux)."),
    "FIREWALL_OFF":     ("high",   "Firewall is off", "The computer accepts network connections it should block.", "Turn the firewall back on in the system security settings."),
    "AV_OFF":           ("high",   "No active antivirus", "Malware can run without being caught.", "Turn on Microsoft Defender or your antivirus product."),
    "AV_OUTDATED":      ("high",   "Antivirus is out of date", "Old definitions miss new threats.", "Make sure the computer is online and run an antivirus update."),
    "DISK_HEALTH":      ("high",   "Drive reports a problem", "The drive may fail soon and data could be lost.", "Back up this computer now and plan to replace the drive."),
    "OS_UNSUPPORTED":   ("high",   "Operating system is out of support", "It no longer gets security fixes.", "Upgrade the OS, or replace the computer if it can't upgrade."),
    "AUTO_LOGIN":       ("high",   "Signs in automatically", "Anyone who turns it on gets full access with no password.", "Turn off automatic login so a password is required."),
    "UPDATES_PENDING":  ("medium", "Updates waiting to install", "Known security holes stay open until updates are installed.", "Install pending updates and restart."),
    "UPDATES_STALE":    ("medium", "No recent updates", "This computer hasn't installed an update in a long time.", "Check that automatic updates are on and working."),
    "NO_SCREEN_LOCK":   ("medium", "Screen never locks", "A computer left unattended stays open to anyone nearby.", "Set the screen to lock after a few minutes of inactivity."),
    "SCREEN_LOCK_SLOW": ("medium", "Screen takes too long to lock", "The computer stays unlocked a long time when left unattended.", "Shorten the lock timeout (15 minutes or less is typical)."),
    "TOO_MANY_ADMINS":  ("medium", "Too many admin accounts", "Every admin account is another way for malware to take full control.", "Remove admin rights from accounts that don't need them."),
    "LOW_DISK":         ("medium", "Disk nearly full", "Full disks cause slowdowns, crashes, and failed updates.", "Clear out old files or upgrade the drive."),
    "LONG_UPTIME":      ("low",    "Hasn't restarted in a while", "Many updates only finish installing after a restart.", "Restart the computer."),
    "LOW_RAM":          ("low",    "Low memory", "The computer may feel slow with modern apps.", "Add memory if possible, or plan a replacement."),
    "BATTERY_WORN":     ("low",    "Battery is worn", "The battery holds much less charge than when new.", "Plan a battery replacement."),
    "OLD_HARDWARE":     ("low",    "Aging hardware", "The computer is old enough to plan a replacement.", "Add it to next year's replacement budget."),
}
SEVERITY_WEIGHT = {"high": 20, "medium": 8, "low": 3}
SEVERITY_ORDER = {"high": 0, "medium": 1, "low": 2, "none": 3}

# --- checks.conf -------------------------------------------------------------
MODULES = [
    ("storage", "Storage", "Disk size, free space, SSD/HDD, and disk health"),
    ("battery", "Battery", "Battery health and cycle count on laptops"),
    ("uptime", "Uptime", "Last restart and days since restart"),
    ("network", "Network", "IP and MAC address of the active connection"),
    ("encryption", "Disk encryption", "BitLocker, FileVault, or LUKS"),
    ("firewall", "Firewall", "Whether the firewall is on"),
    ("antivirus", "Antivirus", "Antivirus present, on, and up to date"),
    ("updates", "OS updates", "Pending updates and days since the last one (can take 30-60 seconds)"),
    ("admins", "Admin accounts", "Accounts with admin rights"),
    ("screenlock", "Screen lock", "Screen lock after inactivity, and automatic login"),
    ("apps", "Top apps", "Most-used applications on each computer"),
]
THRESHOLDS = [
    ("low_ram_gb", 8, "Low memory below (GB)", 1, 1024),
    ("low_disk_pct", 15, "Low disk below (% free)", 1, 90),
    ("refresh_years", 4, "Aging hardware at (years)", 1, 20),
    ("max_uptime_days", 30, "Restart reminder after (days)", 1, 365),
    ("min_macos", 15, "Oldest supported macOS version", 10, 99),
    ("max_pending_updates", 0, "Allowed pending updates", 0, 500),
    ("max_days_since_update", 45, "Updates overdue after (days)", 1, 730),
    ("max_admins", 2, "Allowed admin accounts", 0, 100),
    ("max_lock_minutes", 15, "Screen lock slower than (minutes)", 1, 240),
    ("top_apps", 10, "Number of top apps to list", 1, 50),
]


def default_config():
    values = {key: 1 for key, _, _ in MODULES}
    values.update({key: default for key, default, *_ in THRESHOLDS})
    return values


def read_config(path):
    values = default_config()
    if path.is_file():
        for raw in path.read_text(encoding="utf-8-sig", errors="replace").splitlines():
            line = raw.split("#", 1)[0].strip()
            if "=" not in line:
                continue
            key, _, val = line.partition("=")
            key, val = key.strip(), val.strip()
            if key in values:
                try:
                    values[key] = int(val)
                except ValueError:
                    pass
    return values


def write_config(path, values):
    lines = [
        "# IT Health Kit - check settings",
        f"# Saved from the dashboard on {datetime.now().strftime('%Y-%m-%d %H:%M')}.",
        "# Collectors read this file from the shared folder on their next run.",
        "",
        "# --- Checks (1 = on, 0 = off) ---",
    ]
    for key, label, desc in MODULES:
        lines.append(f"{key}={values[key]}    # {desc}")
    lines += ["", "# --- Thresholds ---"]
    for key, _, label, *_ in THRESHOLDS:
        lines.append(f"{key}={values[key]}    # {label}")
    text = "\n".join(lines) + "\n"
    fd, tmp = tempfile.mkstemp(prefix=".checks.conf.", dir=str(path.parent))
    with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)
    os.replace(tmp, path)


# --- Device data -------------------------------------------------------------
def parse_time(value):
    if not value:
        return None
    try:
        # Accept "+0500" as well as "+05:00" (Python 3.8's fromisoformat needs the colon)
        if len(value) >= 5 and value[-5] in "+-" and value[-3] != ":":
            value = value[:-2] + ":" + value[-2:]
        dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def drop_superseded(devices):
    """Hide a file from collector 1.0 (no device id) once the same computer reports with an id."""
    def key(d):
        return (get(d, "collector", "platform"), get(d, "device", "hostname"),
                get(d, "device", "serialNumber"), get(d, "device", "modelIdentifier"))

    newest = {}
    for d in devices:
        when = parse_time(d.get("collectedAt"))
        if get(d, "device", "id") and when:
            newest[key(d)] = max(when, newest.get(key(d), when))

    def superseded(d):
        when = parse_time(d.get("collectedAt"))
        return not get(d, "device", "id") and key(d) in newest and (when is None or when <= newest[key(d)])

    return [d for d in devices if not superseded(d)]


def load_devices(data_dir, stale_days, demo=False):
    devices, errors = [], []
    now = datetime.now(timezone.utc)
    if not data_dir.is_dir():
        return devices, [{"file": str(data_dir), "error": "Folder not found"}]
    for path in sorted(data_dir.glob("*.json")):
        if ".tmp." in path.name:
            continue
        try:
            if path.stat().st_size > MAX_FILE_BYTES:
                raise ValueError("File too large")
            data = json.loads(path.read_text(encoding="utf-8-sig"))
            if not isinstance(data, dict) or "device" not in data:
                raise ValueError("Not an IT Health Kit file")
        except (OSError, ValueError) as exc:
            errors.append({"file": path.name, "error": str(exc)})
            continue

        flags = [f for f in data.get("flags") or [] if isinstance(f, str)]
        collected = parse_time(data.get("collectedAt"))
        age_days = round((now - collected).total_seconds() / 86400, 1) if collected else None
        stale = age_days is None or age_days > stale_days
        severities = [FLAGS[f][0] for f in flags if f in FLAGS]
        worst = min(severities, key=lambda s: SEVERITY_ORDER[s]) if severities else "none"
        score = max(0, 100 - sum(SEVERITY_WEIGHT[s] for s in severities))

        data["_meta"] = {
            "file": path.name,
            "ageDays": age_days,
            "stale": stale,
            "severity": worst,
            "score": score,
        }
        devices.append(data)

    devices = drop_superseded(devices)
    if demo and devices:
        # Demo mode: measure ages from the newest check-in, so sample data never goes stale
        times = [parse_time(d.get("collectedAt")) for d in devices]
        newest = max((t for t in times if t), default=now)
        for d, t in zip(devices, times):
            age = round((newest - t).total_seconds() / 86400, 1) if t else None
            d["_meta"]["ageDays"] = age
            d["_meta"]["stale"] = age is None or age > stale_days
    devices.sort(key=lambda d: (SEVERITY_ORDER[d["_meta"]["severity"]], d["_meta"]["score"], str(d.get("device", {}).get("hostname", "")).lower()))
    return devices, errors


def get(d, *keys):
    for k in keys:
        if not isinstance(d, dict):
            return None
        d = d.get(k)
    return d


CSV_COLUMNS = [
    ("Hostname", ("device", "hostname")), ("Platform", ("collector", "platform")),
    ("Collected", ("collectedAt",)), ("Score", ("_meta", "score")), ("Status", ("_meta", "severity")),
    ("Manufacturer", ("device", "manufacturer")), ("Model", ("device", "model")), ("Serial", ("device", "serialNumber")),
    ("OS", ("os", "name")), ("OS Version", ("os", "version")), ("Build", ("os", "build")),
    ("CPU", ("hardware", "cpu")), ("RAM GB", ("hardware", "ramGB")), ("Firmware Age (yrs)", ("hardware", "firmwareAgeYears")),
    ("Disk GB", ("storage", "sizeGB")), ("Disk Free %", ("storage", "freePct")), ("Disk Type", ("storage", "type")), ("Disk Health", ("storage", "health")),
    ("Encrypted", ("security", "encryption", "enabled")), ("Firewall On", ("security", "firewall", "enabled")),
    ("Antivirus On", ("security", "antivirus", "enabled")), ("AV Up To Date", ("security", "antivirus", "upToDate")),
    ("Screen Lock", ("security", "screenLock", "enabled")), ("Lock Minutes", ("security", "screenLock", "timeoutMinutes")),
    ("Auto Login", ("security", "autoLogin", "enabled")), ("Pending Updates", ("updates", "pendingCount")),
    ("Days Since Update", ("updates", "daysSinceUpdate")), ("Admin Count", ("admins", "count")),
    ("Battery %", ("battery", "healthPct")), ("Uptime Days", ("uptime", "days")),
    ("User", ("user", "current")), ("IP", ("network", "ip")), ("MAC", ("network", "mac")),
]


def devices_csv(devices):
    out = io.StringIO()
    writer = csv.writer(out)
    writer.writerow([c for c, _ in CSV_COLUMNS] + ["Admins", "Top Apps", "Flags"])
    for d in devices:
        row = []
        for _, path in CSV_COLUMNS:
            v = get(d, *path)
            row.append("Yes" if v is True else "No" if v is False else "" if v is None else v)
        row.append("; ".join(get(d, "admins", "accounts") or []))
        row.append("; ".join(a.get("name", "") for a in (get(d, "topApps", "apps") or []) if isinstance(a, dict)))
        row.append("; ".join(d.get("flags") or []))
        writer.writerow(row)
    return out.getvalue()


# --- Checking this computer ---------------------------------------------------
def collector_command(data_dir):
    """The collector for this computer, or None if there isn't one. Nothing here comes from the browser."""
    if sys.platform == "win32":
        script = COLLECTORS_DIR / "windows" / "Invoke-HealthCheck.ps1"
        cmd = ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
               "-File", str(script), "-OutputDir", str(data_dir)]
    else:
        script = COLLECTORS_DIR / ("mac" if sys.platform == "darwin" else "linux") / "health-check.sh"
        cmd = ["bash", str(script), "-o", str(data_dir)]
    return cmd if script.is_file() else None


class CheckRunner:
    """Runs this computer's collector in the background, one run at a time."""

    def __init__(self, command, timeout=CHECK_TIMEOUT):
        self.command = command
        self.timeout = timeout
        self.lock = threading.Lock()
        self.state = {"running": False, "startedAt": None, "ok": None, "message": None, "file": None}

    def start(self):
        with self.lock:
            if self.state["running"]:
                return False
            self.state = {"running": True, "startedAt": datetime.now(timezone.utc).isoformat(),
                          "ok": None, "message": None, "file": None}
        threading.Thread(target=self._run, daemon=True).start()
        return True

    def status(self):
        with self.lock:
            return dict(self.state)

    def _run(self):
        try:
            ok, message, name = self._execute()
        except Exception as exc:  # always report back, or the page would wait forever
            ok, message, name = False, f"Couldn't start the check: {exc}", None
        with self.lock:
            self.state.update(running=False, ok=ok, message=message, file=name)

    def _execute(self):
        # Own process group, so a timeout also stops whatever the collector started
        options = {"creationflags": subprocess.CREATE_NO_WINDOW} if os.name == "nt" else {"start_new_session": True}
        proc = subprocess.Popen(self.command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, **options)
        try:
            out, err = proc.communicate(timeout=self.timeout)
        except subprocess.TimeoutExpired:
            if os.name == "nt":
                subprocess.run(["taskkill", "/F", "/T", "/PID", str(proc.pid)], capture_output=True)
            else:
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
            return False, f"The check was stopped because it took longer than {self.timeout // 60} minutes.", None
        text = out.decode("utf-8", errors="replace")
        saved = re.search(r"Saved to:\s*(.+?\.json)", re.sub(r"[\r\n]", "", text))
        if proc.returncode != 0 or not saved:
            detail = err.decode("utf-8", errors="replace").strip() or "It didn't say why."
            return False, f"The check didn't finish. {detail[:600]}", None
        return True, "Check finished.", re.split(r"[\\/]", saved.group(1))[-1]


# --- HTTP handler ------------------------------------------------------------
class Handler(BaseHTTPRequestHandler):
    server_version = f"ITHealthKit/{VERSION}"

    def log_message(self, fmt, *args):
        if self.server.verbose:
            sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def send_body(self, status, body, content_type, extra_headers=None):
        data = body.encode("utf-8") if isinstance(body, str) else body
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:")
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def send_json(self, obj, status=HTTPStatus.OK):
        self.send_body(status, json.dumps(obj, default=str), "application/json; charset=utf-8")

    def do_GET(self):
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
            return self.serve_static("index.html")
        if path in ("/report", "/report.html"):
            return self.serve_static("report.html")
        if path.startswith("/static/"):
            return self.serve_static(path[len("/static/"):])
        if path == "/api/devices":
            devices, errors = load_devices(self.server.data_dir, self.server.stale_days, self.server.demo)
            return self.send_json({
                "version": VERSION,
                "generatedAt": datetime.now(timezone.utc).isoformat(),
                "dataDir": str(self.server.data_dir),
                "staleDays": self.server.stale_days,
                "devices": devices,
                "errors": errors,
            })
        if path == "/api/flags":
            return self.send_json({code: {"severity": s, "title": t, "why": w, "fix": f} for code, (s, t, w, f) in FLAGS.items()})
        if path == "/api/config":
            conf = self.server.data_dir / "checks.conf"
            return self.send_json({
                "path": str(conf),
                "exists": conf.is_file(),
                "values": read_config(conf),
                "modules": [{"key": k, "label": l, "description": d} for k, l, d in MODULES],
                "thresholds": [{"key": k, "default": dv, "label": l, "min": mn, "max": mx} for k, dv, l, mn, mx in THRESHOLDS],
                "canEdit": self.can_edit(),
            })
        if path == "/api/run":
            return self.send_json(self.run_status())
        if path == "/api/export.csv":
            devices, _ = load_devices(self.server.data_dir, self.server.stale_days, self.server.demo)
            name = f"it-health-{datetime.now().strftime('%Y-%m-%d')}.csv"
            return self.send_body(HTTPStatus.OK, devices_csv(devices), "text/csv; charset=utf-8",
                                  {"Content-Disposition": f'attachment; filename="{name}"'})
        self.send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)

    def is_local(self):
        """True for this computer's own browser. Checking the Host header as well stops a website
        from pointing its own name at this computer to get past the browser's cross-site rules."""
        host = re.sub(r":\d+$", "", self.headers.get("Host") or "").lower()
        return (self.client_address[0] in ("127.0.0.1", "::1", "::ffff:127.0.0.1")
                and host in ("localhost", "127.0.0.1", "[::1]"))

    def can_edit(self):
        return self.server.allow_remote_settings or self.is_local()

    def run_status(self):
        """Whether this browser may start a check, plus the latest run. Only this computer sees details."""
        runner = self.server.runner
        if not self.is_local() or runner is None:
            return {"available": False, "running": False, "firstUse": False}
        first = (not (self.server.data_dir / "checks.conf").is_file()
                 and len(list(self.server.data_dir.glob("*.json"))) <= 1)
        return {"available": True, "firstUse": first, **runner.status()}

    def start_run(self):
        if self.headers.get("X-IHK-Request") != "1":
            return self.send_json({"error": "Missing request header"}, HTTPStatus.FORBIDDEN)
        if not self.is_local():
            return self.send_json({"error": "A check can only be started on the computer running the dashboard"}, HTTPStatus.FORBIDDEN)
        if self.server.runner is None:
            return self.send_json({"error": "Checks aren't available here (demo mode, or the collectors folder is missing)"}, HTTPStatus.CONFLICT)
        if not self.server.runner.start():
            return self.send_json({"error": "A check is already running"}, HTTPStatus.CONFLICT)
        return self.send_json(self.run_status(), HTTPStatus.ACCEPTED)

    def do_POST(self):
        path = urlparse(self.path).path
        if path == "/api/run":
            return self.start_run()
        if path != "/api/config":
            return self.send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)
        # Custom header blocks cross-site form posts (browsers won't send it cross-origin without a preflight we never approve)
        if self.headers.get("X-IHK-Request") != "1":
            return self.send_json({"error": "Missing request header"}, HTTPStatus.FORBIDDEN)
        if not self.can_edit():
            return self.send_json({"error": "Settings can only be changed on the computer running the server"}, HTTPStatus.FORBIDDEN)
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if length > 65536:
                raise ValueError("Request too large")
            body = json.loads(self.rfile.read(length).decode("utf-8"))
            incoming = body.get("values", {})
            values = read_config(self.server.data_dir / "checks.conf")
            limits = {k: (0, 1) for k, _, _ in MODULES}
            limits.update({k: (mn, mx) for k, _, _, mn, mx in THRESHOLDS})
            for key, val in incoming.items():
                if key not in limits:
                    raise ValueError(f"Unknown setting: {key}")
                ival = int(val)
                lo, hi = limits[key]
                if not lo <= ival <= hi:
                    raise ValueError(f"{key} must be between {lo} and {hi}")
                values[key] = ival
            self.server.data_dir.mkdir(parents=True, exist_ok=True)
            write_config(self.server.data_dir / "checks.conf", values)
        except (ValueError, TypeError, json.JSONDecodeError) as exc:
            return self.send_json({"error": str(exc)}, HTTPStatus.BAD_REQUEST)
        except OSError as exc:
            return self.send_json({"error": f"Couldn't save settings: {exc}"}, HTTPStatus.INTERNAL_SERVER_ERROR)
        self.send_json({"ok": True, "values": values})

    def serve_static(self, name):
        target = (STATIC_DIR / name).resolve()
        if STATIC_DIR not in target.parents or not target.is_file():
            return self.send_json({"error": "Not found"}, HTTPStatus.NOT_FOUND)
        types = {".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8",
                 ".js": "application/javascript; charset=utf-8", ".svg": "image/svg+xml"}
        self.send_body(HTTPStatus.OK, target.read_bytes(), types.get(target.suffix, "application/octet-stream"))


class Server(ThreadingHTTPServer):
    # On Windows, address reuse would let two dashboards share one port without an error
    allow_reuse_address = os.name != "nt"
    daemon_threads = True


def already_serving(port, data_dir):
    """True if a dashboard for the same folder is already open on this port."""
    try:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        conn.request("GET", "/api/config")
        res = conn.getresponse()
        return (res.getheader("Server", "").startswith("ITHealthKit/")
                and json.loads(res.read()).get("path") == str(data_dir / "checks.conf"))
    except (OSError, ValueError, http.client.HTTPException):
        return False


def open_server(host, port, data_dir):
    """Listen on the given port. With no port given, use the first free one from 8080 up.
    Returns (server, port), where server is None if this dashboard is already open."""
    for candidate in ([port] if port is not None else range(DEFAULT_PORT, DEFAULT_PORT + 10)):
        try:
            return Server((host, candidate), Handler), candidate
        except OSError as exc:
            if exc.errno not in (errno.EADDRINUSE, errno.EACCES):
                raise
            if already_serving(candidate, data_dir):
                return None, candidate
    sys.exit(f"Port {port if port is not None else DEFAULT_PORT} is being used by another program. Try a different one, such as --port 8090.")


def main():
    parser = argparse.ArgumentParser(description="IT Health Kit dashboard server")
    parser.add_argument("--data", default="health-data", help="Folder the collectors write to (default: ./health-data)")
    parser.add_argument("--host", default="127.0.0.1", help="Address to listen on (default: 127.0.0.1, this computer only)")
    parser.add_argument("--port", type=int, help="Port (default: 8080, or the next free one)")
    parser.add_argument("--stale-days", type=int, default=30, help="Mark devices stale after this many days without a check-in")
    parser.add_argument("--allow-remote-settings", action="store_true", help="Let other computers change settings (off by default)")
    parser.add_argument("--open", action="store_true", help="Open the dashboard in your browser")
    parser.add_argument("--verbose", action="store_true", help="Log every request")
    parser.add_argument("--demo", action="store_true", help="Treat the newest file as 'now' (for the sample data)")
    args = parser.parse_args()

    data_dir = Path(args.data).expanduser().resolve()
    httpd, port = open_server(args.host, args.port, data_dir)
    url = f"http://{'localhost' if args.host in ('127.0.0.1', '0.0.0.0', '::') else args.host}:{port}/"
    if httpd is None:
        print(f"The dashboard is already open at {url}")
        if args.open:
            webbrowser.open(url)
        return
    httpd.data_dir = data_dir
    httpd.stale_days = args.stale_days
    httpd.allow_remote_settings = args.allow_remote_settings
    httpd.verbose = args.verbose
    httpd.demo = args.demo
    command = None if args.demo else collector_command(data_dir)
    httpd.runner = CheckRunner(command) if command else None

    print(f"IT Health Kit {VERSION}")
    print(f"  Reading:   {httpd.data_dir}")
    print(f"  Dashboard: {url}")
    print("  Keep this window open while you use it. Press Ctrl+C to stop.")
    if args.open:
        threading.Timer(0.5, lambda: webbrowser.open(url)).start()
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")


if __name__ == "__main__":
    main()
