<#
  .SYNOPSIS
    Installs or updates Zoom Workplace machine-wide.

  .DESCRIPTION
    Downloads the latest Zoom Workplace MSI from Zoom and installs it silently for all users.
    Built to run unattended from an RMM as SYSTEM, but also works from an elevated prompt.

    What it does, in order:
      1. Checks its inputs and exits before changing anything if any are bad
      2. Takes a lock so two copies of the script can't run at once
      3. Checks for admin rights and free disk space
      4. Reports any existing machine-wide and per-user Zoom installs
      5. Defers if a Zoom meeting seems to be in progress (unless -Force)
      6. Downloads the MSI with retries and checks its Authenticode signature
      7. Skips the install if the installed version is already current
      8. Waits for any other Windows Installer job to finish
      9. Installs silently with a verbose MSI log
     10. Confirms the new version in both the 64-bit and 32-bit registry views

  .PARAMETER MsiWaitMinutes
    How long to wait for another Windows Installer job to finish (1-120). Default: 15.

  .PARAMETER LogDirectory
    Folder for the MSI log and PowerShell transcript. Default: C:\ProgramData\RMM\Logs.

  .PARAMETER Force
    Install even if a Zoom meeting seems to be in progress.

  .EXAMPLE
    .\Install-Zoom.ps1

  .EXAMPLE
    .\Install-Zoom.ps1 -Force -MsiWaitMinutes 30

  .NOTES
    Author:  boorboki
    Version: 1.0.0
    Exit codes:
      0     Installed, or already current
      1     Bad input or failure (see output, transcript and MSI log)
      2     Deferred: a Zoom meeting seems to be in progress
      1618  Another install was still running after the wait period
      3010  Installed; a reboot is required to finish
    RMM script variables (environment variables) override parameters:
      msiWaitMinutes, logDirectory, force ("true"/"false")
#>

[CmdletBinding()]
param(
  [int]$MsiWaitMinutes = 15,
  [string]$LogDirectory = (Join-Path $env:ProgramData 'RMM\Logs'),
  [switch]$Force
)

# ---------------------------------------------------------------- Output helpers
function Write-Info([string]$Message)  { Write-Output "[Info] $Message" }
function Write-Warn([string]$Message)  { Write-Output "[Warn] $Message" }
function Write-Err([string]$Message)   { Write-Output "[Error] $Message" }

# ---------------------------------------------------------------- Input
# RMM script variables arrive as environment variables and take priority over parameters.
$InputErrors = New-Object System.Collections.Generic.List[string]

if ($env:msiWaitMinutes) {
  $parsed = 0
  if ([int]::TryParse($env:msiWaitMinutes, [ref]$parsed)) { $MsiWaitMinutes = $parsed }
  else { $InputErrors.Add("msiWaitMinutes '$($env:msiWaitMinutes)' is not a whole number.") }
}
if ($env:logDirectory) { $LogDirectory = $env:logDirectory }
if ($env:force) {
  switch ($env:force.Trim().ToLower()) {
    'true'  { $Force = $true }
    'false' { $Force = $false }
    default { $InputErrors.Add("force '$($env:force)' must be 'true' or 'false'.") }
  }
}

if ($MsiWaitMinutes -lt 1 -or $MsiWaitMinutes -gt 120) {
  $InputErrors.Add("MsiWaitMinutes must be between 1 and 120 (got $MsiWaitMinutes).")
}
if ([string]::IsNullOrWhiteSpace($LogDirectory)) {
  $InputErrors.Add('LogDirectory cannot be empty.')
}
elseif (-not [IO.Path]::IsPathRooted($LogDirectory)) {
  $InputErrors.Add("LogDirectory must be a full path (got '$LogDirectory').")
}

if ($InputErrors.Count -gt 0) {
  $InputErrors | ForEach-Object { Write-Err $_ }
  Write-Err 'No changes were made.'
  exit 1
}

# ---------------------------------------------------------------- Settings
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
# Add TLS 1.2 to the enabled protocols without removing any (SecurityProtocol is a flags enum)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$AppName      = 'Zoom Workplace'
$BaseURL      = 'https://zoom.us/client/latest/ZoomInstallerFull.msi'
$DisplayRegex = '^Zoom( Workplace)?( \((32|64)-bit\))?$'   # older "Zoom (64-bit)" and current "Zoom Workplace (64-bit)"
$MinFreeMB    = 1024
$Stamp        = Get-Date -Format 'yyyyMMdd_HHmmss'
$WorkDir      = Join-Path $env:TEMP ("ZoomInstall_{0}" -f [guid]::NewGuid())
$Installer    = Join-Path $WorkDir 'ZoomInstallerFull.msi'
$MsiLog       = Join-Path $LogDirectory "ZoomInstall_$Stamp.msi.log"
$Transcript   = Join-Path $LogDirectory "ZoomInstall_$Stamp.ps.log"
$ExitCode     = 1

