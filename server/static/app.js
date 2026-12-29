/* IT Health Kit dashboard */
"use strict";

const { esc, get } = IHK;
const state = { data: null, sort: { key: "severity", dir: 1 }, config: null, run: { available: false }, checking: false };
const $ = (id) => document.getElementById(id);

/* ---------- Tabs ---------- */
document.querySelectorAll("nav.tabs button").forEach((btn) => {
  btn.addEventListener("click", () => showView(btn.dataset.view));
});
function showView(name) {
  document.querySelectorAll("nav.tabs button").forEach((b) => b.classList.toggle("active", b.dataset.view === name));
  document.querySelectorAll(".view").forEach((v) => v.classList.toggle("active", v.id === `view-${name}`));
  if (name === "settings" && !state.config) loadSettings();
  updateCheckButton(name);
}

/* ---------- Load ---------- */
async function refresh() {
  $("source").textContent = "Loading…";
  try {
    state.data = await IHK.load();
    $("source").textContent = `Reading ${state.data.dataDir} · updated ${new Date().toLocaleTimeString()}`;
    renderErrors();
    renderOverview();
    renderFlagFilter();
    renderDevices();
  } catch (err) {
    $("source").textContent = "Couldn't load data";
    $("errors").innerHTML = `<div class="banner">Couldn't reach the server: ${esc(err.message)}</div>`;
  }
}
$("refresh").addEventListener("click", refresh);

function renderErrors() {
  const errs = state.data.errors || [];
  $("errors").innerHTML = errs.length
    ? `<div class="banner"><strong>${errs.length} file(s) couldn't be read:</strong> ${errs.map((e) => `${esc(e.file)} (${esc(e.error)})`).join(", ")}</div>`
    : "";
}

/* ---------- Overview ---------- */
function renderOverview() {
  const { devices, flags } = state.data;
  if (!devices.length) {
    $("tiles").innerHTML = "";
    $("issues").innerHTML = `<div class="empty">No devices yet.<br><br>${state.run.available ? 'Click <strong>Check this computer</strong> to add this one. For others, run' : "Run"} a collector on each computer with <code>-o "${esc(state.data.dataDir)}"</code>, then click Refresh.</div>`;
    $("platforms").innerHTML = $("osversions").innerHTML = '<span class="muted">No data</span>';
    return;
  }
  const s = IHK.summary(devices);
  $("tiles").innerHTML = [
    tile("Devices", s.total, "reporting in"),
    tile("Healthy", s.healthy, `${Math.round((s.healthy / s.total) * 100)}% of fleet`, "ok"),
    tile("High priority", s.high, "need action soon", s.high ? "high" : ""),
    tile("Need attention", s.attention, "any open issue"),
    tile("Stale", s.stale, `no check-in for ${state.data.staleDays}+ days`, s.stale ? "stale" : ""),
    tile("Average score", s.avgScore ?? "–", "out of 100"),
  ].join("");

  const list = IHK.issues(devices, flags);
  $("issues").innerHTML = list.length
    ? list.map((i) => `
      <div class="issue" data-flag="${esc(i.code)}" tabindex="0">
        <div class="count"><span class="chip ${esc(i.info.severity)}">${i.devices.length}</span></div>
        <div>
          <div class="issue-title">${esc(i.info.title)}</div>
          <div class="why">${esc(i.info.why)} <strong>Fix:</strong> ${esc(i.info.fix)}</div>
        </div>
      </div>`).join("")
    : '<div class="empty">No open issues. Nice work.</div>';
  document.querySelectorAll(".issue").forEach((el) => {
    const go = () => { $("filter-flag").value = el.dataset.flag; showView("devices"); renderDevices(); };
    el.addEventListener("click", go);
    el.addEventListener("keydown", (e) => { if (e.key === "Enter") go(); });
  });

  $("platforms").innerHTML = bars(IHK.countBy(devices, IHK.platform), s.total);
  $("osversions").innerHTML = bars(IHK.countBy(devices, IHK.osLabel).slice(0, 8), s.total);
}
function tile(label, value, sub, cls = "") {
  return `<div class="tile ${cls}"><div class="label">${esc(label)}</div><div class="value">${esc(value)}</div><div class="sub">${esc(sub)}</div></div>`;
}
function bars(rows, total) {
  return rows.map(([k, n]) => `
    <div class="bar-row"><span title="${esc(k)}" style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(k)}</span>
    <div class="bar"><span style="width:${Math.max(4, (n / total) * 100)}%"></span></div><span class="num">${n}</span></div>`).join("");
}

