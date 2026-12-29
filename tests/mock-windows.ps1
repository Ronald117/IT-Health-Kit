# Runs the Windows collector on a non-Windows machine by faking Windows data sources.
# Usage: pwsh tests/mock-windows.ps1 -Scenario healthy|problems|nouser -OutputDir <dir>
# "nouser" acts like a scheduled run while nobody is signed in.
param([string]$Scenario = 'healthy', [string]$OutputDir = './health-data', [string[]]$Skip)
$bad = ($Scenario -eq 'problems'); $noUser = ($Scenario -eq 'nouser')
$env:SystemDrive = 'C:'; $env:COMPUTERNAME = $(if ($bad) { 'FRONTDESK-01' } else { 'ACCT-02' })
$env:USERDOMAIN = 'ACME'; $env:USERNAME = 'jdoe'; $env:WINDIR = 'C:\Windows'; $env:ProgramW6432 = 'C:\Program Files'
function Get-CimInstance { param($ClassName, $Namespace, $Filter)
  switch ($ClassName) {
    'Win32_ComputerSystem' { [pscustomobject]@{ Manufacturer = $(if ($bad) { 'LENOVO' } else { 'Dell Inc.' }); Model = '20XWCTO1WW'; TotalPhysicalMemory = 8GB; UserName = $(if (-not $noUser) { 'ACME\jdoe' }) } }
    'Win32_OperatingSystem' { [pscustomobject]@{ Caption = $(if ($bad) { 'Microsoft Windows 10 Pro' } else { 'Microsoft Windows 11 Pro' }); Version = '10.0.26100'; BuildNumber = $(if ($bad) { '19045' } else { '26100' }); LastBootUpTime = (Get-Date).AddDays($(if ($bad) { -45 } else { -3 })) } }
    'Win32_BIOS' { [pscustomobject]@{ SerialNumber = 'EXAMPLE001'; ReleaseDate = $(if ($bad) { Get-Date '2020-06-15' } else { Get-Date '2024-03-08' }) } }
    'Win32_ComputerSystemProduct' { [pscustomobject]@{ Name = '20XWCTO1WW'; Version = 'ThinkPad X1 Carbon Gen 9' } }
    'Win32_Processor' { [pscustomobject]@{ Name = 'Intel(R) Core(TM) i7-1165G7 @ 2.80GHz'; NumberOfCores = 4 } }
    'Win32_PhysicalMemory' { if ($bad) { [pscustomobject]@{ Capacity = 4GB } } else { [pscustomobject]@{ Capacity = 8GB }, [pscustomobject]@{ Capacity = 8GB } } }
    'Win32_Process' { if (-not $noUser) { [pscustomobject]@{ Name = 'explorer.exe' } } }
    'Win32_LogicalDisk' { [pscustomobject]@{ Size = 256GB; FreeSpace = $(if ($bad) { 20GB } else { 180GB }) } }
    'Win32_Battery' { if ($bad) { [pscustomobject]@{ Name = 'bat' } } }
    'BatteryFullChargedCapacity' { [pscustomobject]@{ FullChargedCapacity = 41000 } }
    'BatteryStaticData' { [pscustomobject]@{ DesignedCapacity = 57000 } }
    'BatteryCycleCount' { [pscustomobject]@{ CycleCount = 430 } }
    'AntiVirusProduct' { if ($bad) { [pscustomobject]@{ displayName = 'Windows Defender'; productState = 393472 } } else { [pscustomobject]@{ displayName = 'Windows Defender'; productState = 397568 } } }
  } }
function Invoke-CimMethod { param($InputObject, $MethodName) [pscustomobject]@{ Sid = 'S-1-5-21-1-2-3-1001' } }
function Get-Partition { [pscustomobject]@{ N = 0 } }
function Get-Disk { process { [pscustomobject]@{ Number = 0 } } }
function Get-PhysicalDisk { [pscustomobject]@{ DeviceId = '0'; MediaType = 'SSD'; BusType = 'NVMe'; HealthStatus = 'Healthy' } }
function Get-BitLockerVolume { if ($bad) { throw 'Access denied' } else { [pscustomobject]@{ ProtectionStatus = 'On'; VolumeStatus = 'FullyEncrypted' } } }
function Get-NetIPConfiguration { [pscustomobject]@{ IPv4DefaultGateway = 'x'; NetAdapter = [pscustomobject]@{ Status = 'Up'; MacAddress = '3C-52-82-AA-BB-CC' }; IPv4Address = [pscustomobject]@{ IPAddress = '10.0.0.25' } } }
function Get-NetFirewallProfile { 'Domain', 'Private', 'Public' | ForEach-Object { [pscustomobject]@{ Name = $_; Enabled = -not ($bad -and $_ -eq 'Public') } } }
function Get-HotFix { [pscustomobject]@{ HotFixID = 'KB1'; InstalledOn = (Get-Date).AddDays($(if ($bad) { -80 } else { -6 })) } }
function Get-LocalGroupMember { param($SID) $n = @('ACME\Domain Admins', 'ACCT-02\Administrator'); if ($bad) { $n += 'ACME\jdoe', 'ACME\frontdesk' }; $n | ForEach-Object { [pscustomobject]@{ Name = $_ } } }
function powercfg { param([Parameter(ValueFromRemainingArguments)]$a)
  if ($a -contains 'CONSOLELOCK') { "Current AC Power Setting Index: 0x00000001`nCurrent DC Power Setting Index: 0x00000001" }
  elseif ($a -contains 'STANDBYIDLE') { $v = $(if ($bad -or $noUser) { '00000000' } else { '00000708' }); "Minimum Possible Setting: 0x00000000`nMaximum Possible Setting: 0xffffffff`nCurrent AC Power Setting Index: 0x$v`nCurrent DC Power Setting Index: 0x00000384" } }
