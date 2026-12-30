<#
.SYNOPSIS
    IT Health Kit collector for Windows. Checks hardware, storage, security, updates,
    admin accounts, screen lock, and most-used apps, then writes <hostname>-<id>.json.

.DESCRIPTION
    Run it on each Windows PC, pointing -OutputDir at a shared folder. Each PC writes
    only its own file, so many machines can report into the same folder. The IT Health
    Kit dashboard reads that folder.

    Turn individual checks on or off in checks.conf, or with -Only / -Skip.

    Works on Windows PowerShell 5.1 and PowerShell 7+. Admin rights are optional; a few
    values (such as BitLocker details) are more complete when run as Administrator.

.PARAMETER OutputDir
    Folder to write <hostname>-<id>.json into. Default: .\health-data

.PARAMETER Config
    Path to a checks.conf file. If omitted, the collector looks for checks.conf in
    OutputDir, then next to this script, then uses built-in defaults.

.PARAMETER Only
    Run only these checks (for example: -Only firewall,updates).

.PARAMETER Skip
    Skip these checks (for example: -Skip apps,updates).

.PARAMETER ShareCredential
    Path to a saved share account, created by Install-ScheduledCheck.ps1 -UseShareAccount.
    Used to connect to OutputDir when the computer itself has no access to the share.

.PARAMETER ErrorLog
    File to save the reason in when a run fails. Install-ScheduledCheck.ps1 uses it because
    nobody sees the output of a scheduled task. A run that works leaves no file.

.PARAMETER Quiet
    Don't print the console summary.

.EXAMPLE
    .\Invoke-HealthCheck.ps1 -OutputDir \\fileserver\IT\health-data

.EXAMPLE
    .\Invoke-HealthCheck.ps1 -Only firewall,antivirus,encryption
#>

[CmdletBinding()]
param(
    [string]$OutputDir = (Join-Path -Path (Get-Location) -ChildPath 'health-data'),
    [string]$Config,
    [string[]]$Only,
    [string[]]$Skip,
    [string]$ShareCredential,
    [string]$ErrorLog,
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$CollectorVersion = '1.1.0'
$Modules = @('storage', 'battery', 'uptime', 'network', 'encryption', 'firewall', 'antivirus', 'updates', 'admins', 'screenlock', 'apps')

# --- Report failures --------------------------------------------------------
function Save-Failure([string]$Message) {
    if ($ErrorLog) { try { Set-Content -LiteralPath $ErrorLog -Value $Message -Encoding UTF8 } catch { } }
}
# Clear the last run's reason, so the file only ever describes this run
if ($ErrorLog -and (Test-Path -LiteralPath $ErrorLog)) { Remove-Item -LiteralPath $ErrorLog -Force -ErrorAction SilentlyContinue }
# Catches any error that nothing else handles, saves it, then lets it stop the script as usual
trap { Save-Failure "$($_.Exception.Message) (line $($_.InvocationInfo.ScriptLineNumber))"; break }

# --- Connect to the share (optional) ----------------------------------------
if ($ShareCredential) {
    try {
        Add-Type -AssemblyName System.Security
        $saved = Get-Content -LiteralPath $ShareCredential -Raw | ConvertFrom-Json
        $plain = [Security.Cryptography.ProtectedData]::Unprotect([Convert]::FromBase64String($saved.password), $null, 'LocalMachine')
        $secure = ConvertTo-SecureString -String ([Text.Encoding]::UTF8.GetString($plain)) -AsPlainText -Force
        $shareRoot = [regex]::Match($OutputDir, '^\\\\[^\\]+\\[^\\]+').Value
        if (-not $shareRoot) { throw 'OutputDir must be a network path such as \\server\share\folder.' }
        $cred = New-Object System.Management.Automation.PSCredential($saved.user, $secure)
        New-PSDrive -Name IHKShare -PSProvider FileSystem -Root $shareRoot -Credential $cred | Out-Null
    } catch {
        $reason = "Couldn't connect to $OutputDir with the saved share account: $($_.Exception.Message)"
        [Console]::Error.WriteLine($reason)
        Save-Failure $reason
        exit 1
    }
}

# --- Configuration ----------------------------------------------------------
$cfg = [ordered]@{
    storage = 1; battery = 1; uptime = 1; network = 1; encryption = 1; firewall = 1
    antivirus = 1; updates = 1; admins = 1; screenlock = 1; apps = 1
    low_ram_gb = 8; low_disk_pct = 15; refresh_years = 4; max_uptime_days = 30; min_macos = 15
    max_pending_updates = 0; max_days_since_update = 45; max_admins = 2; max_lock_minutes = 15; top_apps = 10
}

$configPath = $null
$candidates = @()
if ($Config) { $candidates += $Config }
$candidates += (Join-Path -Path $OutputDir -ChildPath 'checks.conf')
if ($PSScriptRoot) {
    $candidates += (Join-Path -Path $PSScriptRoot -ChildPath 'checks.conf')
    $candidates += (Join-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -ChildPath 'checks.conf')
}
foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c -ErrorAction SilentlyContinue)) { $configPath = $c; break } }

