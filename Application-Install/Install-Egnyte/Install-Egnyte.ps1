<#
.SYNOPSIS
    Installs or upgrades the Egnyte Desktop App (64-bit) silently, built for RMM deployment.

.DESCRIPTION
    Downloads the latest 64-bit Egnyte Desktop App MSI from Egnyte's CDN, verifies its
    digital signature, and installs it with the machine's restart suppressed. The restart
    needed to finish the install is left to you or your RMM.

    What it does, in order:
      1. Relaunches itself in 64-bit PowerShell if started from a 32-bit host
      2. Validates input, then runs pre-flight checks (elevation, 64-bit OS, disk space,
         pending reboot, another copy of this script already running)
      3. Downloads the MSI (with retries) and checks its Authenticode signature
      4. Skips the install if the same or a newer 64-bit version is already installed
      5. Waits for any other Windows Installer job to finish, then installs
         (retries if msiexec returns 1618, "another installation in progress")
      6. Confirms the app is registered afterwards and writes a reboot-required marker

    Restart handling: per Egnyte's mass deployment guidance, ED_UPDATE_ON_BOOT=1 is
    required whenever the restart is suppressed (/norestart or REBOOT=ReallySuppress).
    This script always sets all three.

.PARAMETER DownloadUrl
    MSI download URL. Defaults to Egnyte's "latest" 64-bit installer.

.PARAMETER MsiProperties
    Extra MSI properties to pass to msiexec, space separated.
    Example: 'ED_DRIVE_DOMAIN=example ED_DRIVE_LABEL=Example ED_DRIVE_SSO=1'

.PARAMETER MinFreeGB
    Minimum free space required on the system drive, in GB. Default 2.

.PARAMETER AbortOnPendingReboot
    Stop without installing if Windows already has a reboot pending. Default: off
    (the pending reboot is only reported as a warning).

.PARAMETER RebootExitCode
    Exit code to return when the install succeeded but a restart is still needed.
    0 (default) so RMMs that treat any non-zero code as failure report success.
    Use 3010 for tools that understand it (SCCM/MECM, Intune Win32 apps, PDQ).

.PARAMETER LogDirectory
    Where the transcript and verbose MSI log are written.
    Default: $env:ProgramData\RMM\Logs

.EXAMPLE
    .\Install-Egnyte.ps1

.EXAMPLE
    .\Install-Egnyte.ps1 -MsiProperties 'ED_DRIVE_DOMAIN=example ED_DRIVE_SSO=1' -RebootExitCode 3010

.NOTES
    Requires:  Windows PowerShell 5.1, Windows 10/11 64-bit, run elevated (SYSTEM via RMM is fine)
    Exit codes: 0 = installed / already current (see -RebootExitCode), 1 = failed or blocked
    Author:    boorboki
    Source:    https://github.com/boorboki/PowerShell-Endpoint-Automation
    License:   MIT
#>

[CmdletBinding()]
param(
    [string]$DownloadUrl = 'https://egnyte-cdn.egnyte.com/egnytedrive/win/en-us/latest/EgnyteConnectWin.msi?archType=x64',
    [string]$MsiProperties = '',
    [int]$MinFreeGB = 2,
    [switch]$AbortOnPendingReboot,
    [int]$RebootExitCode = 0,
    [string]$LogDirectory = "$env:ProgramData\RMM\Logs"
)

#region ---- Fixed settings -------------------------------------------------
$AppDisplayName     = 'Egnyte Desktop App'   # DisplayName in the Uninstall registry key
$ExpectedSigner     = 'O="Egnyte, Inc."'     # must appear in the MSI signer's subject
$DefaultInstallDir  = "$env:ProgramFiles\Egnyte Connect"
$WorkDirectory      = "$env:ProgramData\RMM\Egnyte"
$RebootMarker       = Join-Path $WorkDirectory 'REBOOT_REQUIRED.txt'
$MsiWaitTimeoutSec  = 900
$MaxInstallAttempts = 3
$DownloadRetries    = 3
#endregion

#region ---- Relaunch in 64-bit PowerShell if needed ------------------------
# A 32-bit host on 64-bit Windows sees a redirected registry (HKLM:\SOFTWARE -> WOW6432Node)
# and cannot detect the 64-bit app.
if ($env:PROCESSOR_ARCHITEW6432 -and $PSCommandPath) {
    $ps64 = "$env:WINDIR\SysNative\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path $ps64) {
        $forward = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
        foreach ($p in $PSBoundParameters.GetEnumerator()) {
            if ($p.Value -is [switch]) { if ($p.Value) { $forward += "-$($p.Key)" } }
            else { $forward += "-$($p.Key)"; $forward += "$($p.Value)" }
        }
        & $ps64 @forward
        exit $LASTEXITCODE
    }
}
#endregion

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

