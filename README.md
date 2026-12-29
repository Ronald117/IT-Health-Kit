# IT Health Kit

**A free, agentless IT health monitor for small offices.** Run a collector on each Windows, Mac, or Linux computer, point them all at one shared folder, and get a dashboard that shows which machines need attention, plus a monthly report a business owner can actually read.

No agents to install. No cloud account. No subscription. Built for 5–50 person offices, churches, nonprofits, and solo IT admins who need visibility but can't justify an RMM platform.

![Dashboard overview](docs/screenshots/overview.png)

---

## What it checks

Every check can be turned on or off, centrally or per run.

| Check | What it looks at | Flags it can raise |
|---|---|---|
| **Hardware** (always on) | Make, model, serial, OS and build, CPU, RAM, firmware age | `LOW_RAM`, `OLD_HARDWARE`, `OS_UNSUPPORTED` |
| **Storage** | Disk size, free space, SSD/HDD, drive health | `LOW_DISK`, `DISK_HEALTH` |
| **Encryption** | BitLocker / FileVault / LUKS | `NOT_ENCRYPTED` |
| **Firewall** | Windows Firewall (all profiles) / macOS firewall / ufw, firewalld, nftables | `FIREWALL_OFF` |
| **Antivirus** | Windows Security Center or Defender / XProtect + Gatekeeper / ClamAV and common EDR | `AV_OFF`, `AV_OUTDATED` |
| **OS updates** | Pending updates and days since the last install | `UPDATES_PENDING`, `UPDATES_STALE` |
| **Admin accounts** | Who has admin rights on each machine | `TOO_MANY_ADMINS` |
| **Screen lock** | Locks after inactivity, how fast, and whether auto-login is on | `NO_SCREEN_LOCK`, `SCREEN_LOCK_SLOW`, `AUTO_LOGIN` |
| **Top apps** | The most-used applications on each computer | — |
| **Battery / Uptime / Network** | Battery health, days since restart, IP and MAC | `BATTERY_WORN`, `LONG_UPTIME` |

Each flag comes with a plain-English explanation and a recommended fix. See [docs/schema.md](docs/schema.md) for the full list and data format.

## How it works

```
 Windows PC ──┐
 Mac        ──┼──► shared folder ──► dashboard server ──► browser
 Linux box  ──┘   (one JSON file      (Python, standard     • Overview
                   per computer)       library only)         • Devices
                        ▲                                    • Settings
                        └──── checks.conf ◄──── saved here   • Monthly report
```

1. **Collectors** run natively on each OS using only built-in tools (PowerShell on Windows, bash on Mac and Linux). Each writes `<hostname>-<id>.json` to the shared folder, so two computers with the same name stay separate. Because every machine writes only its own file, 50 computers can report at once without collisions.
2. **The server** runs on one computer, reads the folder, and serves the dashboard. Nothing leaves your network.
3. **Settings** you change in the dashboard are saved as `checks.conf` in the shared folder. Every collector reads it on its next run, so you can turn a check off for the whole office from one place.

---

## Quick start

### 1. Try the demo (30 seconds)

```bash
git clone https://github.com/Ronald117/IT-Health-Kit.git it-health-kit
cd it-health-kit
python3 server/server.py --data examples/sample-data --demo --open
```

