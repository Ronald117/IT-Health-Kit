<#
.SYNOPSIS
    Collects hardware, OS, storage, security, and network details from a Windows
    device and appends one row to a CSV inventory, with lifecycle flags.

.DESCRIPTION
    Run it on each machine (by hand, from a network share, or through your RMM/GPO).
    Every run appends one row to the same CSV, so the file becomes a fleet inventory.
    The CSV columns match the macOS script (mac/device-inventory.sh), so Windows and
    Mac devices can share one file.

    Works on Windows PowerShell 5.1 and PowerShell 7+. Admin rights are optional:
    without them, BitLocker status (and on some machines, battery health) shows
    "Unknown".

.PARAMETER OutputPath
    CSV file to append to. Created with a header if it doesn't exist.
    Default: device-inventory.csv in the current folder.

.PARAMETER LowRamGB
    Flag devices with less RAM than this. Default: 8.

.PARAMETER LowDiskPercent
    Flag devices whose system drive has less free space than this percentage. Default: 15.

.PARAMETER RefreshYears
    Flag devices whose firmware date is at least this many years old. Default: 4.

.PARAMETER MaxUptimeDays
    Flag devices that haven't restarted in this many days (pending updates). Default: 30.

.EXAMPLE
    .\Get-DeviceInventory.ps1

.EXAMPLE
    .\Get-DeviceInventory.ps1 -OutputPath \\fileserver\IT\device-inventory.csv -RefreshYears 5
#>

[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path -Path (Get-Location) -ChildPath 'device-inventory.csv'),
    [int]$LowRamGB = 8,
    [int]$LowDiskPercent = 15,
    [int]$RefreshYears = 4,
    [int]$MaxUptimeDays = 30
)

$ErrorActionPreference = 'Stop'

function Get-Safe {
    # Runs a block and returns its result, or a fallback value if it throws.
    param([scriptblock]$Script, $Fallback = 'Unknown')
    try {
        $result = & $Script
        if ($null -eq $result -or "$result" -eq '') { return $Fallback }
        return $result
    } catch {
        return $Fallback
    }
}

$now = Get-Date

# --- Core system info -------------------------------------------------------
$cs   = Get-CimInstance -ClassName Win32_ComputerSystem
$os   = Get-CimInstance -ClassName Win32_OperatingSystem
$bios = Get-CimInstance -ClassName Win32_BIOS
$csp  = Get-CimInstance -ClassName Win32_ComputerSystemProduct
$cpu  = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1

$manufacturer = "$($cs.Manufacturer)".Trim()
# Lenovo stores the friendly model name in Win32_ComputerSystemProduct.Version
$model = if ($manufacturer -match 'Lenovo' -and $csp.Version) { "$($csp.Version)".Trim() } else { "$($cs.Model)".Trim() }

$ramBytes = (Get-CimInstance -ClassName Win32_PhysicalMemory | Measure-Object -Property Capacity -Sum).Sum
if (-not $ramBytes) { $ramBytes = $cs.TotalPhysicalMemory }
$ramGB = [math]::Round($ramBytes / 1GB, 0)

# --- System drive and physical disk ------------------------------------------
$sysDriveLetter = $env:SystemDrive.TrimEnd(':')
$logical = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
$diskSizeGB = [math]::Round($logical.Size / 1GB, 0)
$diskFreeGB = [math]::Round($logical.FreeSpace / 1GB, 0)
$diskFreePct = if ($logical.Size) { [math]::Round(($logical.FreeSpace / $logical.Size) * 100, 0) } else { 0 }

$diskType = 'Unknown'
$diskHealth = 'Unknown'
try {
    $diskNumber = (Get-Partition -DriveLetter $sysDriveLetter | Get-Disk).Number
    $physical = Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -eq "$diskNumber" } | Select-Object -First 1
    if ($physical) {
        $diskType = if ("$($physical.MediaType)" -in @('SSD', 'HDD')) { "$($physical.MediaType)" } else { "$($physical.BusType)" }
        $diskHealth = "$($physical.HealthStatus)"
    }
} catch { }

# --- Security ---------------------------------------------------------------
$encryption = Get-Safe -Fallback 'Unknown (run as admin)' -Script {
    $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive
    if ("$($bl.ProtectionStatus)" -eq 'On') { 'BitLocker On' } else { 'BitLocker Off' }
}

# --- Battery ----------------------------------------------------------------
$batteryHealth = 'N/A'
if (Get-CimInstance -ClassName Win32_Battery) {
    $batteryHealth = Get-Safe -Script {
        $full   = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object -First 1).FullChargedCapacity
        $design = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData | Select-Object -First 1).DesignedCapacity
        if ($full -and $design) { "$([math]::Round(($full / $design) * 100, 0))%" } else { $null }
    }
}

# --- Uptime -----------------------------------------------------------------
$lastBoot = $os.LastBootUpTime
$uptimeDays = [math]::Round(($now - $lastBoot).TotalDays, 1)