function Write-Info  { param([string]$m) Write-Output "[Info] $m" }
function Write-Warn  { param([string]$m) Write-Output "[Warn] $m" }
function Write-Err   { param([string]$m) Write-Output "[Error] $m" }

#region ---- RMM script variables (environment variables) override parameters
# Each is optional. Booleans accept true/false, 1/0, yes/no.
function ConvertTo-Bool { param([string]$v) return ($v -match '^(1|true|yes|on)$') }

$InputErrors = @()
if ($env:downloadUrl)          { $DownloadUrl          = $env:downloadUrl }
if ($env:msiProperties)        { $MsiProperties        = $env:msiProperties }
if ($env:logDirectory)         { $LogDirectory         = $env:logDirectory }
if ($env:abortOnPendingReboot) { $AbortOnPendingReboot = [switch](ConvertTo-Bool $env:abortOnPendingReboot) }
if ($env:minFreeGB) {
    $n = 0
    if ([int]::TryParse($env:minFreeGB, [ref]$n)) { $MinFreeGB = $n } else { $InputErrors += "minFreeGB '$env:minFreeGB' is not a whole number." }
}
if ($env:rebootExitCode) {
    $n = 0
    if ([int]::TryParse($env:rebootExitCode, [ref]$n)) { $RebootExitCode = $n } else { $InputErrors += "rebootExitCode '$env:rebootExitCode' is not a whole number." }
}
#endregion

#region ---- Validate input (nothing is changed before this passes) ---------
if ($DownloadUrl -notmatch '^https://') { $InputErrors += "DownloadUrl must start with https:// (got '$DownloadUrl')." }
if ($MinFreeGB -lt 0)                  { $InputErrors += 'MinFreeGB cannot be negative.' }
if ($RebootExitCode -notin 0, 3010)    { $InputErrors += "RebootExitCode must be 0 or 3010 (got $RebootExitCode)." }
if ($MsiProperties -match '(?i)\b(REBOOT|ED_UPDATE_ON_BOOT|ALLUSERS)\s*=') {
    $InputErrors += 'MsiProperties must not set REBOOT, ED_UPDATE_ON_BOOT or ALLUSERS; the script sets these.'
}
if ($MsiProperties -match '(^|\s)/') { $InputErrors += 'MsiProperties takes PROPERTY=value pairs only, not msiexec switches.' }

if ($InputErrors) {
    $InputErrors | ForEach-Object { Write-Err $_ }
    Write-Err 'Input validation failed. Nothing was changed.'
    exit 1
}
#endregion

$Stamp      = Get-Date -Format 'yyyyMMdd-HHmmss'
$Installer  = Join-Path $WorkDirectory 'EgnyteDesktopApp_x64.msi'
$MsiLog     = Join-Path $LogDirectory "Egnyte-MSI-$Stamp.log"
$Transcript = Join-Path $LogDirectory "Egnyte-Install-$Stamp.log"
$script:Lock = $null

function Stop-Script {
    param([int]$Code, [string]$Message, [switch]$IsError)
    if ($Message) { if ($IsError) { Write-Err $Message } else { Write-Info $Message } }
    Write-Info "Exit code: $Code"
    if ($script:Lock) { try { $script:Lock.ReleaseMutex() } catch { }; $script:Lock.Dispose() }
    # Keep the MSI after a failure so it can be inspected; remove it otherwise
    if ((Test-Path $Installer) -and -not $IsError) { Remove-Item $Installer -Force -ErrorAction SilentlyContinue }
    try { Stop-Transcript | Out-Null } catch { }
    exit $Code
}

function Get-EgnyteInstall {
    $hives = [ordered]@{
        'x64' = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'x86' = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    }
    foreach ($arch in $hives.Keys) {
        Get-ItemProperty -Path $hives[$arch] -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like "$AppDisplayName*" } |
            Select-Object DisplayName, DisplayVersion, InstallLocation, @{ n = 'Arch'; e = { $arch } }
    }
}

function Get-MsiProductVersion {
    param([string]$Path)
    try {
        $wi = New-Object -ComObject WindowsInstaller.Installer
        $db = $wi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $wi, @($Path, 0))
        $vw = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='ProductVersion'"))
        [void]$vw.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $vw, $null)
        $rec = $vw.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $vw, $null)
        $val = $null
        if ($rec) { $val = $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1) }
        [void]$vw.GetType().InvokeMember('Close', 'InvokeMethod', $null, $vw, $null)
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($wi)
        if ($val) { return ([string]$val).Trim() }
    } catch { }
    return $null
}

