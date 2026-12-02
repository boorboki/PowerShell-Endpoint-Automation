<#
.SYNOPSIS
    Installs or updates Bluebeam Revu (subscription) silently, built for unattended RMM runs.

.DESCRIPTION
    Downloads the current Bluebeam Revu installer and installs it, with the checks an
    unattended deployment needs:

      - Relaunches in 64-bit PowerShell if the RMM agent started a 32-bit host
      - Validates all input up front; lists every problem and changes nothing if any are found
      - Prevents overlapping runs of this script
      - Pre-flight: elevation, free disk space, pending reboot (warning only)
      - Refuses to update perpetual-license versions (below Revu 21)
      - Downloads with retries; checks file size and Authenticode signature
      - Refuses an installer whose major version isn't the expected one (default 21)
      - Skips the install if the device is already on that version or newer
      - Waits (optionally) for users to close Revu instead of aborting immediately
      - Waits for other Windows Installer activity to finish
      - Runs the installer with a timeout and handles exit codes 0 / 3010 / 1641
      - Verifies the installed version afterwards
      - Writes a transcript log and returns a specific exit code for each failure

    Every parameter can also be set with an environment variable of the same name
    (for example, RMM script variables). Environment variables win over parameters.

.PARAMETER InstallerUrl
    Where to download the installer. Defaults to Bluebeam's "latest full installer" link.
    Set this to a version-specific URL from Bluebeam's download archive to pin a version.

.PARAMETER RequiredMajorVersion
    The installer's major version must match this. Stops an unplanned jump to a new major
    release. Set to 0 to turn the check off. Default: 21.

.PARAMETER WaitForAppMinutes
    Minutes to wait for users to close Revu. 0 = abort straight away if it's open. Default: 0.

.PARAMETER WaitForMsiMinutes
    Minutes to wait for another Windows Installer operation to finish. Default: 15.

.PARAMETER InstallTimeoutMinutes
    Hard limit on how long the installer may run. Default: 45.

.PARAMETER MinFreeSpaceGB
    Minimum free space on the system drive. Default: 5.

.PARAMETER BlockingProcesses
    Comma-separated process names (no .exe) that block the install while running.
    Default: Revu,PbMngr5

.PARAMETER ForceReinstall
    Install even when the device already has the same or a newer version.

.PARAMETER VersionCustomField
    Optional NinjaOne custom field to write the installed version to. Blank = off.

.PARAMETER LogDirectory
    Folder for transcript logs. Default: C:\ProgramData\RMM\Logs

.EXAMPLE
    .\Install-BluebeamRevu.ps1

.EXAMPLE
    .\Install-BluebeamRevu.ps1 -WaitForAppMinutes 30 -BlockingProcesses 'Revu,PbMngr5,OUTLOOK'

.NOTES
    Author:   boorboki
    Requires: Windows 10/11, Windows PowerShell 5.1, elevated (SYSTEM via RMM is fine).
    Inspired by an earlier install script by Aaron J. Stevenson; substantially rewritten.
    See README.md for exit codes and RMM setup.
#>
[CmdletBinding()]
param(
    [string]$InstallerUrl          = 'https://bluebeam.com/FullRevuTRIAL',
    [string]$RequiredMajorVersion  = '21',
    [string]$WaitForAppMinutes     = '0',
    [string]$WaitForMsiMinutes     = '15',
    [string]$InstallTimeoutMinutes = '45',
    [string]$MinFreeSpaceGB        = '5',
    [string]$BlockingProcesses     = 'Revu,PbMngr5',
    [switch]$ForceReinstall,
    [string]$VersionCustomField    = '',
    [string]$LogDirectory          = (Join-Path $env:ProgramData 'RMM\Logs')
)

