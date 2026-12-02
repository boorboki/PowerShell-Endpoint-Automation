<#
  .SYNOPSIS
    Installs or updates the Zoom Outlook Plug-in for classic Outlook.

  .DESCRIPTION
    Downloads the latest Zoom Outlook Plug-in MSI from Zoom, verifies its digital
    signature, skips the install if the same or a newer version is already present,
    waits for any other MSI installation to finish, installs silently for all users,
    and confirms the result.

    Office does not need to be installed first. If Outlook is not found, the installer
    is chosen by Windows architecture. The plug-in registers itself for both 32-bit and
    64-bit Outlook, so it loads once Office is installed later.

    Designed to run unattended as SYSTEM from an RMM. Also works from an elevated
    PowerShell prompt.

  .PARAMETER MsiWaitMinutes
    Maximum minutes to wait for another MSI installation to finish. 1-120. Default 15.

  .PARAMETER DownloadRetries
    Number of download attempts. 1-10. Default 3.

  .PARAMETER ForceReinstall
    Reinstall even if the same or a newer version is already installed.

  .PARAMETER LogPath
    Folder for the script transcript and the verbose MSI log.
    Default: C:\ProgramData\RMM\Logs\ZoomOutlookPlugin

  .EXAMPLE
    .\Install-ZoomOutlookPlugIn.ps1

  .EXAMPLE
    .\Install-ZoomOutlookPlugIn.ps1 -ForceReinstall -MsiWaitMinutes 30

  .NOTES
    Author:  boorboki
    Source:  https://github.com/boorboki/PowerShell-Endpoint-Automation
    License: MIT
    Requires Windows PowerShell 5.1 and admin rights.

    RMM script variables (environment variables) override parameters:
      MsiWaitMinutes, DownloadRetries, ForceReinstall (true/false), LogPath

    Exit codes:
      0     Installed, or already up to date
      1     Bad input, or the install failed (see logs)
      1618  Another installation was still running after the wait period
      3010  Installed, restart required
      Other Raw msiexec exit code
#>