function Get-PendingReboot {
    $reasons = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons += 'CBS' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons += 'WindowsUpdate' }
    $pfro = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
    if ($pfro -and $pfro.PendingFileRenameOperations) { $reasons += 'PendingFileRename' }
    return $reasons
}

function Wait-MsiIdle {
    # Global\_MSIExecute exists while Windows Installer is running an install transaction
    param([int]$TimeoutSec)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        try {
            $m = [Threading.Mutex]::OpenExisting('Global\_MSIExecute')
            $m.Dispose()
            Write-Info "Another MSI installation is running. Waiting... ($([int]$sw.Elapsed.TotalSeconds)s)"
            Start-Sleep -Seconds 15
        } catch [Threading.WaitHandleCannotBeOpenedException] {
            return $true
        } catch {
            return $true   # e.g. access denied: don't block on a check we can't perform
        }
    }
    return $false
}

#region ---- Logging --------------------------------------------------------
try {
    New-Item -ItemType Directory -Path $WorkDirectory, $LogDirectory -Force | Out-Null
    Start-Transcript -Path $Transcript -Force | Out-Null
} catch {
    Write-Warn "Could not start transcript in '$LogDirectory': $($_.Exception.Message)"
}

try {
    $proto = [Net.SecurityProtocolType]::Tls12
    if ([Enum]::GetNames([Net.SecurityProtocolType]) -contains 'Tls13') { $proto = $proto -bor [Net.SecurityProtocolType]::Tls13 }
    [Net.ServicePointManager]::SecurityProtocol = $proto
} catch { }

Write-Info "Egnyte Desktop App install started $(Get-Date -Format s) on $env:COMPUTERNAME"
#endregion

#region ---- Pre-flight -----------------------------------------------------
$script:Lock = New-Object Threading.Mutex($false, 'Global\PSEndpointAutomation_Install-Egnyte')
if (-not $script:Lock.WaitOne(0)) {
    $script:Lock.Dispose(); $script:Lock = $null
    Stop-Script 1 'Another copy of this script is already running.' -IsError
}

$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-Script 1 'Not running elevated. Run as SYSTEM or from an elevated prompt.' -IsError
}

if (-not [Environment]::Is64BitOperatingSystem) {
    Stop-Script 1 '32-bit Windows detected. The Egnyte Desktop App is 64-bit only from version 4.2.1.' -IsError
}
$osArch = (Get-CimInstance Win32_OperatingSystem).OSArchitecture
Write-Info "OS architecture: $osArch | 64-bit PowerShell: $([Environment]::Is64BitProcess)"
if ($osArch -match 'ARM') { Write-Warn 'ARM64 device. The x64 build runs under emulation; confirm Egnyte supports this hardware.' }

# Clear a reboot marker left by an earlier run if the machine has restarted since
if (Test-Path $RebootMarker) {
    $lastBoot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    if ($lastBoot -gt (Get-Item $RebootMarker).LastWriteTime) {
        Remove-Item $RebootMarker -Force
        Write-Info 'Machine has restarted since the last install. Cleared reboot marker.'
    }
}

$freeGB = [math]::Round((Get-PSDrive ($env:SystemDrive.TrimEnd(':'))).Free / 1GB, 1)
if ($freeGB -lt $MinFreeGB) { Stop-Script 1 "Only $freeGB GB free on $env:SystemDrive (need $MinFreeGB GB)." -IsError }

$pending = Get-PendingReboot
if ($pending) {
    Write-Warn "Windows already has a reboot pending: $($pending -join ', ')"
    if ($AbortOnPendingReboot) { Stop-Script 1 'Stopping because AbortOnPendingReboot is set.' -IsError }
}

$existing = @(Get-EgnyteInstall)
if ($existing) {
    foreach ($e in $existing) { Write-Info "Found: $($e.DisplayName) $($e.DisplayVersion) [$($e.Arch)]" }
} else {
    Write-Info 'No existing Egnyte Desktop App found.'
}
#endregion

#region ---- Download and verify -------------------------------------------
$downloaded = $false
for ($i = 1; $i -le $DownloadRetries -and -not $downloaded; $i++) {
    try {
        Write-Info "Downloading (attempt $i of $DownloadRetries): $DownloadUrl"
        Invoke-WebRequest -Uri $DownloadUrl -OutFile $Installer -UseBasicParsing
        $downloaded = $true
    } catch {
        Write-Warn "Download failed: $($_.Exception.Message)"
        if ($i -lt $DownloadRetries) { Start-Sleep -Seconds (10 * $i) }
    }
}
if (-not $downloaded) { Stop-Script 1 'Download failed after all retries.' -IsError }