# ---------------------------------------------------------------- Functions
function Get-ZoomInstall {
  # Read the uninstall keys in both registry views so detection works even when
  # the RMM agent starts 32-bit PowerShell (which is redirected to WOW6432Node).
  $views = if ([Environment]::Is64BitOperatingSystem) {
    [Microsoft.Win32.RegistryView]::Registry64, [Microsoft.Win32.RegistryView]::Registry32
  } else { [Microsoft.Win32.RegistryView]::Default }

  foreach ($view in $views) {
    $base   = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $view)
    $uninst = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
    if ($uninst) {
      foreach ($sub in $uninst.GetSubKeyNames()) {
        $key = $uninst.OpenSubKey($sub)
        if ($key) {
          $name = $key.GetValue('DisplayName')
          if ($name -match $DisplayRegex) {
            [pscustomobject]@{
              Name    = $name
              Version = $key.GetValue('DisplayVersion')
              Key     = $sub
              View    = $view
            }
          }
          $key.Close()
        }
      }
      $uninst.Close()
    }
    $base.Close()
  }
}

function ConvertTo-Version([string]$Value) {
  $clean = ($Value -replace '[^\d\.].*$', '').Trim('.')
  $v = $null
  if ([version]::TryParse($clean, [ref]$v)) { $v } else { $null }
}

function Get-MsiProductVersion([string]$Path) {
  $wi = $db = $view = $rec = $null
  $wi = New-Object -ComObject WindowsInstaller.Installer
  try {
    $db   = $wi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $wi, @($Path, 0))
    $view = $db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $db, @("SELECT Value FROM Property WHERE Property='ProductVersion'"))
    [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
    $rec  = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
    $val  = $rec.GetType().InvokeMember('StringData', 'GetProperty', $null, $rec, 1)
    [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
    $val
  }
  finally {
    # Release COM handles so the MSI isn't locked when msiexec or cleanup needs it
    foreach ($o in @($rec, $view, $db, $wi)) {
      if ($o) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o) }
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
  }
}

function Test-MsiBusy {
  # Windows Installer holds this mutex while any install or uninstall is running
  $m = $null
  try {
    if ([Threading.Mutex]::TryOpenExisting('Global\_MSIExecute', [ref]$m)) { $m.Dispose(); return $true }
    return $false
  }
  catch [UnauthorizedAccessException] { return $true }  # it exists, but we can't open it
}

function Wait-MsiAvailable([int]$TimeoutMinutes) {
  $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
  while (Test-MsiBusy) {
    if ((Get-Date) -ge $deadline) { return $false }
    Write-Info 'Another Windows Installer job is running; waiting 30 seconds...'
    Start-Sleep -Seconds 30
  }
  return $true
}

function Test-InMeeting {
  # Best guess: Zoom runs CptHost.exe during meetings and screen sharing.
  # Confirm in your environment before relying on it (see README).
  [bool](Get-Process -Name 'CptHost' -ErrorAction SilentlyContinue)
}

function Invoke-Download([string]$Uri, [string]$OutFile, [int]$Attempts = 3) {
  for ($i = 1; $i -le $Attempts; $i++) {
    try {
      Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing
      $size = (Get-Item $OutFile).Length
      if ($size -gt 10MB) { return }
      throw "Downloaded file is unexpectedly small ($size bytes)."
    }
    catch {
      Write-Warn "Download attempt $i of $Attempts failed: $($_.Exception.Message)"
      if ($i -eq $Attempts) { throw }
      Start-Sleep -Seconds (10 * $i)
    }
  }
}

function Invoke-MsiInstall {
  $msiArgs = @(
    '/i', "`"$Installer`"",
    '/qn', '/norestart',
    'ALLUSERS=1',
    'ZoomAutoUpdate="true"',
    'zNoDesktopShortCut="true"',
    '/l*v', "`"$MsiLog`""
  ) -join ' '

  # -PassThru + WaitForExit instead of -Wait: -Wait can also wait on child
  # processes and hang if Zoom launches after install.
  $proc = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $msiArgs -PassThru -WindowStyle Hidden
  $null = $proc.Handle   # caches the handle so ExitCode is filled in reliably
  if (-not $proc.WaitForExit(30 * 60 * 1000)) {
    throw 'msiexec did not finish within 30 minutes.'
  }
  $proc.ExitCode
}

# ---------------------------------------------------------------- Main
try {
  $null = New-Item -Path $LogDirectory -ItemType Directory -Force
  Start-Transcript -Path $Transcript -Force | Out-Null
}
catch {
  Write-Err "Can't create or write to log folder '$LogDirectory': $($_.Exception.Message)"
  exit 1
}

# Single-instance lock: stops overlapping RMM runs of this script from colliding
$created     = $false
$scriptMutex = New-Object Threading.Mutex($true, 'Global\PSEndpointAutomation-InstallZoom', [ref]$created)