# ---------------------------------------------------------------------------
# Fixed settings
# ---------------------------------------------------------------------------
$SignerPattern  = 'Bluebeam|Nemetschek'   # Authenticode signer must match this
$MinInstallerMB = 100                      # anything smaller is an error page or truncated
$InstallArgs    = '/silent IGNORE_RBT=1'
$LogsToKeep     = 10
$MutexName      = 'Global\PSEndpointAutomation_Install-BluebeamRevu'

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------------------
# Relaunch in 64-bit PowerShell if started from a 32-bit host.
# Otherwise registry reads are redirected and 64-bit uninstall entries are missed.
# Environment-variable overrides are inherited by the child process.
# ---------------------------------------------------------------------------
if ($env:PROCESSOR_ARCHITEW6432 -eq 'AMD64' -and $PSCommandPath) {
    $ps64    = Join-Path $env:WINDIR 'SysNative\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [System.Management.Automation.SwitchParameter]) {
            if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" }
        }
        else { $argList += "-$($kv.Key)", "`"$($kv.Value)`"" }
    }
    & $ps64 @argList
    exit $LASTEXITCODE
}

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
function Write-Info  { param([string]$Message) Write-Output "[Info] $Message" }
function Write-Warn  { param([string]$Message) Write-Output "[Warn] $Message" }
function Write-Err   { param([string]$Message) Write-Output "[Error] $Message" }

function Stop-WithCode {
    param([int]$Code, [string]$Message)
    $ex = [System.Exception]::new($Message)
    $ex.Data['ExitCode'] = $Code
    throw $ex
}

# ---------------------------------------------------------------------------
# Input: environment variables override parameters, then validate everything
# ---------------------------------------------------------------------------
function Get-Setting {
    param([string]$Name, $Default)
    $envValue = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($envValue)) { return $Default }
    return $envValue.Trim()
}

function ConvertTo-IntSetting {
    param([string]$Name, [string]$Value, [int]$Min, [int]$Max, [System.Collections.Generic.List[string]]$Problems)
    $n = 0
    if (-not [int]::TryParse($Value, [ref]$n) -or $n -lt $Min -or $n -gt $Max) {
        $Problems.Add("$Name must be a whole number from $Min to $Max (got '$Value').")
        return $null
    }
    return $n
}

$problems = [System.Collections.Generic.List[string]]::new()

$cfgUrl        = Get-Setting 'installerUrl'          $InstallerUrl
$cfgMajor      = ConvertTo-IntSetting 'RequiredMajorVersion'  (Get-Setting 'requiredMajorVersion'  $RequiredMajorVersion)  0 99   $problems
$cfgWaitApp    = ConvertTo-IntSetting 'WaitForAppMinutes'     (Get-Setting 'waitForAppMinutes'     $WaitForAppMinutes)     0 480  $problems
$cfgWaitMsi    = ConvertTo-IntSetting 'WaitForMsiMinutes'     (Get-Setting 'waitForMsiMinutes'     $WaitForMsiMinutes)     0 240  $problems
$cfgTimeout    = ConvertTo-IntSetting 'InstallTimeoutMinutes' (Get-Setting 'installTimeoutMinutes' $InstallTimeoutMinutes) 5 240  $problems
$cfgMinFreeGB  = ConvertTo-IntSetting 'MinFreeSpaceGB'        (Get-Setting 'minFreeSpaceGB'        $MinFreeSpaceGB)        1 500  $problems
$cfgProcs      = @((Get-Setting 'blockingProcesses' $BlockingProcesses) -split ',' |
                   ForEach-Object { $_.Trim() -replace '\.exe$', '' } | Where-Object { $_ })
$cfgField      = Get-Setting 'versionCustomField' $VersionCustomField
$LogDir        = Get-Setting 'logDirectory' $LogDirectory

$forceRaw = Get-Setting 'forceReinstall' $null
if ($null -eq $forceRaw) { $cfgForce = [bool]$ForceReinstall }
elseif ($forceRaw -match '^(true|1|yes)$')  { $cfgForce = $true }
elseif ($forceRaw -match '^(false|0|no)$')  { $cfgForce = $false }
else { $problems.Add("ForceReinstall must be true or false (got '$forceRaw')."); $cfgForce = $false }

if ($cfgUrl -notmatch '^https://\S+$') { $problems.Add("InstallerUrl must be an https:// URL (got '$cfgUrl').") }
if (-not $cfgProcs.Count)              { $problems.Add('BlockingProcesses must list at least one process name.') }
if ([string]::IsNullOrWhiteSpace($LogDir)) { $problems.Add('LogDirectory cannot be empty.') }
if ($cfgField -and $cfgField -notmatch '^[A-Za-z][A-Za-z0-9]*$') {
    $problems.Add("VersionCustomField must be a field name of letters and numbers (got '$cfgField').")
}

if ($problems.Count) {
    foreach ($p in $problems) { Write-Err $p }
    Write-Err 'No changes were made.'
    exit 1
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function ConvertTo-Version {
    param([string]$Value)
    if (-not $Value) { return $null }
    $m = [regex]::Match($Value, '\d+(\.\d+){0,3}')
    if (-not $m.Success) { return $null }
    $v = $m.Value
    if ($v -notmatch '\.') { $v += '.0' }
    return [version]$v
}

function Get-InstalledRevu {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty -Path $paths -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like 'Bluebeam Revu*' -and $_.DisplayVersion } |
        ForEach-Object {
            [pscustomobject]@{
                Name    = $_.DisplayName
                Version = ConvertTo-Version $_.DisplayVersion
                Raw     = $_.DisplayVersion
            }
        } |
        Where-Object { $_.Version } |
        Sort-Object Version -Descending
}

function Test-MsiBusy {
    # Windows Installer holds this mutex while any MSI install is running
    try {
        $m = [System.Threading.Mutex]::OpenExisting('Global\_MSIExecute')
        $m.Dispose()
        return $true
    }
    catch { return $false }
}

function Wait-MsiIdle {
    param([int]$Minutes)
    $deadline = (Get-Date).AddMinutes($Minutes)
    while (Test-MsiBusy) {
        if ((Get-Date) -ge $deadline) { return $false }
        Write-Info 'Another Windows Installer operation is running. Checking again in 30 seconds.'
        Start-Sleep -Seconds 30
    }
    return $true
}

function Get-BlockingProcess {
    Get-Process -Name $cfgProcs -IncludeUserName -ErrorAction SilentlyContinue
}

function Test-PendingReboot {
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
}

function Set-VersionField {
    param([string]$Value)
    if (-not $cfgField) { return }
    if (-not (Get-Command 'Ninja-Property-Set' -ErrorAction SilentlyContinue)) {
        Write-Warn "VersionCustomField is set but Ninja-Property-Set isn't available. Skipping."
        return
    }
    try { Ninja-Property-Set $cfgField $Value | Out-Null }
    catch { Write-Warn "Could not write custom field '$cfgField': $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
$ExitCode  = 0
$Mutex     = $null
$HasMutex  = $false
$WorkDir   = Join-Path $env:TEMP ('Install-BluebeamRevu_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$Installer = Join-Path $WorkDir 'BluebeamRevu.exe'
$LogFile   = $null

try {
    if (-not (Test-Path $LogDir)) { New-Item -Path $LogDir -ItemType Directory -Force | Out-Null }
    $LogFile = Join-Path $LogDir ('Install-BluebeamRevu_{0}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Start-Transcript -Path $LogFile -Force | Out-Null
    Get-ChildItem $LogDir -Filter 'Install-BluebeamRevu_*.log' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -Skip $LogsToKeep |
        Remove-Item -Force -ErrorAction SilentlyContinue
}
catch { Write-Warn "Logging to file is unavailable: $($_.Exception.Message)" }

try {
    Write-Info "Device: $env:COMPUTERNAME | Account: $([Security.Principal.WindowsIdentity]::GetCurrent().Name) | PowerShell $($PSVersionTable.PSVersion)"

    # --- Single-instance guard ---------------------------------------------------
    $Mutex = New-Object System.Threading.Mutex($false, $MutexName)
    try { $HasMutex = $Mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $HasMutex = $true }   # previous run died; we own it now
    if (-not $HasMutex) { Stop-WithCode 14 'Another copy of this script is already running.' }

    # --- Elevation -----------------------------------------------------------------
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Stop-WithCode 2 'This script must run elevated (SYSTEM or a local administrator).'
    }

    # --- TLS 1.2 -------------------------------------------------------------------
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # --- Current state -------------------------------------------------------------
    $installed  = @(Get-InstalledRevu)
    $OldVersion = if ($installed.Count) { $installed[0].Version } else { $null }
    if ($installed.Count -gt 1) {
        Write-Warn ('More than one Revu entry found: ' + (($installed | ForEach-Object { "$($_.Name) [$($_.Raw)]" }) -join '; '))
    }
    Write-Info ('Installed version: ' + $(if ($OldVersion) { $OldVersion } else { 'none' }))

    # --- Perpetual-license guard ---------------------------------------------------
    if ($OldVersion -and $OldVersion.Major -lt 21) {
        Stop-WithCode 11 "Revu $OldVersion is a perpetual-license version. Not updating it to a subscription version."
    }

    # --- Disk space ----------------------------------------------------------------
    $sysDrive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'"
    $freeGB   = [math]::Round($sysDrive.FreeSpace / 1GB, 1)
    if ($freeGB -lt $cfgMinFreeGB) { Stop-WithCode 13 "Only $freeGB GB free on $env:SystemDrive. Need at least $cfgMinFreeGB GB." }
    Write-Info "Free space on ${env:SystemDrive}: $freeGB GB"

    # --- Pending reboot (warning only) --------------------------------------------
    if (Test-PendingReboot) { Write-Warn 'A reboot is already pending. The install may fail or need a reboot to finish.' }

    # --- Download with retries -----------------------------------------------------
    New-Item -Path $WorkDir -ItemType Directory -Force | Out-Null
    $downloaded = $false
    for ($i = 1; $i -le 3 -and -not $downloaded; $i++) {
        try {
            Write-Info "Downloading installer (attempt $i of 3) from $cfgUrl"
            Invoke-WebRequest -Uri $cfgUrl -OutFile $Installer -UseBasicParsing
            $downloaded = $true
        }
        catch {
            Write-Warn "Download attempt $i failed: $($_.Exception.Message)"
            if ($i -lt 3) { Start-Sleep -Seconds (15 * $i) }
        }
    }
    if (-not $downloaded) { Stop-WithCode 20 'Download failed after 3 attempts.' }

    # --- Validate the download -----------------------------------------------------
    $sizeMB = [math]::Round((Get-Item $Installer).Length / 1MB, 1)
    if ($sizeMB -lt $MinInstallerMB) { Stop-WithCode 20 "Installer is only $sizeMB MB. It is probably an error page or an incomplete download." }

    $sig = Get-AuthenticodeSignature -FilePath $Installer
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch $SignerPattern) {
        Stop-WithCode 20 "Installer signature check failed. Status: $($sig.Status). Signer: $($sig.SignerCertificate.Subject)"
    }
    Write-Info "Installer is $sizeMB MB and signed by $($sig.SignerCertificate.Subject)"

    # --- Installer version checks --------------------------------------------------
    $InstallerVersion = ConvertTo-Version (Get-Item $Installer).VersionInfo.ProductVersion
    Write-Info ('Installer version: ' + $(if ($InstallerVersion) { $InstallerVersion } else { 'unknown' }))

    if ($cfgMajor -gt 0) {
        if (-not $InstallerVersion) {
            Stop-WithCode 23 "Can't read the installer's version, so it can't be checked against major version $cfgMajor. Set RequiredMajorVersion to 0 to skip this check."
        }
        if ($InstallerVersion.Major -ne $cfgMajor) {
            Stop-WithCode 23 "Installer is major version $($InstallerVersion.Major), expected $cfgMajor. Not installing. Update RequiredMajorVersion once you've tested the new release."
        }
    }

    if (-not $cfgForce -and $OldVersion -and $InstallerVersion -and $OldVersion -ge $InstallerVersion) {
        Write-Info "Already on $OldVersion. Installer is $InstallerVersion. Nothing to do."
        Set-VersionField "$OldVersion"
        return
    }

    # --- Wait for (or abort on) running Revu ---------------------------------------
    # Runs after the version check so nobody is held up when there's no update.
    $deadline = (Get-Date).AddMinutes($cfgWaitApp)
    while ($procs = Get-BlockingProcess) {
        $who = ($procs | ForEach-Object { "$($_.ProcessName) ($($_.UserName))" } | Sort-Object -Unique) -join ', '
        if ((Get-Date) -ge $deadline) { Stop-WithCode 10 "Still running: $who. Stopping to avoid losing unsaved work." }
        Write-Info "Waiting for these to close: $who. Checking again in 60 seconds."
        Start-Sleep -Seconds 60
    }

    # --- Wait for other Windows Installer activity ---------------------------------
    if (-not (Wait-MsiIdle -Minutes $cfgWaitMsi)) {
        Stop-WithCode 12 "Another Windows Installer operation was still running after $cfgWaitMsi minutes."
    }

    # --- Install -------------------------------------------------------------------
    Write-Info "Running installer with: $InstallArgs"
    $proc = Start-Process -FilePath $Installer -ArgumentList $InstallArgs -PassThru -WindowStyle Hidden
    $null = $proc.Handle   # keeps ExitCode readable in Windows PowerShell 5.1
    if (-not $proc.WaitForExit($cfgTimeout * 60 * 1000)) {
        try { $proc | Stop-Process -Force } catch { }
        Stop-WithCode 21 "Installer didn't finish within $cfgTimeout minutes and was stopped."
    }
    $instExit = $proc.ExitCode
    Write-Info "Installer exit code: $instExit"

    # The installer can exit before the MSI it started has finished
    [void](Wait-MsiIdle -Minutes 10)

    $rebootNeeded = $false
    switch ($instExit) {
        0       { }
        3010    { $rebootNeeded = $true }
        1641    { $rebootNeeded = $true }
        default { Stop-WithCode 21 "Installer failed with exit code $instExit." }
    }

    # --- Verify --------------------------------------------------------------------
    $after      = @(Get-InstalledRevu)
    $NewVersion = if ($after.Count) { $after[0].Version } else { $null }
    if (-not $NewVersion) { Stop-WithCode 22 'Revu is not listed as installed after the installer finished.' }
    if ($OldVersion -and $NewVersion -lt $OldVersion) { Stop-WithCode 22 "Version went backwards: $OldVersion to $NewVersion." }
    if ($OldVersion -and $NewVersion -eq $OldVersion -and -not $cfgForce) {
        Stop-WithCode 22 "Installer reported success but the version is still $NewVersion."
    }

    $exe = Get-ChildItem "$env:ProgramFiles\Bluebeam Software\Bluebeam Revu\*\Revu\Revu.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) { Write-Warn 'Revu.exe was not found in the usual location. Check the install path.' }

    Write-Info ('Bluebeam Revu installed: ' + $(if ($OldVersion) { "$OldVersion to " } else { '' }) + "$NewVersion")
    if ($rebootNeeded) { Write-Warn 'The installer says a reboot is needed to finish.' }
    Set-VersionField "$NewVersion"
}
catch {
    $ExitCode = if ($_.Exception.Data.Contains('ExitCode')) { [int]$_.Exception.Data['ExitCode'] } else { 1 }
    Write-Err $_.Exception.Message
}
finally {
    Remove-Item -Path $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    if ($HasMutex) { try { $Mutex.ReleaseMutex() } catch { } }
    if ($Mutex) { $Mutex.Dispose() }
    Write-Info ("Exit code: $ExitCode" + $(if ($LogFile) { " | Log: $LogFile" } else { '' }))
    try { Stop-Transcript | Out-Null } catch { }
}

exit $ExitCode