if ($configPath) {
    foreach ($line in Get-Content -LiteralPath $configPath) {
        $clean = ($line -split '#', 2)[0].Trim()
        if ($clean -match '^([a-z_]+)\s*=\s*(-?\d+)$' -and $cfg.Contains($Matches[1])) {
            $cfg[$Matches[1]] = [int]$Matches[2]
        }
    }
}
if ($Only) {
    $onlyList = $Only | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() }
    foreach ($m in $Modules) { $cfg[$m] = [int]($onlyList -contains $m) }
}
if ($Skip) {
    $Skip | ForEach-Object { $_ -split ',' } | ForEach-Object { $s = $_.Trim().ToLower(); if ($cfg.Contains($s)) { $cfg[$s] = 0 } }
}
function On([string]$name) { return ([int]$cfg[$name] -eq 1) }

function Try-Get {
    param([scriptblock]$Script, $Fallback = $null)
    try { $r = & $Script; if ($null -eq $r -or "$r" -eq '') { return $Fallback }; return $r } catch { return $Fallback }
}
function IsoDate($dt) { if ($dt) { return ([datetime]$dt).ToString('yyyy-MM-ddTHH:mm:sszzz') } else { return $null } }

# Find the person using this computer. Their settings live in their own part of the registry,
# which isn't HKCU when this runs as SYSTEM or under a separate admin account.
function Get-SignedInUserSid {
    $me = Try-Get { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value }
    $sids = @(Try-Get {
        Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'" |
            ForEach-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid).Sid } | Where-Object { $_ }
    })
    if ($me -and $sids -contains $me) { return $me }
    if ($sids.Count -gt 0 -and $sids[0]) { return $sids[0] }
    if ($me -and $me -ne 'S-1-5-18' -and [Environment]::UserInteractive) { return $me }
    return $null
}
$userSid = Get-SignedInUserSid
$userHive = if ($userSid) { "Registry::HKEY_USERS\$userSid" } else { $null }

$now = Get-Date
$flags = New-Object System.Collections.Generic.List[string]
$checksRun = New-Object System.Collections.Generic.List[string]
$result = [ordered]@{
    schema      = 1
    collector   = [ordered]@{ name = 'it-health-kit'; version = $CollectorVersion; platform = 'windows' }
    collectedAt = IsoDate $now
    checksRun   = $null
}

# --- Identity, OS, hardware (always on) -------------------------------------
$cs   = Get-CimInstance -ClassName Win32_ComputerSystem
$os   = Get-CimInstance -ClassName Win32_OperatingSystem
$bios = Get-CimInstance -ClassName Win32_BIOS
$csp  = Get-CimInstance -ClassName Win32_ComputerSystemProduct
$cpu  = Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1

# Short ID that stays the same between runs, so two PCs with the same name get separate files
$machineGuid = Try-Get { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Cryptography').MachineGuid } ''
$deviceId = $null
if ($machineGuid) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$machineGuid|$("$($bios.SerialNumber)".Trim())"))
    $deviceId = -join ($hash[0..3] | ForEach-Object { $_.ToString('x2') })
}