[CmdletBinding()]
param(
  [int]$MsiWaitMinutes = 15,
  [int]$DownloadRetries = 3,
  [switch]$ForceReinstall,
  [string]$LogPath = (Join-Path $env:ProgramData 'RMM\Logs\ZoomOutlookPlugin')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

#region ---------- Settings ----------
$AppName      = 'Zoom Outlook Plug-in'
$DisplayMatch = '^Zoom Outlook Plug-?in'   # Uninstall DisplayName is "Zoom Outlook Plugin"
$AddinMatch   = 'Zoom'                     # Outlook COM add-in ProgID is ZoomOutlookPlugin.OutlookConnector
$SignerMatch  = 'Zoom'                     # Certificate subject is "Zoom Communications, Inc."
$BaseUrl      = 'https://zoom.us/client/latest/ZoomOutlookPluginSetup.msi'
$MutexName    = 'Global\PSEndpointAutomation_ZoomOutlookPlugin'
$ExitCode     = 1
#endregion

#region ---------- Helpers ----------
function Write-Log {
  param(
    [Parameter(Mandatory)][string]$Message,
    [ValidateSet('Info', 'Warn', 'Error')][string]$Level = 'Info'
  )
  # Write-Host keeps function return values clean; RMM output and the transcript both capture it.
  Write-Host ('[{0}] [{1}] {2}' -f $Level, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
}

function Test-IsAdmin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-InstalledApp {
  # Reads both registry views directly, so results are correct from a 32-bit or 64-bit PowerShell host.
  param([Parameter(Mandatory)][string]$Pattern)
  $found = foreach ($view in 'Registry64', 'Registry32') {
    $base = $null
    try {
      $base   = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
      $uninst = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
      if (-not $uninst) { continue }
      foreach ($sub in $uninst.GetSubKeyNames()) {
        $k = $uninst.OpenSubKey($sub)
        if (-not $k) { continue }
        $dn = $k.GetValue('DisplayName')
        if ($dn -and $dn -match $Pattern) {
          [pscustomobject]@{
            Name        = $dn
            Version     = $k.GetValue('DisplayVersion')
            ProductCode = $sub
            View        = $view
          }
        }
        $k.Close()
      }
      $uninst.Close()
    }
    finally { if ($base) { $base.Close() } }
  }
  $found | Sort-Object ProductCode -Unique
}

function Wait-InstalledApp {
  # Polls the registry instead of using a fixed sleep.
  param([string]$Pattern, [int]$TimeoutSeconds = 60)
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  do {
    $app = Get-InstalledApp -Pattern $Pattern
    if ($app) { return $app }
    Start-Sleep -Seconds 5
  } while ((Get-Date) -lt $deadline)
  return $null
}

function Wait-MsiAvailable {
  # Global\_MSIExecute exists while any MSI transaction runs (Windows Update, Office, other RMM jobs).
  param([int]$TimeoutMinutes)
  $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
  while ($true) {
    $busy = $true
    $m = $null
    try { $m = [System.Threading.Mutex]::OpenExisting('Global\_MSIExecute') }
    catch [System.Threading.WaitHandleCannotBeOpenedException] { $busy = $false }
    catch { $busy = $true }   # e.g. access denied means it exists
    finally { if ($m) { $m.Dispose() } }

    if (-not $busy) { return $true }
    if ((Get-Date) -ge $deadline) { return $false }
    Write-Log 'Another MSI installation is in progress. Waiting 30 seconds.'
    Start-Sleep -Seconds 30
  }
}

function Get-OutlookBitness {
  # Outlook add-ins follow Office bitness, not Windows bitness.
  $checks = @(
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'; Name = 'Platform' },
    @{ Path = 'HKLM:\SOFTWARE\Microsoft\Office\16.0\Outlook';             Name = 'Bitness'  },
    @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Office\16.0\Outlook'; Name = 'Bitness'  }
  )
  foreach ($c in $checks) {
    $v = (Get-ItemProperty -Path $c.Path -Name $c.Name -ErrorAction SilentlyContinue).($c.Name)
    if ($v) { return $(if ($v -match '64') { 'x64' } else { 'x86' }) }
  }
  return $null
}

function Get-OutlookAddinRegistration {
  # Machine-wide Outlook COM add-in registration. LoadBehavior 3 = load at startup.
  param([string]$Pattern)
  foreach ($view in 'Registry64', 'Registry32') {
    $base = $null
    try {
      $base   = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
      $addins = $base.OpenSubKey('SOFTWARE\Microsoft\Office\Outlook\Addins')
      if (-not $addins) { continue }
      foreach ($progId in $addins.GetSubKeyNames()) {
        $k = $addins.OpenSubKey($progId)
        if (-not $k) { continue }
        $fn = $k.GetValue('FriendlyName')
        if ($progId -match $Pattern -or ($fn -and $fn -match $Pattern)) {
          [pscustomobject]@{ ProgId = $progId; LoadBehavior = $k.GetValue('LoadBehavior'); View = $view }
        }
        $k.Close()
      }
      $addins.Close()
    }
    finally { if ($base) { $base.Close() } }
  }
}

function Get-MsiProductVersion {
  param([Parameter(Mandatory)][string]$Path)
  $wi = $db = $view = $rec = $null
  try {
    $wi   = New-Object -ComObject WindowsInstaller.Installer
    $db   = $wi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $wi, @($Path, 0))
    $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='ProductVersion'"))
    [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
    $rec  = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
    if ($rec) { return $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1) }
  }
  catch { Write-Log "Could not read the MSI version: $($_.Exception.Message)" 'Warn' }
  finally {
    if ($view) { try { [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null) } catch {} }
    foreach ($o in $rec, $view, $db, $wi) { if ($o) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o) } }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()   # releases the file lock on the MSI
  }
  return $null
}

function Invoke-Download {
  param([string]$Uri, [string]$OutFile, [int]$Retries)
  for ($i = 1; $i -le $Retries; $i++) {
    try {
      Write-Log "Downloading ($i/$Retries): $Uri"
      # -UseBasicParsing avoids Internet Explorer engine errors when running as SYSTEM on PowerShell 5.1.
      Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing
      if ((Test-Path $OutFile) -and (Get-Item $OutFile).Length -gt 0) { return }
      throw 'Downloaded file is missing or empty.'
    }
    catch {
      Write-Log "Download attempt $i failed: $($_.Exception.Message)" 'Warn'
      if ($i -eq $Retries) { throw }
      Start-Sleep -Seconds (10 * $i)
    }
  }
}
#endregion