function Get-ItemProperty { param([Parameter(Position=0)]$Path, $Name)
  switch -Wildcard ($Path) {
    '*Windows NT\CurrentVersion\Winlogon' { [pscustomobject]@{ AutoAdminLogon = $(if ($bad) { '1' } else { '0' }) } }
    '*Windows NT\CurrentVersion' { [pscustomobject]@{ DisplayVersion = $(if ($bad) { '22H2' } else { '24H2' }) } }
    '*\Cryptography' { [pscustomobject]@{ MachineGuid = $(if ($env:MOCK_GUID) { $env:MOCK_GUID } else { 'mock-guid' }) } }
    # HKCU is whoever runs the script (SYSTEM), so reading it would wrongly report no lock
    'HKCU:*' { [pscustomobject]@{ ScreenSaveActive = '0' } }
    'Registry::HKEY_USERS\S-1-5-21-1-2-3-1001\Control Panel\Desktop' { [pscustomobject]@{ ScreenSaveActive = '1'; ScreenSaverIsSecure = $(if ($bad) { '0' } else { '1' }); ScreenSaveTimeOut = '600' } }
    default { throw 'not found' } } }
function Rot13([string]$s) { -join ($s.ToCharArray() | % { $c=[int]$_; if ($c -ge 65 -and $c -le 90) { [char](((($c-65)+13)%26)+65) } elseif ($c -ge 97 -and $c -le 122) { [char](((($c-97)+13)%26)+97) } else { $_ } }) }
function New-UA([int]$runs, [datetime]$last) { $b = New-Object byte[] 72; [BitConverter]::GetBytes([uint32]$runs).CopyTo($b, 4); [BitConverter]::GetBytes($last.ToFileTime()).CopyTo($b, 60); ,$b }
$global:ua = [ordered]@{
  (Rot13 '{6D809377-6AF0-444B-8957-A3773F02200E}\Google\Chrome\Application\chrome.exe') = (New-UA 412 (Get-Date).AddDays(-1))
  (Rot13 '{6D809377-6AF0-444B-8957-A3773F02200E}\Microsoft Office\root\Office16\OUTLOOK.EXE') = (New-UA 230 (Get-Date))
  (Rot13 '{6D809377-6AF0-444B-8957-A3773F02200E}\Microsoft Office\root\Office16\EXCEL.EXE') = (New-UA 187 (Get-Date).AddDays(-2))
  (Rot13 'C:\Users\jdoe\AppData\Local\Microsoft\Teams\current\Teams.exe') = (New-UA 95 (Get-Date).AddDays(-3))
  (Rot13 '{F38BF404-1D43-42F2-9305-67DE0B28FC23}\explorer.exe') = (New-UA 999 (Get-Date))
  (Rot13 'UEME_CTLSESSION') = (New-UA 1 (Get-Date))
  (Rot13 'Microsoft.Windows.Explorer') = (New-UA 50 (Get-Date))
}
function Get-Item { param([Parameter(Position=0)]$Path, $LiteralPath)
  if ($Path -like '*UserAssist*') { $o = [pscustomobject]@{ Data = $global:ua }; $o | Add-Member ScriptMethod GetValueNames { ,([string[]]@($this.Data.Keys)) }; $o | Add-Member ScriptMethod GetValue { param($n) ,$this.Data[$n] }; return $o }
  $p = "$LiteralPath$Path"; $d = @{ 'chrome' = 'Google Chrome'; 'OUTLOOK' = 'Microsoft Outlook'; 'EXCEL' = 'Microsoft Excel' }
  $leaf = [IO.Path]::GetFileNameWithoutExtension(($p -split '\\')[-1]); if ($d[$leaf]) { [pscustomobject]@{ VersionInfo = [pscustomobject]@{ FileDescription = $d[$leaf] } } } else { throw 'nope' } }
function New-Object { param([Parameter(Position=0)]$TypeName, [Parameter(Position=1)]$ArgumentList, $ComObject)
  if ($ComObject -eq 'Microsoft.Update.Session') { $s = [pscustomobject]@{}; $s | Add-Member ScriptMethod CreateUpdateSearcher { $x=[pscustomobject]@{}; $x | Add-Member ScriptMethod Search { param($q) [pscustomobject]@{ Updates = [pscustomobject]@{ Count = $(if ($bad) { 7 } else { 0 }) } } }; $x }; return $s }
  if ($ComObject) { throw 'no COM here' }
  if ($null -ne $ArgumentList) { Microsoft.PowerShell.Utility\New-Object -TypeName $TypeName -ArgumentList $ArgumentList } else { Microsoft.PowerShell.Utility\New-Object -TypeName $TypeName } }
$collector = Join-Path $PSScriptRoot '../collectors/windows/Invoke-HealthCheck.ps1'
if ($Skip) { & $collector -OutputDir $OutputDir -Skip $Skip } else { & $collector -OutputDir $OutputDir }