$manufacturer = "$($cs.Manufacturer)".Trim()
$model = if ($manufacturer -match 'Lenovo' -and $csp.Version) { "$($csp.Version)".Trim() } else { "$($cs.Model)".Trim() }
$ramBytes = (Get-CimInstance -ClassName Win32_PhysicalMemory | Measure-Object -Property Capacity -Sum).Sum
if (-not $ramBytes) { $ramBytes = $cs.TotalPhysicalMemory }
$ramGB = [int][math]::Round($ramBytes / 1GB, 0)

$firmwareDate = $null; $firmwareAge = $null
if ($bios.ReleaseDate) {
    $firmwareDate = ([datetime]$bios.ReleaseDate).ToString('yyyy-MM-dd')
    $firmwareAge = [math]::Round(($now - [datetime]$bios.ReleaseDate).TotalDays / 365.25, 1)
}
$displayVersion = Try-Get { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion } "$($os.Version)"

$result.device = [ordered]@{
    id = $deviceId; hostname = $env:COMPUTERNAME; manufacturer = $manufacturer; model = $model
    modelIdentifier = "$($csp.Name)".Trim(); serialNumber = "$($bios.SerialNumber)".Trim()
}
$result.os = [ordered]@{ name = "$($os.Caption)".Trim(); version = $displayVersion; build = "$($os.BuildNumber)" }
$result.hardware = [ordered]@{
    cpu = "$($cpu.Name)".Trim(); cpuCores = [int]$cpu.NumberOfCores; ramGB = $ramGB
    firmwareDate = $firmwareDate; firmwareAgeYears = $firmwareAge
}
$currentUser = if ($cs.UserName) { "$($cs.UserName)" }
    elseif ($userSid) { Try-Get { (New-Object System.Security.Principal.SecurityIdentifier($userSid)).Translate([System.Security.Principal.NTAccount]).Value } $userSid }
    else { $null }
$result.user = [ordered]@{ current = $currentUser }

if ($ramGB -lt $cfg.low_ram_gb) { $flags.Add('LOW_RAM') }
if ($null -ne $firmwareAge -and $firmwareAge -ge $cfg.refresh_years) { $flags.Add('OLD_HARDWARE') }
if ($os.Caption -match 'Windows (7|8|10)\b') { $flags.Add('OS_UNSUPPORTED') }   # Windows 10 support ended Oct 14, 2025

# --- Storage ----------------------------------------------------------------
if (On 'storage') {
    $checksRun.Add('storage')
    $logical = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
    $freePct = if ($logical.Size) { [int][math]::Round(($logical.FreeSpace / $logical.Size) * 100, 0) } else { $null }
    $diskType = $null; $diskHealth = $null
    try {
        $num = (Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':') | Get-Disk).Number
        $pd = Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -eq "$num" } | Select-Object -First 1
        if ($pd) {
            $diskType = if ("$($pd.MediaType)" -in @('SSD', 'HDD')) { "$($pd.MediaType)" } else { "$($pd.BusType)" }
            $diskHealth = "$($pd.HealthStatus)"
        }
    } catch { }
    $result.storage = [ordered]@{
        sizeGB = [int][math]::Round($logical.Size / 1GB, 0); freeGB = [int][math]::Round($logical.FreeSpace / 1GB, 0)
        freePct = $freePct; type = $diskType; health = $diskHealth
    }
    if ($null -ne $freePct -and $freePct -lt $cfg.low_disk_pct) { $flags.Add('LOW_DISK') }
    if ($diskHealth -and $diskHealth -ne 'Healthy') { $flags.Add('DISK_HEALTH') }
}

# --- Battery ----------------------------------------------------------------
if (On 'battery') {
    $checksRun.Add('battery')
    $bat = [ordered]@{ present = $false; healthPct = $null; cycles = $null; condition = $null }
    if (Get-CimInstance -ClassName Win32_Battery) {
        $bat.present = $true
        $bat.healthPct = Try-Get {
            $full = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object -First 1).FullChargedCapacity
            $design = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData | Select-Object -First 1).DesignedCapacity
            if ($full -and $design) { [int][math]::Round(($full / $design) * 100, 0) }
        }
        $bat.cycles = Try-Get { [int](Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount | Select-Object -First 1).CycleCount }
    }
    $result.battery = $bat
    if ($null -ne $bat.healthPct -and $bat.healthPct -lt 80) { $flags.Add('BATTERY_WORN') }
}