# --- Network (adapter with a default gateway) -------------------------------
$ip = 'Unknown'
$mac = 'Unknown'
try {
    $net = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
    if ($net) {
        $ip  = ($net.IPv4Address | Select-Object -First 1).IPAddress
        $mac = $net.NetAdapter.MacAddress
    }
} catch {
    $cfg = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = True' |
        Where-Object { $_.DefaultIPGateway } | Select-Object -First 1
    if ($cfg) {
        $ip  = ($cfg.IPAddress | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1)
        $mac = $cfg.MACAddress
    }
}

# --- Firmware age (rough hardware age) --------------------------------------
$firmwareDate = ''
$firmwareAge = ''
if ($bios.ReleaseDate) {
    $firmwareDate = $bios.ReleaseDate.ToString('yyyy-MM-dd')
    $firmwareAge = [math]::Round(($now - $bios.ReleaseDate).TotalDays / 365.25, 1)
}

$currentUser = if ($cs.UserName) { $cs.UserName } else { "$env:USERDOMAIN\$env:USERNAME" }

# --- Lifecycle flags --------------------------------------------------------
$flags = New-Object System.Collections.Generic.List[string]
if ($ramGB -lt $LowRamGB)                                  { $flags.Add('LOW_RAM') }
if ($diskFreePct -lt $LowDiskPercent)                      { $flags.Add('LOW_DISK') }
if ($diskHealth -notin @('Healthy', 'Unknown'))            { $flags.Add('DISK_HEALTH') }
if ($encryption -eq 'BitLocker Off')                       { $flags.Add('NOT_ENCRYPTED') }
if ($batteryHealth -match '^(\d+)%$' -and [int]$Matches[1] -lt 80) { $flags.Add('BATTERY_WORN') }
if ($firmwareAge -ne '' -and $firmwareAge -ge $RefreshYears) { $flags.Add('OLD_HARDWARE') }
if ($os.Caption -match 'Windows 10')                        { $flags.Add('OS_UNSUPPORTED') }  # Windows 10 support ended Oct 14, 2025
if ($uptimeDays -ge $MaxUptimeDays)                         { $flags.Add('LONG_UPTIME') }

# --- Build the row (column order matches the macOS script) ------------------
$row = [PSCustomObject][ordered]@{
    CollectedAt       = $now.ToString('yyyy-MM-dd HH:mm:ss')
    Hostname          = $env:COMPUTERNAME
    Platform          = 'Windows'
    Manufacturer      = $manufacturer
    Model             = $model
    ModelIdentifier   = "$($csp.Name)".Trim()
    SerialNumber      = "$($bios.SerialNumber)".Trim()
    OSName            = "$($os.Caption)".Trim()
    OSVersion         = Get-Safe -Fallback "$($os.Version)" -Script { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion }
    OSBuild           = "$($os.BuildNumber)"
    CPU               = "$($cpu.Name)".Trim()
    CPUCores          = "$($cpu.NumberOfCores)"
    RAMGB             = $ramGB
    DiskSizeGB        = $diskSizeGB
    DiskFreeGB        = $diskFreeGB
    DiskFreePct       = $diskFreePct
    DiskType          = $diskType
    DiskHealth        = $diskHealth
    Encryption        = $encryption
    BatteryHealth     = $batteryHealth
    LastBoot          = $lastBoot.ToString('yyyy-MM-dd HH:mm:ss')
    UptimeDays        = $uptimeDays
    CurrentUser       = $currentUser
    IPAddress         = $ip
    MACAddress        = $mac
    FirmwareDate      = $firmwareDate
    FirmwareAgeYears  = $firmwareAge
    Flags             = ($flags -join ';')
}

# --- Write ------------------------------------------------------------------
$folder = Split-Path -Path $OutputPath -Parent
if ($folder -and -not (Test-Path -Path $folder)) {
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
}
$row | Export-Csv -Path $OutputPath -Append -NoTypeInformation -Encoding UTF8

# --- Console summary --------------------------------------------------------
Write-Host ''
Write-Host "Device inventory: $($row.Hostname)" -ForegroundColor Cyan
Write-Host "  $($row.Manufacturer) $($row.Model)  |  S/N $($row.SerialNumber)"
Write-Host "  $($row.OSName) $($row.OSVersion) (build $($row.OSBuild))"
Write-Host "  $($row.CPU)  |  $($row.RAMGB) GB RAM"
Write-Host "  Disk: $($row.DiskSizeGB) GB $($row.DiskType), $($row.DiskFreePct)% free, health $($row.DiskHealth)"
Write-Host "  $($row.Encryption)  |  Battery: $($row.BatteryHealth)  |  Up $($row.UptimeDays) days"
if ($flags.Count -gt 0) {
    Write-Host "  Flags: $($row.Flags)" -ForegroundColor Yellow
} else {
    Write-Host '  Flags: none' -ForegroundColor Green
}
Write-Host "  Saved to: $OutputPath"
Write-Host ''