#region ---------- Input (RMM variables override parameters) ----------
$problems = @()

if ($env:MsiWaitMinutes) {
  if ($env:MsiWaitMinutes -match '^\d+$') { $MsiWaitMinutes = [int]$env:MsiWaitMinutes }
  else { $problems += "MsiWaitMinutes '$($env:MsiWaitMinutes)' is not a whole number." }
}
if ($env:DownloadRetries) {
  if ($env:DownloadRetries -match '^\d+$') { $DownloadRetries = [int]$env:DownloadRetries }
  else { $problems += "DownloadRetries '$($env:DownloadRetries)' is not a whole number." }
}
if ($env:ForceReinstall) {
  switch -Regex ($env:ForceReinstall) {
    '^(true|1|yes)$'  { $ForceReinstall = [switch]$true }
    '^(false|0|no)$'  { $ForceReinstall = [switch]$false }
    default           { $problems += "ForceReinstall '$($env:ForceReinstall)' must be true or false." }
  }
}
if ($env:LogPath) { $LogPath = $env:LogPath }

if ($MsiWaitMinutes -lt 1 -or $MsiWaitMinutes -gt 120) { $problems += "MsiWaitMinutes must be 1-120 (got $MsiWaitMinutes)." }
if ($DownloadRetries -lt 1 -or $DownloadRetries -gt 10) { $problems += "DownloadRetries must be 1-10 (got $DownloadRetries)." }
if ([string]::IsNullOrWhiteSpace($LogPath))            { $problems += 'LogPath cannot be empty.' }
if (-not (Test-IsAdmin))                                { $problems += 'Script must run elevated (SYSTEM or an administrator).' }

if ($problems) {
  foreach ($p in $problems) { Write-Log $p 'Error' }
  Write-Log 'No changes were made.' 'Error'
  exit 1
}
#endregion

#region ---------- Main ----------
$Stamp      = Get-Date -Format 'yyyyMMdd-HHmmss'
$Transcript = Join-Path $LogPath "Install-$Stamp.log"
$MsiLog     = Join-Path $LogPath "MSI-$Stamp.log"
$WorkDir    = Join-Path $env:TEMP ('ZoomOutlookPlugin-' + [guid]::NewGuid().ToString('N'))
$Installer  = Join-Path $WorkDir 'ZoomOutlookPluginSetup.msi'

$null = New-Item -Path $LogPath -ItemType Directory -Force
try { Start-Transcript -Path $Transcript -Force | Out-Null } catch {}

# Single-instance guard: stops overlapping runs if the RMM re-queues or double-runs the job.
$scriptMutex = New-Object System.Threading.Mutex($false, $MutexName)
$haveLock = $false

