/* Shared helpers for the dashboard and the monthly report. */
"use strict";

const IHK = (() => {
  const PLATFORM = { windows: "Windows", macos: "macOS", linux: "Linux" };
  const SEV_ORDER = { high: 0, medium: 1, low: 2, none: 3 };
  const SEV_LABEL = { high: "High priority", medium: "Medium priority", low: "Low priority", none: "Healthy" };

  function esc(value) {
    return String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
  }

  async function fetchJSON(url, options) {
    const res = await fetch(url, options);
    const body = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(body.error || `${res.status} ${res.statusText}`);
    return body;
  }

  async function load() {
    const [data, flags] = await Promise.all([fetchJSON("/api/devices"), fetchJSON("/api/flags")]);
    return { ...data, flags };
  }

  function get(obj, path) {
    return path.split(".").reduce((o, k) => (o && typeof o === "object" ? o[k] : undefined), obj);
  }

  function hostname(d) { return get(d, "device.hostname") || d._meta.file.replace(/\.json$/, ""); }
  function platform(d) { return PLATFORM[get(d, "collector.platform")] || "Unknown"; }
  function osLabel(d) { return [String(get(d, "os.name") || "").replace(/^Microsoft /, ""), get(d, "os.version")].filter(Boolean).join(" "); }

  /* Order a device's flags highest severity first. */
  function sortFlags(list, flags) {
    return [...(list || [])].sort((a, b) => SEV_ORDER[(flags[a] || { severity: "low" }).severity] - SEV_ORDER[(flags[b] || { severity: "low" }).severity]);
  }

  function ago(days) {
    if (days === null || days === undefined) return "Unknown";
    if (days < 1 / 24) return "Just now";
    if (days < 1) return `${Math.round(days * 24)} h ago`;
    if (days < 2) return "Yesterday";
    return `${Math.round(days)} days ago`;
  }

  function yesNo(v, good = true) {
    if (v === null || v === undefined) return '<span class="muted">Unknown</span>';
    const ok = v === good;
    return `<span class="chip ${ok ? "ok" : "high"}">${v ? "Yes" : "No"}</span>`;
  }

  /* Count each flag across devices, ordered by severity then by how many devices have it. */
  function issues(devices, flags) {
    const counts = {};
    for (const d of devices) {
      for (const f of d.flags || []) {
        if (!counts[f]) counts[f] = [];
        counts[f].push(d);
      }
    }
    return Object.entries(counts)
      .map(([code, list]) => ({ code, devices: list, info: flags[code] || { severity: "low", title: code, why: "", fix: "" } }))
      .sort((a, b) => SEV_ORDER[a.info.severity] - SEV_ORDER[b.info.severity] || b.devices.length - a.devices.length);
  }

  function summary(devices) {
    const live = devices.filter((d) => !d._meta.stale);
    const scores = devices.map((d) => d._meta.score);
    return {
      total: devices.length,
      healthy: devices.filter((d) => d._meta.severity === "none" && !d._meta.stale).length,
      high: devices.filter((d) => d._meta.severity === "high").length,
      attention: devices.filter((d) => d._meta.severity !== "none").length,
      stale: devices.length - live.length,
      avgScore: scores.length ? Math.round(scores.reduce((a, b) => a + b, 0) / scores.length) : null,
    };
  }

  function countBy(devices, fn) {
    const out = {};
    for (const d of devices) { const k = fn(d) || "Unknown"; out[k] = (out[k] || 0) + 1; }
    return Object.entries(out).sort((a, b) => b[1] - a[1]);
  }

  return { sortFlags, PLATFORM, SEV_ORDER, SEV_LABEL, esc, fetchJSON, load, get, hostname, platform, osLabel, ago, yesNo, issues, summary, countBy };
})();