Write-Info "Downloaded $([math]::Round((Get-Item $Installer).Length / 1MB, 2)) MB"

$sig = Get-AuthenticodeSignature -FilePath $Installer
Write-Info "Signature: $($sig.Status) | $($sig.SignerCertificate.Subject)"
if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notlike "*$ExpectedSigner*") {
    Stop-Script 1 'The MSI signature is not valid or not from Egnyte, Inc. Not installing.' -IsError
}

$msiVersion = Get-MsiProductVersion -Path $Installer
if ($msiVersion) { Write-Info "Downloaded MSI version: $msiVersion" } else { Write-Warn 'Could not read the MSI version.' }

$current64 = $existing | Where-Object { $_.Arch -eq 'x64' } | Select-Object -First 1
if ($current64 -and $msiVersion) {
    try {
        if ([version]$current64.DisplayVersion -ge [version]$msiVersion) {
            Stop-Script 0 "Already up to date ($($current64.DisplayVersion)). Nothing to do."
        }
        Write-Info "Upgrading $($current64.DisplayVersion) -> $msiVersion"
    } catch {
        Write-Warn 'Could not compare versions. Continuing with install.'
    }
}
#endregion

#region ---- Install --------------------------------------------------------
$ArgumentList = @(
    '/i', "`"$Installer`"",
    'ALLUSERS=1',
    'ED_UPDATE_ON_BOOT=1',
    'REBOOT=ReallySuppress'
)
if ($MsiProperties.Trim()) { $ArgumentList += ($MsiProperties.Trim() -split '\s+') }
$ArgumentList += @('/norestart', '/qn', '/l*v', "`"$MsiLog`"")

$exitCode = $null
for ($attempt = 1; $attempt -le $MaxInstallAttempts; $attempt++) {
    if (-not (Wait-MsiIdle -TimeoutSec $MsiWaitTimeoutSec)) {
        Write-Warn "Windows Installer still busy after $MsiWaitTimeoutSec seconds. Trying anyway."
    }
    Write-Info "Running msiexec (attempt $attempt of $MaxInstallAttempts): $($ArgumentList -join ' ')"
    $proc = Start-Process -FilePath "$env:WINDIR\System32\msiexec.exe" -ArgumentList $ArgumentList -Wait -PassThru -NoNewWindow
    $exitCode = $proc.ExitCode
    Write-Info "msiexec exit code: $exitCode"
    if ($exitCode -ne 1618) { break }
    if ($attempt -lt $MaxInstallAttempts) { Start-Sleep -Seconds 60 }
}
#endregion

#region ---- Result and verification ----------------------------------------
if ($exitCode -notin 0, 3010, 1641) {
    $reason = switch ($exitCode) {
        1603    { 'Fatal error during installation.' }
        1618    { 'Another installation was in progress on every attempt. Re-run later.' }
        1625    { 'Installation blocked by system policy.' }
        default { 'Installation failed.' }
    }
    Stop-Script 1 "$reason msiexec returned $exitCode. Verbose log: $MsiLog" -IsError
}

$after = Get-EgnyteInstall | Where-Object { $_.Arch -eq 'x64' } | Select-Object -First 1
if (-not $after) {
    Stop-Script 1 "msiexec returned $exitCode but $AppDisplayName (64-bit) is not registered. Verbose log: $MsiLog" -IsError
}

$location = $after.InstallLocation
if (-not $location -and (Test-Path $DefaultInstallDir)) { $location = $DefaultInstallDir }
Write-Info "Installed: $($after.DisplayName) $($after.DisplayVersion) at $location"

if (Get-EgnyteInstall | Where-Object { $_.Arch -eq 'x86' }) {
    Write-Warn 'A 32-bit Egnyte entry is still registered. It may clear after the restart; check again if it persists.'
}

if ($exitCode -eq 1641) {
    Stop-Script 0 'Installed. The installer started a restart.'
}

# The 64-bit app finishes installing on the next boot (ED_UPDATE_ON_BOOT=1)
try { "Egnyte $($after.DisplayVersion) installed $(Get-Date -Format s). Restart required." | Set-Content -Path $RebootMarker -Force } catch { }
Write-Info 'RESULT: SUCCESS - RESTART REQUIRED to finish the installation.'
Stop-Script $RebootExitCode 'Restart the device (or let your RMM schedule it) to complete setup.'
#endregion
