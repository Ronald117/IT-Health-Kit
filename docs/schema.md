# Data format

Every collector (Windows, Mac, Linux) writes one JSON file per device to the output folder:
`<hostname>-<id>.json`. The ID is a short hash that stays the same between runs, so computers that
share a name get separate files (it's left off if the computer has no usable ID). Each run overwrites that device's file, so the folder always holds the
latest check-in for every machine. Many machines can write to the same shared folder at
once without file-locking problems, because each one writes only its own file.

A check that is turned off in `checks.conf` is left out of the file entirely. A value the
collector couldn't read is `null`.

```jsonc
{
  "schema": 1,
  "collector": { "name": "it-health-kit", "version": "1.1.0", "platform": "windows|macos|linux" },
  "collectedAt": "2026-12-20T13:30:00-05:00",
  "checksRun": ["storage", "firewall", "..."],

  "device":   { "id": "3fa92c1b", "hostname": "", "manufacturer": "", "model": "", "modelIdentifier": "", "serialNumber": "" },
  "os":       { "name": "", "version": "", "build": "" },
  "hardware": { "cpu": "", "cpuCores": 8, "ramGB": 16, "firmwareDate": "2024-03-08", "firmwareAgeYears": 2.8 },

  "storage":  { "sizeGB": 512, "freeGB": 300, "freePct": 58, "type": "SSD", "health": "Healthy" },
  "battery":  { "present": true, "healthPct": 91, "cycles": 212, "condition": "Normal" },
  "uptime":   { "lastBoot": "2026-12-15T07:55:30-05:00", "days": 5.2 },
  "network":  { "ip": "10.0.0.31", "mac": "B0-4F-13-11-22-33" },
  "user":     { "current": "ACME\\jdoe" },

  "security": {
    "encryption": { "enabled": true, "method": "BitLocker" },
    "firewall":   { "enabled": true, "detail": "All profiles on" },
    "antivirus":  { "enabled": true, "upToDate": true, "products": ["Microsoft Defender Antivirus"] },
    "screenLock": { "enabled": true, "timeoutMinutes": 10, "source": "Screen saver with password" },
    "autoLogin":  { "enabled": false }
  },
  "updates":  { "pendingCount": 2, "lastInstalled": "2026-12-10", "daysSinceUpdate": 10 },
  "admins":   { "count": 2, "accounts": ["ACME\\Domain Admins", "FRONTDESK-01\\Administrator"] },
  "topApps":  { "method": "Windows UserAssist (user jdoe)", "apps": [ { "name": "Google Chrome", "uses": 412, "lastUsed": "2026-12-20" } ] },

  "flags": ["UPDATES_PENDING"]
}
```

## Flags

| Flag | Severity | Meaning |
|---|---|---|
| `NOT_ENCRYPTED` | High | Disk encryption is off |
| `FIREWALL_OFF` | High | Firewall is off (or off on any Windows profile) |
| `AV_OFF` | High | No enabled antivirus found (Windows/Mac) |
| `AV_OUTDATED` | High | Antivirus definitions are out of date |
| `DISK_HEALTH` | High | Drive reports a health problem |
| `OS_UNSUPPORTED` | High | OS no longer gets security updates |
| `AUTO_LOGIN` | High | Computer signs in automatically with no password |
| `UPDATES_PENDING` | Medium | Updates are waiting to be installed |
| `UPDATES_STALE` | Medium | No update installed recently (on Macs, only when an update is waiting or can't be checked) |
| `NO_SCREEN_LOCK` | Medium | Screen never locks when left idle (not raised when nobody is signed in to check) |
| `SCREEN_LOCK_SLOW` | Medium | Screen takes too long to lock |
| `TOO_MANY_ADMINS` | Medium | More accounts have admin rights than needed |
| `LOW_DISK` | Medium | Disk is nearly full |
| `LONG_UPTIME` | Low | Hasn't restarted in a long time |
| `LOW_RAM` | Low | Below the RAM baseline |
| `BATTERY_WORN` | Low | Battery has lost meaningful capacity |
| `OLD_HARDWARE` | Low | Old enough to plan a replacement |

The dashboard also marks a device `STALE` when it hasn't checked in for 30 days (configurable on the server).