# --- Uptime -----------------------------------------------------------------
if (On 'uptime') {
    $checksRun.Add('uptime')
    $days = [math]::Round(($now - [datetime]$os.LastBootUpTime).TotalDays, 1)
    $result.uptime = [ordered]@{ lastBoot = IsoDate $os.LastBootUpTime; days = $days }
    if ($days -ge $cfg.max_uptime_days) { $flags.Add('LONG_UPTIME') }
}

# --- Network ----------------------------------------------------------------
if (On 'network') {
    $checksRun.Add('network')
    $ip = $null; $mac = $null
    try {
        $net = Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
        if ($net) { $ip = ($net.IPv4Address | Select-Object -First 1).IPAddress; $mac = "$($net.NetAdapter.MacAddress)" }
    } catch {
        $cfgNet = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = True' | Where-Object { $_.DefaultIPGateway } | Select-Object -First 1
        if ($cfgNet) { $ip = ($cfgNet.IPAddress | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1); $mac = $cfgNet.MACAddress }
    }
    $result.network = [ordered]@{ ip = $ip; mac = $mac }
}

$security = [ordered]@{}

# --- Encryption (BitLocker) -------------------------------------------------
if (On 'encryption') {
    $checksRun.Add('encryption')
    $enc = [ordered]@{ enabled = $null; method = 'BitLocker'; detail = $null }
    try {
        $bl = Get-BitLockerVolume -MountPoint $env:SystemDrive
        $enc.enabled = ("$($bl.ProtectionStatus)" -eq 'On')
        $enc.detail = "$($bl.VolumeStatus)"
    } catch {
        # Non-admin fallback: Explorer's BitLocker property (1=on, 2=off, 3=encrypting, 4=decrypting, 5=suspended)
        $state = Try-Get { (New-Object -ComObject Shell.Application).NameSpace($env:SystemDrive).Self.ExtendedProperty('System.Volume.BitLockerProtection') }
        switch ("$state") {
            '1' { $enc.enabled = $true;  $enc.detail = 'On' }
            '3' { $enc.enabled = $true;  $enc.detail = 'Encrypting' }
            '5' { $enc.enabled = $false; $enc.detail = 'Suspended' }
            '2' { $enc.enabled = $false; $enc.detail = 'Off' }
            '4' { $enc.enabled = $false; $enc.detail = 'Decrypting' }
            default { $enc.detail = 'Unknown (run as Administrator for details)' }
        }
    }
    $security.encryption = $enc
    if ($enc.enabled -eq $false) { $flags.Add('NOT_ENCRYPTED') }
}

# --- Firewall ---------------------------------------------------------------
if (On 'firewall') {
    $checksRun.Add('firewall')
    $fw = [ordered]@{ enabled = $null; detail = $null }
    try {
        $profiles = Get-NetFirewallProfile
        $off = @($profiles | Where-Object { -not $_.Enabled -or "$($_.Enabled)" -eq 'False' } | ForEach-Object { $_.Name })
        $fw.enabled = ($off.Count -eq 0)
        $fw.detail = if ($off.Count -eq 0) { 'All profiles on' } else { "Off for: $($off -join ', ')" }
    } catch { $fw.detail = 'Unknown' }
    $security.firewall = $fw
    if ($fw.enabled -eq $false) { $flags.Add('FIREWALL_OFF') }
}

