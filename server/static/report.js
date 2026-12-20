/* Monthly IT Health Report: a plain-English summary for owners and managers. */
"use strict";

(async () => {
  const { esc, get } = IHK;
  const el = document.getElementById("report");
  document.getElementById("print").addEventListener("click", () => window.print());

  let data;
  try {
    data = await IHK.load();
  } catch (err) {
    el.innerHTML = `<p>Couldn't load data: ${esc(err.message)}</p>`;
    return;
  }

  const { devices, flags } = data;
  const now = new Date();
  const month = now.toLocaleDateString(undefined, { month: "long", year: "numeric" });
  const s = IHK.summary(devices);
  const issues = IHK.issues(devices, flags);
  const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;

  if (!devices.length) {
    el.innerHTML = `<h1>Monthly IT Health Report</h1><p>No devices have reported in yet. Run the collectors, then reload this page.</p>`;
    return;
  }

  const grade = s.avgScore >= 90 ? ["Strong", "s-none"] : s.avgScore >= 75 ? ["Fair", "s-low"] : s.avgScore >= 50 ? ["Needs work", "s-medium"] : ["At risk", "s-high"];
  const highIssues = issues.filter((i) => i.info.severity === "high");

  // Headline sentence in plain English
  let headline = `${s.healthy} of ${plural(s.total, "computer")} ${s.healthy === 1 ? "has" : "have"} no open issues.`;
  if (s.high) headline += ` ${plural(s.high, "computer")} ${s.high === 1 ? "needs" : "need"} attention soon, mainly for: ${highIssues.slice(0, 3).map((i) => i.info.title.toLowerCase()).join(", ")}.`;
  else if (s.attention) headline += " Nothing urgent; the remaining items are routine maintenance.";
  else headline += " Everything checked out.";
  if (s.stale) headline += ` ${plural(s.stale, "computer")} hasn't checked in for over ${data.staleDays} days, so ${s.stale === 1 ? "its" : "their"} information may be out of date.`;

  const sevName = { high: "Do this first", medium: "Plan this month", low: "Keep an eye on" };
  const actionsHtml = issues.length ? issues.map((i) => `
    <div class="action ${esc(i.info.severity)}">
      <div class="sev">${esc(sevName[i.info.severity] || i.info.severity)}</div>
      <h3>${esc(i.info.title)} (${plural(i.devices.length, "computer")})</h3>
      <div>${esc(i.info.why)} <strong>What to do:</strong> ${esc(i.info.fix)}</div>
      <div class="devices">Affected: ${i.devices.map((d) => esc(IHK.hostname(d))).join(", ")}</div>
    </div>`).join("") : '<p class="good">No issues found this month.</p>';

  // Replacement planning: aging, low memory, worn batteries, unsupported OS
  const planFlags = ["OS_UNSUPPORTED", "OLD_HARDWARE", "LOW_RAM", "BATTERY_WORN", "DISK_HEALTH"];
  const planning = devices.filter((d) => (d.flags || []).some((f) => planFlags.includes(f)));
  const planningHtml = planning.length ? `
    <table><thead><tr><th>Computer</th><th>Model</th><th>Age</th><th>Memory</th><th>Reason</th></tr></thead><tbody>
    ${planning.map((d) => `<tr><td>${esc(IHK.hostname(d))}</td><td>${esc(get(d, "device.model") || "–")}</td>
      <td>${get(d, "hardware.firmwareAgeYears") != null ? esc(get(d, "hardware.firmwareAgeYears")) + " yrs" : "–"}</td>
      <td>${get(d, "hardware.ramGB") != null ? esc(get(d, "hardware.ramGB")) + " GB" : "–"}</td>
      <td>${(d.flags || []).filter((f) => planFlags.includes(f)).map((f) => esc((flags[f] || { title: f }).title)).join("; ")}</td></tr>`).join("")}
    </tbody></table>` : '<p class="good">No computers need replacement planning right now.</p>';

  const fleetHtml = `
    <table><thead><tr><th>Computer</th><th>User</th><th>System</th><th>Last check-in</th><th>Score</th><th>Status</th></tr></thead><tbody>
    ${devices.map((d) => `<tr><td>${esc(IHK.hostname(d))}</td><td>${esc(get(d, "user.current") || "–")}</td>
      <td>${esc(IHK.osLabel(d) || IHK.platform(d))}</td><td>${esc(IHK.ago(d._meta.ageDays))}</td>
      <td>${d._meta.score}</td><td class="s-${esc(d._meta.severity)}">${esc(IHK.SEV_LABEL[d._meta.severity])}${d._meta.stale ? " (stale)" : ""}</td></tr>`).join("")}
    </tbody></table>`;

  const secRate = (path, good = true) => {
    const known = devices.filter((d) => get(d, path) !== null && get(d, path) !== undefined);
    if (!known.length) return "Not checked";
    const n = known.filter((d) => get(d, path) === good).length;
    return `${n} of ${known.length}`;
  };

  el.innerHTML = `
    <div class="org" contenteditable="true" spellcheck="false">Your Organization</div>
    <h1>Monthly IT Health Report</h1>
    <div class="meta">${esc(month)} · generated ${esc(now.toLocaleString())} · ${plural(s.total, "computer")}</div>

    <div class="headline">
      <div><div class="big">${s.avgScore}<small> / 100</small></div><div class="grade ${grade[1]}">${grade[0]}</div></div>
      <div>${esc(headline)}</div>
    </div>
    <div class="stats">
      <div class="stat"><b>${s.healthy}</b><span>Healthy</span></div>
      <div class="stat"><b class="${s.high ? "s-high" : ""}">${s.high}</b><span>Need action soon</span></div>
      <div class="stat"><b>${s.attention - s.high}</b><span>Routine items</span></div>
      <div class="stat"><b>${s.stale}</b><span>Not checking in</span></div>
    </div>

    <h2>Security at a glance</h2>
    <table><tbody>
      <tr><td>Disk encryption turned on</td><td>${esc(secRate("security.encryption.enabled"))}</td></tr>
      <tr><td>Firewall turned on</td><td>${esc(secRate("security.firewall.enabled"))}</td></tr>
      <tr><td>Antivirus active</td><td>${esc(secRate("security.antivirus.enabled"))}</td></tr>
      <tr><td>Screen locks when idle</td><td>${esc(secRate("security.screenLock.enabled"))}</td></tr>
      <tr><td>Automatic login turned off</td><td>${esc(secRate("security.autoLogin.enabled", false))}</td></tr>
    </tbody></table>

    <h2>Recommended actions</h2>
    ${actionsHtml}

    <h2>Replacement planning</h2>
    ${planningHtml}

    <h2>All computers</h2>
    ${fleetHtml}
    <p class="note">Score: each computer starts at 100 and loses 20 points per high-priority issue, 8 per medium, and 3 per low.</p>

    <footer>Generated by IT Health Kit ${esc(data.version)} from ${esc(data.dataDir)}</footer>`;
  document.title = `IT Health Report - ${month}`;
})();
