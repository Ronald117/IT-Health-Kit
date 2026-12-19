# Device Inventory

One-command hardware and security inventory for **Windows and Mac** devices. Run it on each machine and it adds a row to a shared CSV: model, serial number, OS, CPU, RAM, storage, disk health, encryption, battery health, network details, and **lifecycle flags**. The flags point out machines that need attention, such as an unencrypted drive, a full disk, a worn battery, or an unsupported OS.

No agents, no installs, no subscriptions. It uses only built-in OS tools.

Built for small IT teams and solo admins who need a real asset list without buying an RMM or MDM platform.

---

## Why

Most small offices track hardware in a spreadsheet someone typed by hand, if they track it at all. Typed lists go stale, serial numbers get mistyped, and nobody notices the laptop with a dying battery and no disk encryption until it becomes a problem.

This tool reads the details straight from each machine, writes them in a consistent format, and flags the issues for you. Both scripts write the **same columns**, so a mixed Windows and Mac office ends up with one inventory file.

## What it collects

| Category | Fields |
|---|---|
| Identity | Hostname, manufacturer, model, model ID, serial number |
| OS | Name, version, build |
| Hardware | CPU, cores, RAM |
| Storage | System disk size, free space (GB and %), SSD/HDD, disk health (SMART) |
| Security | BitLocker (Windows) or FileVault (Mac) status |
| Battery | Health % (and cycle count on Mac), or N/A for desktops |
| Uptime | Last boot, days since restart |
| Network | Current user, IP address, MAC address |
| Lifecycle | Firmware date and age (Windows), flags |

## Lifecycle flags

| Flag | Meaning | Default threshold |
|---|---|---|
| `LOW_RAM` | Below the RAM baseline | < 8 GB |
| `LOW_DISK` | System disk nearly full | < 15% free |
| `DISK_HEALTH` | Drive reports a problem (SMART / health status) | Any non-healthy status |
| `NOT_ENCRYPTED` | BitLocker or FileVault is off | — |
| `BATTERY_WORN` | Battery has lost meaningful capacity | < 80% of design capacity |
| `OLD_HARDWARE` | Firmware date is old enough to plan a replacement (Windows) | 4+ years |
| `OS_UNSUPPORTED` | Windows 10 (support ended Oct 14, 2025), or macOS below your minimum | macOS < 15 |
| `LONG_UPTIME` | Hasn't restarted, so updates are likely pending | 30+ days |

Every threshold can be changed with a parameter (see below).

---

## Quick start

### Windows (PowerShell)

1. Download `windows/Get-DeviceInventory.ps1`.
2. Open PowerShell in that folder and run:

```powershell
Unblock-File .\Get-DeviceInventory.ps1
powershell -ExecutionPolicy Bypass -File .\Get-DeviceInventory.ps1
```

Run PowerShell **as Administrator** to include BitLocker status. Without admin rights, everything else still works and encryption shows `Unknown (run as admin)`.

Works on Windows PowerShell 5.1 (built into Windows 10/11) and PowerShell 7+.

### Mac (Terminal)

1. Download `mac/device-inventory.sh`.
2. In Terminal, from that folder:

```bash
chmod +x device-inventory.sh
./device-inventory.sh
```

No `sudo` needed. Works on Intel and Apple Silicon Macs.

### Output

Each run prints a summary and appends a row to `device-inventory.csv`:

```
Device inventory: FRONTDESK-01
  LENOVO ThinkPad X1 Carbon Gen 9  |  S/N PF2ABCDE
  Microsoft Windows 10 Pro 22H2 (build 19045)
  11th Gen Intel(R) Core(TM) i7-1165G7 @ 2.80GHz  |  8 GB RAM
  Disk: 256 GB SSD, 8% free, health Healthy
  BitLocker On  |  Battery: 72%  |  Up 45 days
  Flags: LOW_DISK;BATTERY_WORN;OLD_HARDWARE;OS_UNSUPPORTED;LONG_UPTIME
  Saved to: C:\Users\jdoe\device-inventory.csv
```

See [`examples/sample-inventory.csv`](examples/sample-inventory.csv) for a mixed Windows and Mac file. It opens directly in Excel, Google Sheets, or Numbers.

---

## Options

### Windows

| Parameter | Default | Description |
|---|---|---|
| `-OutputPath` | `.\device-inventory.csv` | CSV to append to (local path or network share) |
| `-LowRamGB` | `8` | RAM threshold for `LOW_RAM` |
| `-LowDiskPercent` | `15` | Free-space threshold for `LOW_DISK` |
| `-RefreshYears` | `4` | Firmware age for `OLD_HARDWARE` |
| `-MaxUptimeDays` | `30` | Days without a restart for `LONG_UPTIME` |

```powershell
.\Get-DeviceInventory.ps1 -OutputPath \\fileserver\IT\device-inventory.csv -RefreshYears 5
```

### Mac

| Option | Default | Description |
|---|---|---|
| `-o`, `--output` | `./device-inventory.csv` | CSV to append to |
| `--low-ram` | `8` | RAM threshold for `LOW_RAM` |
| `--low-disk-pct` | `15` | Free-space threshold for `LOW_DISK` |
| `--min-macos` | `15` | Oldest macOS major version you still support |
| `--max-uptime-days` | `30` | Days without a restart for `LONG_UPTIME` |

```bash
./device-inventory.sh -o /Volumes/IT/device-inventory.csv --min-macos 26
```

Update `--min-macos` as Apple drops support for older versions.

---

## Inventorying a whole office

Point every machine at the same CSV and run the script on each one:

- **By hand:** put the script on a USB drive or shared folder and run it on each machine during a walkthrough.
- **Network share:** use `-OutputPath \\server\share\device-inventory.csv` (Windows) or a mounted share path (Mac).
- **Automated:** deploy through your RMM, a Group Policy startup script, Intune, or a Mac MDM. Run it monthly to keep the list current.

If many machines will write at the same moment (for example, a startup script across 100 PCs), have each machine write its own file (such as `\\server\share\%COMPUTERNAME%.csv`) and combine them afterward. That avoids file-locking collisions.

## Notes and limitations

- **Firmware age is a rough measure of hardware age.** On Windows it comes from the BIOS/UEFI release date. A firmware update makes a machine look newer than it is. For exact ages, use purchase records.
- **Macs have no `OLD_HARDWARE` flag.** macOS doesn't expose a manufacture or firmware date. Track Mac age from purchase records or Apple's coverage lookup.
- **Disk health** comes from Windows Storage health status or macOS SMART status. It catches drives that report problems, not every failure.
- **Battery health on Windows** reads WMI battery data. Some laptops restrict it, and the field shows `Unknown`.

## Privacy

The inventory includes usernames, IP addresses, MAC addresses, and serial numbers. Store the CSV where only IT staff can reach it, and follow your organization's data policies. The included `.gitignore` keeps `device-inventory.csv` out of version control so a real inventory isn't committed by accident.

## License

MIT. See [LICENSE](LICENSE).