# --- Antivirus --------------------------------------------------------------
if (On 'antivirus') {
    $checksRun.Add('antivirus')
    $av = [ordered]@{ enabled = $null; upToDate = $null; products = @() }
    try {
        # Security Center: productState hex digits 3-4 = enabled (10/11), digits 5-6 = definitions (00 = up to date)
        $prods = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct)
        if ($prods.Count -gt 0) {
            $anyOn = $false; $onUpToDate = $false
            foreach ($p in $prods) {
                $hex = '{0:x6}' -f [int]$p.productState
                $isOn = $hex.Substring(2, 2) -in @('10', '11')
                $isCurrent = $hex.Substring(4, 2) -eq '00'
                $av.products += "$($p.displayName)"
                if ($isOn) { $anyOn = $true; if ($isCurrent) { $onUpToDate = $true } }
            }
            $av.enabled = $anyOn
            $av.upToDate = if ($anyOn) { $onUpToDate } else { $null }
        }
    } catch { }
    if ($null -eq $av.enabled) {
        # Windows Server has no Security Center; ask Defender directly
        try {
            $mp = Get-MpComputerStatus
            $av.products = @('Microsoft Defender Antivirus')
            $av.enabled = [bool]$mp.AntivirusEnabled
            $av.upToDate = (($now - [datetime]$mp.AntivirusSignatureLastUpdated).TotalDays -le 7)
        } catch { }
    }
    $security.antivirus = $av
    if ($av.enabled -eq $false) { $flags.Add('AV_OFF') }
    if ($av.enabled -and $av.upToDate -eq $false) { $flags.Add('AV_OUTDATED') }
}

# --- Screen lock and auto-login ---------------------------------------------
if (On 'screenlock') {
    $checksRun.Add('screenlock')
    $timeouts = @(); $sources = @()

    # 1. Machine inactivity limit (Group Policy / security baseline)
    $inactivity = Try-Get { [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -Name InactivityTimeoutSecs).InactivityTimeoutSecs }
    if ($inactivity -gt 0) { $timeouts += $inactivity; $sources += 'Inactivity limit policy' }

    # 2. Password-protected screen saver (user setting or policy)
    $ss = $null; $ssPol = $null
    if ($userHive) {
        $ss = Try-Get { Get-ItemProperty "$userHive\Control Panel\Desktop" }
        $ssPol = Try-Get { Get-ItemProperty "$userHive\Software\Policies\Microsoft\Windows\Control Panel\Desktop" }
    }
    $ssActive = if ($ssPol -and $ssPol.ScreenSaveActive) { "$($ssPol.ScreenSaveActive)" } elseif ($ss) { "$($ss.ScreenSaveActive)" } else { '' }
    $ssSecure = if ($ssPol -and $ssPol.ScreenSaverIsSecure) { "$($ssPol.ScreenSaverIsSecure)" } elseif ($ss) { "$($ss.ScreenSaverIsSecure)" } else { '' }
    $ssTimeout = if ($ssPol -and $ssPol.ScreenSaveTimeOut) { [int]$ssPol.ScreenSaveTimeOut } elseif ($ss -and $ss.ScreenSaveTimeOut) { [int]$ss.ScreenSaveTimeOut } else { 0 }
    if ($ssActive -eq '1' -and $ssSecure -eq '1' -and $ssTimeout -gt 0) { $timeouts += $ssTimeout; $sources += 'Screen saver with password' }

    # 3. Sleep with "require sign-in on wake" (powercfg; take the AC value)
    function Get-PowerIndex([string]$sub, [string]$setting) {
        $out = (& powercfg /query SCHEME_CURRENT $sub $setting 2>$null) -join "`n"
        $hexes = [regex]::Matches($out, '0x([0-9a-fA-F]+)') | ForEach-Object { $_.Groups[1].Value }
        if ($hexes.Count -ge 2) { return [Convert]::ToInt64($hexes[$hexes.Count - 2], 16) }
        return $null
    }
    $consoleLock = Try-Get { Get-PowerIndex 'SUB_NONE' 'CONSOLELOCK' }
    $standby = Try-Get { Get-PowerIndex 'SUB_SLEEP' 'STANDBYIDLE' }
    if ($consoleLock -eq 1 -and $standby -gt 0) { $timeouts += $standby; $sources += 'Sleep, then sign-in required' }

    $lock = [ordered]@{ enabled = ($timeouts.Count -gt 0); timeoutMinutes = $null; source = $null }
    if ($timeouts.Count -gt 0) {
        $lock.timeoutMinutes = [int][math]::Round((($timeouts | Measure-Object -Minimum).Minimum) / 60, 0)
        $lock.source = $sources -join '; '
    } elseif (-not $ss) {
        # Nobody is signed in, so their screen saver can't be read. Unknown isn't the same as off.
        $lock.enabled = $null
        $lock.source = 'Unknown (nobody signed in when this ran)'
    } else {
        $lock.source = 'None found'
    }
    $security.screenLock = $lock

    $autoLogon = Try-Get { "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -Name AutoAdminLogon).AutoAdminLogon)" } '0'
    $security.autoLogin = [ordered]@{ enabled = ($autoLogon -eq '1') }

    if ($lock.enabled -eq $false) { $flags.Add('NO_SCREEN_LOCK') }
    elseif ($lock.enabled -and $lock.timeoutMinutes -gt $cfg.max_lock_minutes) { $flags.Add('SCREEN_LOCK_SLOW') }
    if ($security.autoLogin.enabled) { $flags.Add('AUTO_LOGIN') }
}

