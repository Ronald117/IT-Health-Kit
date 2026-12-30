#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Sets up a daily IT Health Kit check on this Windows PC, then runs it once to prove it works.

.DESCRIPTION
    Copies the collector to C:\Program Files\ITHealthKit and creates a scheduled task that
    runs it as SYSTEM. Program Files matters: anything SYSTEM runs must live where ordinary
    users can't edit it.

    SYSTEM connects to a network share as the computer itself. In a domain, give
    "Domain Computers" write access to the share. Without a domain that doesn't work, so use
    -UseShareAccount to save a user name and password that has access to the share.

.PARAMETER OutputDir
    Shared folder as a full network path, such as \\fileserver\IT\health-data.

.PARAMETER Time
    When to run each day, 24-hour clock. Default: 12:00. A missed run happens at next start.

.PARAMETER UseShareAccount
    Ask for an account that can write to the share. Use a dedicated account with access to
    only this folder. The password is encrypted for this PC and readable only by
    administrators and SYSTEM, so a local administrator could recover it.

.PARAMETER Uninstall
    Remove the scheduled task, the saved account, and the copied collector.

.EXAMPLE
    .\Install-ScheduledCheck.ps1 -OutputDir \\fileserver\IT\health-data -UseShareAccount
#>
[CmdletBinding()]
param(
    [string]$OutputDir,
    [string]$Time = '12:00',
    [switch]$UseShareAccount,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$taskName = 'IT Health Check'
$installDir = Join-Path -Path $env:ProgramFiles -ChildPath 'ITHealthKit'
$collector = Join-Path -Path $installDir -ChildPath 'Invoke-HealthCheck.ps1'
$credFile = Join-Path -Path $installDir -ChildPath 'share-account.json'
$errorLog = Join-Path -Path $installDir -ChildPath 'last-error.txt'

if ($Uninstall) {
    $problems = @()
    try {
        # Filtering the full list means "not found" isn't an error, so any error here is a real one
        Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskName -eq $taskName -and $_.TaskPath -eq '\' } |
            Unregister-ScheduledTask -Confirm:$false -ErrorAction Stop
    } catch { $problems += "scheduled task '$taskName': $($_.Exception.Message)" }
    foreach ($f in $credFile, $collector, $errorLog) {
        try { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
        catch { $problems += "${f}: $($_.Exception.Message)" }
    }
    if ($problems) {
        Write-Warning "The uninstall didn't finish. Couldn't remove:"
        $problems | ForEach-Object { Write-Warning "  $_" }
        exit 1
    }
    Write-Host 'Removed the scheduled check from this PC.'
    return
}

if (-not $OutputDir) { throw 'Add -OutputDir with the shared folder, such as \\fileserver\IT\health-data' }
$OutputDir = $OutputDir.TrimEnd('\')
$isShare = $OutputDir -match '^\\\\[^\\]+\\[^\\]+'
if (-not $isShare) {
    if ($OutputDir -notmatch '^[A-Za-z]:\\') { throw 'OutputDir must be a full path, such as \\fileserver\IT\health-data' }
    $drive = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($OutputDir.Substring(0, 2))'"
    if ($drive.DriveType -eq 4) { throw "$($OutputDir.Substring(0, 2)) is a mapped drive, which SYSTEM can't see. Use the network path instead: $($drive.ProviderName)" }
    if ($UseShareAccount) { throw '-UseShareAccount only applies to a network path' }
}

New-Item -ItemType Directory -Path $installDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'Invoke-HealthCheck.ps1') -Destination $collector -Force
Unblock-File -LiteralPath $collector

$arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$collector`" -OutputDir `"$OutputDir`" -ErrorLog `"$errorLog`" -Quiet"
if ($UseShareAccount) {
    $server = $OutputDir.Split('\')[2]
    $cred = Get-Credential -Message "Account that can write to $OutputDir (for an account on that computer: $server\name)"
    if (-not $cred) { throw 'No account entered' }
    Add-Type -AssemblyName System.Security
    # Lock the file down before the password goes in
    Set-Content -LiteralPath $credFile -Value '' -Encoding UTF8
    & icacls $credFile /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
    if ($LASTEXITCODE -ne 0) { Remove-Item -LiteralPath $credFile -Force; throw "Couldn't restrict access to $credFile, so the account wasn't saved" }
    $bytes = [Text.Encoding]::UTF8.GetBytes($cred.GetNetworkCredential().Password)
    $locked = [Security.Cryptography.ProtectedData]::Protect($bytes, $null, 'LocalMachine')
    @{ user = $cred.UserName; password = [Convert]::ToBase64String($locked) } | ConvertTo-Json | Set-Content -LiteralPath $credFile -Encoding UTF8
    $arguments += " -ShareCredential `"$credFile`""
} elseif (Test-Path -LiteralPath $credFile) {
    Remove-Item -LiteralPath $credFile -Force
}

$task = @{
    TaskName    = $taskName
    Description = 'Writes this computer''s health check to the shared folder for IT Health Kit.'
    Action      = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arguments
    Trigger     = New-ScheduledTaskTrigger -Daily -At $Time
    Principal   = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    Settings    = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
}
Register-ScheduledTask @task -Force | Out-Null

if (Test-Path -LiteralPath $errorLog) { Remove-Item -LiteralPath $errorLog -Force }
Write-Host 'Scheduled. Running it once now to check that it can save its results (this can take a minute or two)...'
Start-ScheduledTask -TaskName $taskName
$deadline = (Get-Date).AddMinutes(10)
do {
    Start-Sleep -Seconds 2
    $code = (Get-ScheduledTaskInfo -TaskName $taskName).LastTaskResult
    $busy = $code -in 267009, 267011 -or (Get-ScheduledTask -TaskName $taskName).State -in 'Running', 'Queued'
} while ($busy -and (Get-Date) -lt $deadline)

if ($busy) {
    Write-Warning 'Still running after 10 minutes. Check the result in Task Scheduler.'
} elseif ($code -eq 0) {
    Write-Host "It works. This PC will report to $OutputDir every day at $Time." -ForegroundColor Green
} else {
    Write-Warning "The task is scheduled, but the test run failed (code $code), so this PC isn't reporting yet."
    if (Test-Path -LiteralPath $errorLog) { Write-Warning "Reason: $("$(Get-Content -LiteralPath $errorLog -Raw)".Trim())" }
    else { Write-Warning "The check didn't save a reason. To see the error, run this: powershell -ExecutionPolicy Bypass -File `"$collector`" -OutputDir `"$OutputDir`"" }
    if ($isShare -and -not $UseShareAccount) { Write-Warning 'If the reason is about access or signing in, run this again with -UseShareAccount, or give "Domain Computers" write access.' }
    elseif ($UseShareAccount) { Write-Warning 'If the reason is about access or signing in, check the account name, password, and its write access to the folder.' }
    exit 1
}