/* ---------- Devices ---------- */
function renderFlagFilter() {
  const sel = $("filter-flag"), current = sel.value;
  const codes = IHK.issues(state.data.devices, state.data.flags);
  sel.innerHTML = '<option value="">Any issue</option>' + codes.map((i) => `<option value="${esc(i.code)}">${esc(i.info.title)} (${i.devices.length})</option>`).join("");
  sel.value = codes.some((i) => i.code === current) ? current : "";
}
["search", "filter-platform", "filter-status", "filter-flag"].forEach((id) => $(id).addEventListener("input", renderDevices));
document.querySelectorAll("th[data-sort]").forEach((th) => th.addEventListener("click", () => {
  const key = th.dataset.sort;
  state.sort = { key, dir: state.sort.key === key ? -state.sort.dir : 1 };
  renderDevices();
}));

function sortValue(d, key) {
  switch (key) {
    case "severity": return IHK.SEV_ORDER[d._meta.severity] * 1000 + d._meta.score;
    case "hostname": return IHK.hostname(d).toLowerCase();
    case "user": return String(get(d, "user.current") || "").toLowerCase();
    case "os": return IHK.osLabel(d).toLowerCase();
    case "model": return String(get(d, "device.model") || "").toLowerCase();
    case "age": return d._meta.ageDays ?? 1e9;
    case "score": return d._meta.score;
    default: return 0;
  }
}

function renderDevices() {
  if (!state.data) return;
  const q = $("search").value.trim().toLowerCase();
  const plat = $("filter-platform").value, status = $("filter-status").value, flag = $("filter-flag").value;
  let rows = state.data.devices.filter((d) => {
    if (plat && get(d, "collector.platform") !== plat) return false;
    if (status === "stale" && !d._meta.stale) return false;
    if (status && status !== "stale" && d._meta.severity !== status) return false;
    if (flag && !(d.flags || []).includes(flag)) return false;
    if (q) {
      const hay = [IHK.hostname(d), get(d, "user.current"), get(d, "device.model"), get(d, "device.serialNumber"), IHK.osLabel(d),
        get(d, "network.ip"), ...(get(d, "topApps.apps") || []).map((a) => a.name)].join(" ").toLowerCase();
      if (!hay.includes(q)) return false;
    }
    return true;
  });
  const { key, dir } = state.sort;
  rows.sort((a, b) => { const x = sortValue(a, key), y = sortValue(b, key); return (x > y ? 1 : x < y ? -1 : 0) * dir; });

  $("device-rows").innerHTML = rows.length ? rows.map((d, i) => {
    const sev = d._meta.severity;
    const flagsHtml = IHK.sortFlags(d.flags, state.data.flags).map((f) => {
      const info = state.data.flags[f] || { severity: "low", title: f };
      return `<span class="chip ${esc(info.severity)}" title="${esc(info.why || "")}">${esc(info.title)}</span>`;
    }).join("") || '<span class="chip ok">No issues</span>';
    return `<tr data-file="${esc(d._meta.file)}">
      <td><span class="dot ${esc(sev)}"></span>${esc(IHK.SEV_LABEL[sev])}${d._meta.stale ? ' <span class="chip stale">Stale</span>' : ""}</td>
      <td><strong>${esc(IHK.hostname(d))}</strong><div class="muted">${esc(IHK.platform(d))}</div></td>
      <td>${esc(get(d, "user.current") || "–")}</td>
      <td>${esc(IHK.osLabel(d) || "–")}</td>
      <td>${esc(get(d, "device.model") || "–")}</td>
      <td>${esc(IHK.ago(d._meta.ageDays))}</td>
      <td class="num score">${d._meta.score}</td>
      <td>${flagsHtml}</td>
    </tr>`;
  }).join("") : '<tr><td colspan="8" class="muted" style="text-align:center;padding:24px">No devices match these filters.</td></tr>';
  $("device-count").textContent = `Showing ${rows.length} of ${state.data.devices.length} devices.`;
  document.querySelectorAll("#device-rows tr[data-file]").forEach((tr) => tr.addEventListener("click", () => openDevice(tr.dataset.file)));
}