if ($security.Count -gt 0) { $result.security = $security }

# --- Updates ----------------------------------------------------------------
if (On 'updates') {
    $checksRun.Add('updates')
    $upd = [ordered]@{ pendingCount = $null; lastInstalled = $null; daysSinceUpdate = $null }
    $upd.pendingCount = Try-Get {
        $searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        [int]$searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'").Updates.Count
    }
    $last = Try-Get { Get-HotFix | Where-Object { $_.InstalledOn } | Sort-Object -Property InstalledOn -Descending | Select-Object -First 1 }
    if ($last) {
        $upd.lastInstalled = ([datetime]$last.InstalledOn).ToString('yyyy-MM-dd')
        $upd.daysSinceUpdate = [int][math]::Floor(($now - [datetime]$last.InstalledOn).TotalDays)
    }
    $result.updates = $upd
    if ($null -ne $upd.pendingCount -and $upd.pendingCount -gt $cfg.max_pending_updates) { $flags.Add('UPDATES_PENDING') }
    if ($null -ne $upd.daysSinceUpdate -and $upd.daysSinceUpdate -gt $cfg.max_days_since_update) { $flags.Add('UPDATES_STALE') }
}

# --- Admin accounts ---------------------------------------------------------
if (On 'admins') {
    $checksRun.Add('admins')
    $accounts = @()
    try {
        $accounts = @(Get-LocalGroupMember -SID 'S-1-5-32-544' | ForEach-Object { "$($_.Name)" })
    } catch {
        # Get-LocalGroupMember fails on some Entra ID-joined PCs; fall back to ADSI
        try {
            $groupName = (New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')).Translate([System.Security.Principal.NTAccount]).Value.Split('\')[-1]
            $group = [ADSI]"WinNT://./$groupName,group"
            $accounts = @($group.Invoke('Members') | ForEach-Object { $_.GetType().InvokeMember('Name', 'GetProperty', $null, $_, $null) })
        } catch { $accounts = $null }
    }
    if ($null -ne $accounts) {
        $result.admins = [ordered]@{ count = $accounts.Count; accounts = $accounts }
        if ($accounts.Count -gt $cfg.max_admins) { $flags.Add('TOO_MANY_ADMINS') }
    } else {
        $result.admins = [ordered]@{ count = $null; accounts = @() }
    }
}

# --- Top apps (UserAssist launch counts for the signed-in user) ---------------
if (On 'apps') {
    $checksRun.Add('apps')
    $apps = @()
    $method = "Windows UserAssist (user $("$currentUser".Split('\')[-1]))"
    try {
        if (-not $userHive) { throw 'Nobody signed in' }
        $key = Get-Item "$userHive\Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist\{CEBFF5CD-ACE2-4F4F-9178-9926F41749EA}\Count"
        $knownFolders = @{
            '{6D809377-6AF0-444B-8957-A3773F02200E}' = $env:ProgramW6432
            '{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}' = ${env:ProgramFiles(x86)}
            '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}' = "$env:WINDIR\System32"
            '{F38BF404-1D43-42F2-9305-67DE0B28FC23}' = $env:WINDIR
            '{D65231B0-B2F1-4857-A4CE-A8E7C6EA7D27}' = "$env:WINDIR\SysWOW64"
        }
        $noise = @('explorer', 'consent', 'logonui', 'rundll32', 'dllhost', 'msiexec', 'setup', 'install', 'uninstall', 'update', 'openwith', 'searchhost', 'shellexperiencehost')
        $byName = @{}
        foreach ($valueName in $key.GetValueNames()) {
            # UserAssist value names are ROT13-encoded
            $decoded = -join ($valueName.ToCharArray() | ForEach-Object {
                $c = [int]$_
                if ($c -ge 65 -and $c -le 90) { [char](((($c - 65) + 13) % 26) + 65) }
                elseif ($c -ge 97 -and $c -le 122) { [char](((($c - 97) + 13) % 26) + 97) }
                else { $_ }
            })
            if ($decoded -notmatch '\.exe$') { continue }
            $data = $key.GetValue($valueName)
            if (-not ($data -is [byte[]]) -or $data.Length -lt 68) { continue }
            $runs = [BitConverter]::ToUInt32($data, 4)
            if ($runs -le 0) { continue }
            $lastRunTicks = [BitConverter]::ToInt64($data, 60)
            $lastRun = if ($lastRunTicks -gt 0) { [DateTime]::FromFileTime($lastRunTicks) } else { $null }

            $path = $decoded
            foreach ($guid in $knownFolders.Keys) { if ($path.StartsWith($guid) -and $knownFolders[$guid]) { $path = $knownFolders[$guid] + $path.Substring($guid.Length) } }
            $exe = (($path -split '[\\/]')[-1]) -replace '\.exe$', ''
            if ($noise -contains $exe.ToLower()) { continue }
            $friendly = Try-Get { (Get-Item -LiteralPath $path).VersionInfo.FileDescription } $exe
            $k = $friendly.Trim()
            if ($byName.ContainsKey($k)) {
                $byName[$k].uses += $runs
                if ($lastRun -and ((-not $byName[$k].lastRun) -or $lastRun -gt $byName[$k].lastRun)) { $byName[$k].lastRun = $lastRun }
            } else {
                $byName[$k] = @{ uses = [int]$runs; lastRun = $lastRun }
            }
        }
        $apps = @($byName.GetEnumerator() | Sort-Object -Property { $_.Value.uses } -Descending | Select-Object -First $cfg.top_apps | ForEach-Object {
            [ordered]@{ name = $_.Key; uses = $_.Value.uses; lastUsed = if ($_.Value.lastRun) { $_.Value.lastRun.ToString('yyyy-MM-dd') } else { $null } }
        })
        if ($apps.Count -eq 0) { $method = 'Unavailable (app launch tracking may be turned off in Windows privacy settings)' }
    } catch {
        $method = if ($userHive) { 'Unavailable' } else { 'Unavailable (nobody signed in when this ran)' }
    }
    $result.topApps = [ordered]@{ method = $method; apps = $apps }
}

# --- Write ------------------------------------------------------------------
$result.checksRun = @($checksRun)
$result.flags = @($flags)

$safeName = ($env:COMPUTERNAME -replace '[^A-Za-z0-9._-]', '_')
$outFile = Join-Path -Path $OutputDir -ChildPath $(if ($deviceId) { "$safeName-$deviceId.json" } else { "$safeName.json" })
$json = $result | ConvertTo-Json -Depth 6
try {
    if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null }
    [IO.File]::WriteAllText($outFile, $json, (New-Object System.Text.UTF8Encoding($false)))
} catch {
    $reason = "Couldn't save to ${outFile}: $($_.Exception.Message)"
    [Console]::Error.WriteLine($reason)
    Save-Failure $reason
    [Console]::Error.WriteLine("If this runs as a scheduled task, the computer may not have access to the share. See 'Running it on a schedule' in the README.")
    exit 1
}

# --- Console summary --------------------------------------------------------
if (-not $Quiet) {
    Write-Host ''
    Write-Host "IT Health Check: $($result.device.hostname)" -ForegroundColor Cyan
    Write-Host "  $($result.device.manufacturer) $($result.device.model)  |  S/N $($result.device.serialNumber)"
    Write-Host "  $($result.os.name) $($result.os.version) (build $($result.os.build))  |  $ramGB GB RAM"
    Write-Host "  Checks run: $($checksRun -join ', ')"
    if ($flags.Count -gt 0) { Write-Host "  Flags: $($flags -join ', ')" -ForegroundColor Yellow }
    else { Write-Host '  Flags: none' -ForegroundColor Green }
    Write-Host "  Saved to: $outFile"
    Write-Host ''
}