That opens the dashboard with six sample computers (two Windows, two Mac, one Linux, and one that's stopped checking in).

### 2. Check your own computer

Double-click **`Start IT Health Kit.command`** on a Mac or **`Start IT Health Kit.cmd`** on Windows. The dashboard opens in your browser. Choose what to check, set your limits, and click **Save and check this computer**. Results are saved in a folder called `IT Health Kit Data` in your home folder.

- **Python 3.8 or newer is required.** Windows doesn't include it, so the launcher tells you where to get it.
- **Mac, if you downloaded a ZIP:** macOS may block the launcher the first time. Open System Settings → Privacy & Security and click **Open Anyway**.
- **Windows:** without administrator rights, BitLocker and battery details may be less complete.

To check a whole office, use the steps below.

### 3. Collect from real computers

Pick a shared folder every computer can write to: a network share, a synced folder (OneDrive, Dropbox, Google Drive), or a USB stick for walk-around audits.

**Windows** (PowerShell; run as Administrator for full BitLocker detail):
```powershell
Unblock-File .\collectors\windows\Invoke-HealthCheck.ps1
powershell -ExecutionPolicy Bypass -File .\collectors\windows\Invoke-HealthCheck.ps1 -OutputDir \\fileserver\IT\health-data
```

**Mac** (Terminal; no sudo needed):
```bash
./collectors/mac/health-check.sh -o /Volumes/IT/health-data
```

**Linux** (run as the desktop user, not root, for accurate screen-lock and app results):
```bash
./collectors/linux/health-check.sh -o /mnt/it-share/health-data
```

### 4. Open the dashboard for the shared folder

```bash
python3 server/server.py --data /path/to/health-data --open
```

Requires Python 3.8+ on the one computer that hosts the dashboard. Nothing to `pip install`.

---

## Turning checks on and off

Three ways, from most central to most specific:

- **Dashboard → Settings.** Flip toggles and adjust thresholds. Saves `checks.conf` into the shared folder for every computer.
- **Edit `checks.conf`** directly. See [collectors/checks.conf](collectors/checks.conf) for every option, with comments.
- **Per run:** `-Only firewall,updates` / `-Skip apps` on Windows, `--only` / `--skip` on Mac and Linux.

Example: a quick security-only sweep that skips the slow update check:
```bash
./collectors/mac/health-check.sh --only encryption,firewall,antivirus,screenlock
```

## Running it on a schedule

**Windows:** in PowerShell as Administrator, from the kit's folder:
```powershell
powershell -ExecutionPolicy Bypass -File .\collectors\windows\Install-ScheduledCheck.ps1 -OutputDir \\fileserver\IT\health-data -UseShareAccount
```
This copies the collector to `C:\Program Files\ITHealthKit`, schedules it daily at noon, runs it once, and tells you whether it could save. It runs as SYSTEM for full BitLocker and update data, and reads screen lock and top apps from whoever is signed in.

- **No domain:** keep `-UseShareAccount`. It asks for an account that can write to the share. Use a dedicated one with access to only that folder, because a local administrator on the PC could recover its password.
- **Domain:** you can leave `-UseShareAccount` off if "Domain Computers" can write to the share.
- **Remove it:** run the script with `-Uninstall`.

If you schedule it yourself, don't put the script somewhere ordinary users can edit it, such as `C:\IT`. Anyone who can change a script that SYSTEM runs controls the PC.

**Mac and Linux (cron):** run `crontab -e` as the desktop user and add:
```
0 12 * * * /opt/it-health-kit/collectors/linux/health-check.sh -o /mnt/it-share/health-data -q
```
On managed Macs, deploying through your MDM or a launchd agent is more reliable than cron.

---

## Dashboard tour

| | |
|---|---|
| **Devices**: search by hostname, user, model, serial, or app; filter by platform, priority, or issue. ![Devices](docs/screenshots/devices.png) | **Device detail**: every issue with why it matters and how to fix it, plus hardware, security, admins, and top apps. ![Device detail](docs/screenshots/device-detail.png) |
| **Settings**: central on/off switches and thresholds. ![Settings](docs/screenshots/settings.png) | **Monthly report**: a printable, plain-English summary for owners and managers. Save as PDF from the browser. ![Report](docs/screenshots/report.png) |

The **Export CSV** button gives you a spreadsheet of every device for budgeting or audits.

## Scoring

Each computer starts at 100 and loses 20 points per high-priority issue, 8 per medium, and 3 per low. Devices that haven't checked in for 30 days are marked **Stale** (change with `--stale-days`).

## Security and privacy

- **The data is sensitive.** It includes usernames, serial numbers, IPs, admin account names, and app usage. Keep the shared folder readable only by IT staff.
- **Checks can only be started from the computer running the dashboard,** never from elsewhere on the network, even with `--allow-remote-settings`.
- **The server listens on `127.0.0.1` by default** (this computer only). Use `--host 0.0.0.0` to let others on your network view it. Settings can only be changed from the host computer unless you add `--allow-remote-settings`.
- **Settings changes require a custom request header,** so other websites can't change your settings through your browser.
- **App usage is opt-out.** If tracking which apps people use isn't appropriate for your organization, set `apps=0`.
- Collectors make no network connections of their own (except the OS's own update check) and send nothing anywhere.

## How each OS is checked

| | Windows | macOS | Linux |
|---|---|---|---|
| Encryption | `Get-BitLockerVolume` (Explorer property fallback without admin) | `fdesetup status` | `lsblk` crypt layer under `/` |
| Firewall | `Get-NetFirewallProfile` | `socketfilterfw --getglobalstate` | firewalld, ufw, nftables |
| Antivirus | `root/SecurityCenter2`, `Get-MpComputerStatus` | XProtect version and age (the active copy on macOS 15+), Gatekeeper, known EDR apps | ClamAV, Falcon, SentinelOne, Defender for Endpoint |
| Updates | Windows Update API, `Get-HotFix` | `softwareupdate -l`, macOS entries in the install history | apt, dnf, pacman, zypper |
| Admins | `Get-LocalGroupMember` (ADSI fallback) | `dscl` admin group | sudo / wheel / admin groups |
| Screen lock | Inactivity policy, secure screen saver, sleep + sign-in on wake | `sysadminctl -screenLock`, display sleep, screen saver | GNOME `gsettings`, KDE `kscreenlockerrc` |
| Auto-login | Winlogon `AutoAdminLogon` | `loginwindow autoLoginUser` | GDM, LightDM, SDDM configs |
| Top apps | UserAssist launch counts | Spotlight `kMDItemUseCount` | GNOME usage scores, or the user's programs by CPU time |

## Known limitations

- **Windows 10** is flagged `OS_UNSUPPORTED` because mainstream support ended October 14, 2025. Machines enrolled in Extended Security Updates will still show the flag.
- **Mac hardware age** isn't flagged: macOS doesn't expose a manufacture or firmware date.
- **Linux disk health** needs `smartctl` and root. Linux antivirus is reported but never flagged, since it's optional there.
- **Top apps** shows usage for the signed-in user only, and depends on the OS keeping launch history (Windows can turn this off in privacy settings).

## Testing

The `tests/` folder runs the Windows and Mac collectors on any machine by faking their system commands, including a "problems" scenario that should trip nearly every flag:

```bash
pwsh tests/mock-windows.ps1 -Scenario problems -OutputDir /tmp/out
tests/mock-mac.sh problems /tmp/out
python3 server/server.py --data /tmp/out
python3 -m unittest discover tests
```

## Upgrading from 1.0

Replace the collectors on every computer and restart the server. Files are now named `<hostname>-<id>.json`. The dashboard hides a computer's old file once it reports with the new version, and you can delete old `<hostname>.json` files whenever you like.

## Roadmap

- History and trends (score over time, newly flagged devices)
- Warranty lookups by serial number
- Optional Google Sheets / Microsoft 365 export
- Email the monthly report on a schedule

## License

MIT. See [LICENSE](LICENSE).