/* ---------- Device detail ---------- */
function kv(pairs) {
  const rows = pairs.filter(([, v]) => v !== undefined).map(([k, v]) => `<dt>${esc(k)}</dt><dd>${v === null || v === "" ? '<span class="muted">Unknown</span>' : v}</dd>`);
  return rows.length ? `<dl class="kv">${rows.join("")}</dl>` : "";
}
const t = (v, suffix = "") => (v === null || v === undefined || v === "" ? null : esc(v) + suffix);

function openDevice(file) {
  const d = state.data.devices.find((x) => x._meta.file === file);
  if (!d) return;
  $("drawer-title").textContent = IHK.hostname(d);
  $("drawer-sub").textContent = `${IHK.platform(d)} · checked in ${IHK.ago(d._meta.ageDays).toLowerCase()} · score ${d._meta.score}/100`;
  const sec = d.security || {};
  let html = "";

  const flags = IHK.sortFlags(d.flags, state.data.flags);
  html += `<h3>Issues</h3>` + (flags.length ? flags.map((f) => {
    const info = state.data.flags[f] || { severity: "low", title: f, why: "", fix: "" };
    return `<div class="flag-detail ${esc(info.severity)}"><strong>${esc(info.title)}</strong> <span class="chip ${esc(info.severity)}">${esc(info.severity)}</span><div class="muted">${esc(info.why)}</div><div class="fix"><strong>Fix:</strong> ${esc(info.fix)}</div></div>`;
  }).join("") : '<p><span class="chip ok">No issues found</span></p>');

  html += `<h3>Device</h3>` + kv([
    ["Manufacturer", t(get(d, "device.manufacturer"))], ["Model", t(get(d, "device.model"))],
    ["Model ID", t(get(d, "device.modelIdentifier"))], ["Serial number", t(get(d, "device.serialNumber"))],
    ["OS", t(IHK.osLabel(d))], ["Build", t(get(d, "os.build"))],
    ["CPU", t(get(d, "hardware.cpu"))], ["Cores", t(get(d, "hardware.cpuCores"))], ["Memory", t(get(d, "hardware.ramGB"), " GB")],
    ["Firmware date", t(get(d, "hardware.firmwareDate"))], ["Firmware age", t(get(d, "hardware.firmwareAgeYears"), " years")],
    ["Current user", t(get(d, "user.current"))],
  ]);

  if (d.storage) html += `<h3>Storage</h3>` + kv([
    ["Size", t(d.storage.sizeGB, " GB")], ["Free", d.storage.freeGB === null ? null : `${esc(d.storage.freeGB)} GB (${esc(d.storage.freePct)}%)`],
    ["Type", t(d.storage.type)], ["Health", t(d.storage.health)]]);

  if (Object.keys(sec).length) html += `<h3>Security</h3>` + kv([
    ...(sec.encryption ? [["Disk encrypted", `${IHK.yesNo(sec.encryption.enabled)} ${esc(sec.encryption.method || "")} ${sec.encryption.detail ? `<span class="muted">${esc(sec.encryption.detail)}</span>` : ""}`]] : []),
    ...(sec.firewall ? [["Firewall on", `${IHK.yesNo(sec.firewall.enabled)} <span class="muted">${esc(sec.firewall.detail || "")}</span>`]] : []),
    ...(sec.antivirus ? [["Antivirus on", `${IHK.yesNo(sec.antivirus.enabled)} <span class="muted">${esc((sec.antivirus.products || []).join(", "))}</span>`], ["Definitions current", IHK.yesNo(sec.antivirus.upToDate)]] : []),
    ...(sec.screenLock ? [["Screen lock", `${IHK.yesNo(sec.screenLock.enabled)} ${sec.screenLock.timeoutMinutes != null ? `after ${esc(sec.screenLock.timeoutMinutes)} min` : ""} <span class="muted">${esc(sec.screenLock.source || "")}</span>`]] : []),
    ...(sec.autoLogin ? [["Automatic login", IHK.yesNo(sec.autoLogin.enabled, false)]] : []),
  ]);

  if (d.updates) html += `<h3>Updates</h3>` + kv([
    ["Pending updates", t(d.updates.pendingCount)], ["Last installed", t(d.updates.lastInstalled)], ["Days since update", t(d.updates.daysSinceUpdate)]]);

  if (d.admins) html += `<h3>Admin accounts (${esc(d.admins.count ?? "?")})</h3>` +
    ((d.admins.accounts || []).length ? `<ul class="applist">${d.admins.accounts.map((a) => `<li>${esc(a)}</li>`).join("")}</ul>` : '<p class="muted">None found</p>');

  if (d.topApps) {
    const apps = d.topApps.apps || [];
    html += `<h3>Top apps</h3><p class="muted">${esc(d.topApps.method || "")}</p>` + (apps.length
      ? `<table><thead><tr><th>App</th><th>Uses</th><th>Last used</th></tr></thead><tbody>${apps.map((a) =>
        `<tr><td>${esc(a.name)}</td><td class="num">${esc(a.uses ?? (a.cpuMinutes != null ? `${a.cpuMinutes} CPU min` : "–"))}</td><td>${esc(a.lastUsed || "–")}</td></tr>`).join("")}</tbody></table>`
      : "");
  }

  html += `<h3>Other</h3>` + kv([
    ...(d.battery ? [["Battery", d.battery.present ? `${esc(d.battery.healthPct ?? "?")}% health${d.battery.cycles != null ? `, ${esc(d.battery.cycles)} cycles` : ""}` : '<span class="muted">No battery</span>']] : []),
    ...(d.uptime ? [["Uptime", t(d.uptime.days, " days")], ["Last boot", t(d.uptime.lastBoot)]] : []),
    ...(d.network ? [["IP address", t(d.network.ip)], ["MAC address", t(d.network.mac)]] : []),
    ["Checks run", t((d.checksRun || []).join(", "))], ["Collector", t(`${get(d, "collector.version") || "?"} (${d._meta.file})`)],
  ]);

  const raw = { ...d }; delete raw._meta;
  html += `<details><summary class="muted" style="cursor:pointer;margin-top:12px">Raw data</summary><pre class="raw">${esc(JSON.stringify(raw, null, 2))}</pre></details>`;

  $("drawer-body").innerHTML = html;
  $("drawer").classList.add("open"); $("drawer-bg").classList.add("open");
  $("drawer").setAttribute("aria-hidden", "false");
  $("drawer-close").focus();
}
function closeDrawer() {
  $("drawer").classList.remove("open"); $("drawer-bg").classList.remove("open");
  $("drawer").setAttribute("aria-hidden", "true");
}
$("drawer-close").addEventListener("click", closeDrawer);
$("drawer-bg").addEventListener("click", closeDrawer);
document.addEventListener("keydown", (e) => { if (e.key === "Escape") closeDrawer(); });