try {
  if (-not $created) {
    Write-Warn 'Another copy of this script is already running. Exiting.'
    $ExitCode = 1618
    return
  }

  # --- Pre-flight
  $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
  if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Must run as SYSTEM or from an elevated prompt.'
  }

  $freeMB = [math]::Round((Get-PSDrive -Name $env:SystemDrive.TrimEnd(':')).Free / 1MB)
  if ($freeMB -lt $MinFreeMB) { throw "Only $freeMB MB free on $env:SystemDrive (need $MinFreeMB MB)." }

  $before = @(Get-ZoomInstall)
  if ($before) {
    $before | ForEach-Object { Write-Info "Found: $($_.Name) [$($_.Version)] ($($_.View))" }
  } else {
    Write-Info "$AppName is not installed machine-wide."
  }

  # Per-user installs live in each profile and are a common reason "it didn't update"
  $perUser = Get-ChildItem -Path "$env:SystemDrive\Users\*\AppData\Roaming\Zoom\bin\Zoom.exe" -ErrorAction SilentlyContinue
  if ($perUser) {
    Write-Warn 'Per-user Zoom installs found (this script does not change them):'
    $perUser | ForEach-Object { Write-Warn "  $($_.FullName)" }
  }

  if ($before -and -not $Force -and (Test-InMeeting)) {
    Write-Warn 'A Zoom meeting seems to be in progress. Deferring (use -Force to override).'
    $ExitCode = 2
    return
  }

  # --- Download
  $null = New-Item -Path $WorkDir -ItemType Directory -Force
  $url  = if ([Environment]::Is64BitOperatingSystem) { "$BaseURL`?archType=x64" } else { $BaseURL }
  Write-Info "Downloading $AppName from $url"
  Invoke-Download -Uri $url -OutFile $Installer

  # --- Verify the download
  $sig = Get-AuthenticodeSignature -FilePath $Installer
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Zoom') {
    throw "Signature check failed: Status=$($sig.Status) Signer=$($sig.SignerCertificate.Subject)"
  }
  Write-Info "Signature OK: $($sig.SignerCertificate.Subject)"

  $msiVersionText = Get-MsiProductVersion -Path $Installer
  $msiVersion     = ConvertTo-Version $msiVersionText
  Write-Info "Downloaded MSI version: $msiVersionText"

  # --- Skip if already current
  $installedVersion = $before | ForEach-Object { ConvertTo-Version $_.Version } |
    Where-Object { $_ } | Sort-Object -Descending | Select-Object -First 1
  if ($installedVersion -and $msiVersion -and $installedVersion -ge $msiVersion) {
    Write-Info "Installed version $installedVersion is current. Nothing to do."
    $ExitCode = 0
    return
  }

  # --- Wait for other installers, then install (retry once on 1618)
  $result = $null
  for ($attempt = 1; $attempt -le 2; $attempt++) {
    if (-not (Wait-MsiAvailable -TimeoutMinutes $MsiWaitMinutes)) {
      Write-Warn "Windows Installer was still busy after $MsiWaitMinutes minutes."
      $ExitCode = 1618
      return
    }
    Write-Info "Installing (attempt $attempt). MSI log: $MsiLog"
    $result = Invoke-MsiInstall
    Write-Info "msiexec exit code: $result"
    if ($result -ne 1618) { break }
  }

  switch ($result) {
    0       { $ExitCode = 0 }
    3010    { $ExitCode = 3010; Write-Info 'A reboot is required to finish.' }
    1641    { $ExitCode = 3010; Write-Info 'The installer started a reboot.' }
    1618    { $ExitCode = 1618; throw 'Another install was still running (1618).' }
    default { throw "msiexec failed with exit code $result. See $MsiLog" }
  }

  # --- Confirm the result (the registry can take a moment to update)
  $after = $null
  for ($i = 0; $i -lt 12; $i++) {
    $after = Get-ZoomInstall | Where-Object {
      $v = ConvertTo-Version $_.Version
      -not $msiVersion -or ($v -and $v -ge $msiVersion)
    }
    if ($after) { break }
    Start-Sleep -Seconds 5
  }

  if ($after) {
    $after | ForEach-Object { Write-Info "Verified: $($_.Name) [$($_.Version)]" }
  } else {
    $ExitCode = 1
    throw "Install reported success, but $AppName $msiVersionText wasn't found in the registry."
  }
}
catch {
  Write-Err $_.Exception.Message
  if ($ExitCode -eq 0) { $ExitCode = 1 }
}
finally {
  Remove-Item -Path $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
  if ($created) { $scriptMutex.ReleaseMutex() }
  $scriptMutex.Dispose()
  Write-Info "Exit code: $ExitCode"
  Stop-Transcript | Out-Null
  # Exit from inside finally: the early 'return' statements above end the script
  # before any code placed after this block would run.
  exit $ExitCode
}