try {
  try { $haveLock = $scriptMutex.WaitOne([TimeSpan]::FromMinutes(5)) }
  catch [System.Threading.AbandonedMutexException] { $haveLock = $true }
  if (-not $haveLock) { throw 'Another copy of this script is still running.' }

  Write-Log "Starting $AppName install. Host: $env:COMPUTERNAME | User: $([Security.Principal.WindowsIdentity]::GetCurrent().Name) | 64-bit process: $([Environment]::Is64BitProcess)"

  # Add TLS 1.2 to whatever is already enabled rather than overwriting it.
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

  $existing = Get-InstalledApp -Pattern $DisplayMatch
  if ($existing) { Write-Log "Currently installed: $($existing[0].Name) [$($existing[0].Version)]" }
  else           { Write-Log 'Not currently installed.' }

  # Prefer Outlook bitness; fall back to Windows architecture when Office isn't installed yet.
  $arch = Get-OutlookBitness
  if ($arch) { Write-Log "Outlook bitness: $arch" }
  else {
    $arch = if ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
    Write-Log "Office/Outlook not detected (may be installed later). Using Windows architecture ($arch)."
  }
  $DownloadUrl = if ($arch -eq 'x64') { "$BaseUrl`?archType=x64" } else { $BaseUrl }

  # Download and validate
  $null = New-Item -Path $WorkDir -ItemType Directory -Force
  Invoke-Download -Uri $DownloadUrl -OutFile $Installer -Retries $DownloadRetries

  $sig = Get-AuthenticodeSignature -FilePath $Installer
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch $SignerMatch) {
    throw "Signature check failed. Status: $($sig.Status). Signer: $($sig.SignerCertificate.Subject)"
  }
  Write-Log "Signature OK: $($sig.SignerCertificate.Subject)"

  # Skip if already current
  $newVersion = Get-MsiProductVersion -Path $Installer
  if ($newVersion) { Write-Log "Downloaded version: $newVersion" }
  if (-not $ForceReinstall -and $existing -and $newVersion) {
    try {
      if ([version]$existing[0].Version -ge [version]$newVersion) {
        Write-Log 'Installed version is current. Nothing to do.'
        $ExitCode = 0
        return
      }
    }
    catch { Write-Log 'Could not compare versions. Continuing with install.' 'Warn' }
  }

  # Outlook running: don't close it. The plug-in loads the next time Outlook starts.
  if (Get-Process -Name OUTLOOK -ErrorAction SilentlyContinue) {
    Write-Log 'Outlook is running. The plug-in will load after Outlook is restarted.' 'Warn'
  }

  # Install, waiting for other MSI jobs and retrying on 1618
  $msiArgs = @(
    '/i', "`"$Installer`"",
    'ALLUSERS=1',
    '/qn',
    '/norestart',
    "/l*v `"$MsiLog`""
  )

  $attempts = 3
  for ($i = 1; $i -le $attempts; $i++) {
    if (-not (Wait-MsiAvailable -TimeoutMinutes $MsiWaitMinutes)) {
      Write-Log "Timed out after $MsiWaitMinutes minutes waiting for another installation." 'Error'
      $ExitCode = 1618
      return
    }
    Write-Log "Running msiexec (attempt $i/$attempts)."
    $proc = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $msiArgs -Wait -PassThru -WindowStyle Hidden
    $ExitCode = $proc.ExitCode
    Write-Log "msiexec exit code: $ExitCode"
    if ($ExitCode -ne 1618) { break }
    Start-Sleep -Seconds 60
  }

  switch ($ExitCode) {
    0       { Write-Log 'MSI reported success.' }
    1641    { Write-Log 'MSI reported success. Restart required.' 'Warn'; $ExitCode = 3010 }
    3010    { Write-Log 'MSI reported success. Restart required.' 'Warn' }
    1603    { Write-Log "Fatal MSI error (1603). Search $MsiLog for 'Return value 3'." 'Error' }
    1618    { Write-Log 'Another installation was still running after all retries.' 'Error' }
    default { Write-Log "msiexec returned $ExitCode. See $MsiLog" 'Error' }
  }

  # Verify
  if ($ExitCode -in 0, 3010) {
    $app = Wait-InstalledApp -Pattern $DisplayMatch -TimeoutSeconds 60
    if (-not $app) {
      Write-Log "msiexec succeeded but $AppName was not found in the registry." 'Error'
      $ExitCode = 1
      return
    }
    Write-Log "Verified: $($app[0].Name) [$($app[0].Version)]"
    if ($newVersion -and $app[0].Version -and ($app[0].Version -ne $newVersion)) {
      Write-Log "Installed version ($($app[0].Version)) differs from downloaded version ($newVersion)." 'Warn'
    }

    $reg = Get-OutlookAddinRegistration -Pattern $AddinMatch
    if ($reg) {
      foreach ($r in $reg) {
        $lvl = if ($r.LoadBehavior -eq 3) { 'Info' } else { 'Warn' }
        Write-Log "Outlook add-in registration: $($r.ProgId) [$($r.View)] LoadBehavior=$($r.LoadBehavior)" $lvl
      }
    }
    else {
      Write-Log 'No machine-wide Outlook add-in registration found for Zoom.' 'Warn'
    }
  }
}
catch {
  Write-Log "Failed: $($_.Exception.Message)" 'Error'
  Write-Log "At: $($_.InvocationInfo.PositionMessage)" 'Error'
  if ($ExitCode -eq 0) { $ExitCode = 1 }
}
finally {
  Remove-Item -Path $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
  if ($haveLock) { try { $scriptMutex.ReleaseMutex() } catch {} }
  $scriptMutex.Dispose()
  Write-Log "Exiting with code $ExitCode. Logs: $LogPath"
  try { Stop-Transcript | Out-Null } catch {}
  # exit lives in finally so every path (including early 'return') reports the right code to the RMM.
  exit $ExitCode
}
#endregion