/* ---------- Settings ---------- */
async function loadSettings() {
  try {
    state.config = await IHK.fetchJSON("/api/config");
  } catch (err) {
    $("modules").innerHTML = `<div class="banner">${esc(err.message)}</div>`;
    return;
  }
  const c = state.config;
  $("modules").innerHTML = c.modules.map((m) => `
    <div class="setting">
      <div><strong>${esc(m.label)}</strong><div class="desc">${esc(m.description)}</div></div>
      <label class="switch"><input type="checkbox" data-key="${esc(m.key)}" ${c.values[m.key] ? "checked" : ""} ${c.canEdit ? "" : "disabled"} aria-label="${esc(m.label)}"><span></span></label>
    </div>`).join("");
  $("thresholds").innerHTML = c.thresholds.map((th) => `
    <div class="setting">
      <div><strong>${esc(th.label)}</strong><div class="desc">Default ${esc(th.default)}</div></div>
      <input type="number" data-key="${esc(th.key)}" value="${esc(c.values[th.key])}" min="${th.min}" max="${th.max}" ${c.canEdit ? "" : "disabled"} aria-label="${esc(th.label)}">
    </div>`).join("");
  if (state.checking) return;
  setStatus(c.canEdit
    ? state.run.firstUse ? "Choose what to check and set your limits, then run your first check." : (c.exists ? `Editing ${c.path}` : `No checks.conf in the shared folder yet. Saving creates ${c.path}`)
    : "Settings can only be changed on the computer running the server.");
  $("save").disabled = !c.canEdit;
}
function setStatus(text, isError = false) {
  $("save-status").textContent = text;
  $("save-status").classList.toggle("error", isError);
}
/* Save the form. Returns true if it worked. */
async function saveSettings() {
  if (!state.config) return false;
  const values = {};
  document.querySelectorAll("#modules input[data-key]").forEach((el) => { values[el.dataset.key] = el.checked ? 1 : 0; });
  for (const el of document.querySelectorAll("#thresholds input[data-key]")) {
    const n = Number(el.value);
    if (!Number.isInteger(n) || n < Number(el.min) || n > Number(el.max)) {
      setStatus(`${el.getAttribute("aria-label")} must be a whole number from ${el.min} to ${el.max}.`, true);
      el.focus();
      return false;
    }
    values[el.dataset.key] = n;
  }
  setStatus("Saving…");
  try {
    await IHK.fetchJSON("/api/config", { method: "POST", headers: { "Content-Type": "application/json", "X-IHK-Request": "1" }, body: JSON.stringify({ values }) });
    setStatus(`Saved to ${state.config.path}. Computers use the new settings on their next check.`);
    return true;
  } catch (err) {
    setStatus(`Couldn't save: ${err.message}`, true);
    return false;
  }
}
$("save").addEventListener("click", saveSettings);

/* ---------- Check this computer ---------- */
$("check").addEventListener("click", () => showView("settings"));
$("run").addEventListener("click", async () => {
  if (state.checking) return;
  setChecking(true);
  try {
    if (!(await saveSettings())) return setChecking(false);
    await IHK.fetchJSON("/api/run", { method: "POST", headers: { "X-IHK-Request": "1" } });
  } catch (err) {
    setChecking(false);
    return setStatus(`Couldn't start the check: ${err.message}`, true);
  }
  watchCheck();
});

/* The header button leads to Settings, so it has no use while Settings is open. */
function updateCheckButton(view) {
  $("check").hidden = !state.run.available || view === "settings";
}

function setChecking(on) {
  state.checking = on;
  $("run").disabled = $("save").disabled = on;
  $("run").textContent = on ? "Checking…" : "Save and check this computer";
  $("check").textContent = on ? "Checking…" : "Check this computer";
}

async function watchCheck() {
  setChecking(true);
  const started = Date.now();
  let run, misses = 0;
  do {
    setStatus(`Checking this computer… ${Math.round((Date.now() - started) / 1000)}s. Looking for updates can take a minute or more.`);
    await new Promise((resolve) => setTimeout(resolve, 1000));
    try { run = await IHK.fetchJSON("/api/run"); misses = 0; } catch (err) {
      run = { running: true };
      if (++misses >= 5) {
        setChecking(false);
        return setStatus("Lost contact with the dashboard. Is its window still open?", true);
      }
    }
  } while (run.running);
  setChecking(false);
  if (!run.ok) return setStatus(run.message || "The check didn't finish.", true);
  state.run = run;
  setStatus("Check finished.");
  await refresh();
  ["search", "filter-platform", "filter-status", "filter-flag"].forEach((id) => { $(id).value = ""; });
  renderDevices();
  showView("devices");
  openDevice(run.file);
}

(async () => {
  try { state.run = await IHK.fetchJSON("/api/run"); } catch (err) { /* refresh() reports connection problems */ }
  $("run").hidden = !state.run.available;
  updateCheckButton("overview");
  if (!state.run.available) $("save").classList.add("primary");
  await refresh();
  if (state.run.running) { showView("settings"); watchCheck(); }
  else if (state.run.firstUse) showView("settings");
})();
