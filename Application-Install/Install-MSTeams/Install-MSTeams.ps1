<#
  .SYNOPSIS
    Installs (provisions) the new Microsoft Teams client for all users and removes the
    classic Teams Machine-Wide Installer. Built to run unattended as SYSTEM from an RMM.

  .DESCRIPTION
    - Waits for other installers (MSI mutex / another bootstrapper) before starting
    - Prevents two copies of this script running at once
    - Checks prerequisites (admin/SYSTEM, OS build, disk space, AppX service, WebView2)
    - Detects an existing install by PROVISIONED package (not just per-user installs)
    - Downloads with retries, verifies the bootstrapper signature and file sizes
    - Reads the bootstrapper's result instead of assuming success
    - Removes the classic machine-wide installer via msiexec with exit-code handling
    - Registers Teams for users already signed in, so it appears without a sign-out
    - Logs to ProgramData and returns specific exit codes for RMM reporting

  .PARAMETER Force
    Install even if a provisioned MSTeams package is already present.
    RMM script variable: force (true/false)

  .PARAMETER WaitTimeoutMinutes
    How long to wait for other installers to finish before giving up (1-240). Default 15.
    RMM script variable: waitTimeoutMinutes

  .PARAMETER SkipClassicRemoval
    Skip removal of the Teams (classic) machine-wide installer.
    RMM script variable: skipClassicRemoval (true/false)

  .PARAMETER SkipUserRegistration
    Skip registering Teams for users who are already signed in. Without this step,
    signed-in users only get Teams at their next sign-in (package shows as "Staged").
    RMM script variable: skipUserRegistration (true/false)

  .NOTES
    Exit codes:
      0 = Success (installed, or already present)
      1 = Bad input, or the new Teams install failed
      2 = New Teams OK, but classic machine-wide installer removal failed
      3 = Prerequisite check failed
      4 = Timed out waiting for another installer / another instance of this script

    Author:   boorboki
    Requires: Windows PowerShell 5.1, Windows 10/11, run elevated (SYSTEM or admin)

    Based on InstallTeams.ps1 by Aaron J. Stevenson (https://github.com/wise-io/scripts),
    MIT License, Copyright (c) 2024 Aaron J. Stevenson. See THIRD-PARTY-NOTICES.md.
    Extended with prerequisite checks, installer waits, download verification, result
    checking, signed-in user registration, logging and exit codes.

  .LINK
    https://learn.microsoft.com/en-us/microsoftteams/new-teams-bulk-install-client
#>

[CmdletBinding()]
param(
  [switch]$Force,
  [ValidateRange(1, 240)][int]$WaitTimeoutMinutes = 15,
  [switch]$SkipClassicRemoval,
  [switch]$SkipUserRegistration
)

#region ---------- Settings ----------
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'   # Invoke-WebRequest is very slow with the progress bar on
Set-Location -Path $env:SystemRoot

$WorkDir        = Join-Path $env:ProgramData 'RMM\TeamsInstall'
$LogDir         = Join-Path $env:ProgramData 'RMM\Logs'
$LogFile        = Join-Path $LogDir ('TeamsInstall_{0:yyyyMMdd_HHmmss}.log' -f (Get-Date))
$LogsToKeep     = 10
$MinFreeSpaceGB = 2
$MinOSBuild     = 19041          # Win10 2004+; confirm against MS Teams client system requirements
$MinMsixSizeMB  = 50             # sanity check - a truncated download will be far smaller

$BootstrapperURL = 'https://go.microsoft.com/fwlink/?linkid=2243204'
$Bootstrapper    = Join-Path $WorkDir 'teamsbootstrapper.exe'
$TeamsMsix       = Join-Path $WorkDir 'MSTeams.msix'

$EXIT_OK            = 0
$EXIT_INSTALL_FAIL  = 1          # also used for bad input
$EXIT_CLASSIC_FAIL  = 2
$EXIT_PREREQ_FAIL   = 3
$EXIT_TIMEOUT       = 4
#endregion

#region ---------- RMM script variables ----------
# RMM script variables arrive as environment variables and override parameters.
# Every bad value is collected and reported before anything is changed.
$InputErrors = New-Object System.Collections.Generic.List[string]

foreach ($name in 'Force', 'SkipClassicRemoval', 'SkipUserRegistration') {
  $raw = [Environment]::GetEnvironmentVariable($name)
  if ([string]::IsNullOrWhiteSpace($raw)) { continue }
  switch -Regex ($raw.Trim()) {
    '^(true|1|yes)$'  { Set-Variable -Name $name -Value ([switch]$true) }
    '^(false|0|no)$'  { Set-Variable -Name $name -Value ([switch]$false) }
    default           { $InputErrors.Add("Script variable '$name' must be true or false (got '$raw').") }
  }
}

$raw = $env:waitTimeoutMinutes
if (-not [string]::IsNullOrWhiteSpace($raw)) {
  $n = 0
  if ([int]::TryParse($raw.Trim(), [ref]$n) -and $n -ge 1 -and $n -le 240) { $WaitTimeoutMinutes = $n }
  else { $InputErrors.Add("Script variable 'waitTimeoutMinutes' must be a whole number from 1 to 240 (got '$raw').") }
}
#endregion

#region ---------- Helpers ----------
function Write-Log {
  param([string]$Message, [ValidateSet('Info', 'Warn', 'Error')][string]$Level = 'Info')
  $label = (Get-Culture).TextInfo.ToTitleCase($Level.ToLowerInvariant())
  $line = '[{0}] {1:yyyy-MM-dd HH:mm:ss}  {2}' -f $label, (Get-Date), $Message
  # Write-Host, NOT Write-Output: Write-Output inside a function becomes part of that
  # function's return value, which swallows the log line and makes `if (-not (Func))`
  # checks always pass. Write-Host still reaches the RMM output and the transcript.
  Write-Host $line
}

function Get-TeamsMsixUrl {
  $x86Url   = 'https://go.microsoft.com/fwlink/?linkid=2196060'
  $x64Url   = 'https://go.microsoft.com/fwlink/?linkid=2196106'
  $Arm64Url = 'https://go.microsoft.com/fwlink/?linkid=2196207'

  # PROCESSOR_ARCHITEW6432 is set when a 32-bit RMM agent launches 32-bit PowerShell on a 64-bit OS
  if ($env:PROCESSOR_ARCHITEW6432) { $Architecture = $env:PROCESSOR_ARCHITEW6432 }
  else {
    if ((Get-CimInstance -ClassName CIM_OperatingSystem -ErrorAction Ignore).OSArchitecture -like 'ARM*') {
      $Architecture = if ([Environment]::Is64BitOperatingSystem) { 'arm64' } else { 'arm' }
    }
    if (-not $Architecture) { $Architecture = $env:PROCESSOR_ARCHITECTURE }
  }

  switch ($Architecture.ToLowerInvariant()) {
    { $_ -in 'amd64', 'x64' } { return $x64Url }
    'x86'                     { return $x86Url }
    'arm64'                   { return $Arm64Url }
    default                   { throw "Architecture '$Architecture' not supported." }
  }
}

function Test-MsiBusy {
  # Windows Installer holds this mutex while any MSI install/uninstall is running
  try {
    $m = [System.Threading.Mutex]::OpenExisting('Global\_MSIExecute')
    $m.Dispose()
    return $true
  }
  catch [System.Threading.WaitHandleCannotBeOpenedException] { return $false }  # mutex doesn't exist = idle
  catch { return $true }                                                       # exists but access denied = busy
}

function Wait-ForInstallerIdle {
  param([int]$TimeoutMinutes = $WaitTimeoutMinutes)
  $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
  $announced = $false
  while ($true) {
    $reasons = @()
    if (Test-MsiBusy) { $reasons += 'Windows Installer (msiexec) busy' }
    $boot = Get-Process -Name 'teamsbootstrapper' -ErrorAction Ignore
    if ($boot) { $reasons += "teamsbootstrapper.exe running (PID $($boot.Id -join ','))" }

    if (-not $reasons) {
      if ($announced) { Write-Log 'Installers idle - continuing.' }
      return $true
    }
    if ((Get-Date) -ge $deadline) {
      Write-Log "Timed out after $TimeoutMinutes min waiting on: $($reasons -join '; ')" 'ERROR'
      return $false
    }
    if (-not $announced) { Write-Log "Waiting on: $($reasons -join '; ')"; $announced = $true }
    Start-Sleep -Seconds 15
  }
}

function Test-PendingReboot {
  $paths = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
  )
  foreach ($p in $paths) { if (Test-Path $p) { return $true } }
  $pfro = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Ignore
  return [bool]$pfro
}

function Test-Prerequisites {
  $ok = $true

  # Admin / SYSTEM
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $isAdmin = ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  Write-Log "Running as: $($id.Name)"
  if (-not $isAdmin) { Write-Log 'Script must run elevated / as SYSTEM.' 'ERROR'; $ok = $false }

  # OS build
  $build = [Environment]::OSVersion.Version.Build
  Write-Log "OS build: $build"
  if ($build -lt $MinOSBuild) { Write-Log "OS build $build is below minimum $MinOSBuild." 'ERROR'; $ok = $false }

  # Disk space on system drive
  $drive = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$($env:SystemDrive)'"
  $freeGB = [math]::Round($drive.FreeSpace / 1GB, 1)
  Write-Log "Free space on $($env:SystemDrive): $freeGB GB"
  if ($freeGB -lt $MinFreeSpaceGB) { Write-Log "Less than $MinFreeSpaceGB GB free." 'ERROR'; $ok = $false }

  # AppX Deployment Service must not be disabled
  $appx = Get-Service -Name AppXSvc -ErrorAction Ignore
  if (-not $appx) { Write-Log 'AppXSvc not found.' 'ERROR'; $ok = $false }
  elseif ($appx.StartType -eq 'Disabled') { Write-Log 'AppXSvc is Disabled - MSIX provisioning will fail.' 'ERROR'; $ok = $false }

  # Policy that blocks non-Store app installs (warn only - signed MS packages usually still install)
  $allowTrusted = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Appx' -Name AllowAllTrustedApps -ErrorAction Ignore).AllowAllTrustedApps
  if ($allowTrusted -eq 0) { Write-Log 'Policy AllowAllTrustedApps = 0 (sideloading restricted). Install may be blocked.' 'WARN' }

  # WebView2 runtime (warn only - new Teams needs it; Win11 ships it)
  $wv2Keys = @(
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
    'HKLM:\SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
  )
  $wv2 = $wv2Keys | ForEach-Object { (Get-ItemProperty $_ -Name pv -ErrorAction Ignore).pv } | Where-Object { $_ -and $_ -ne '0.0.0.0' } | Select-Object -First 1
  if ($wv2) { Write-Log "WebView2 runtime: $wv2" }
  else { Write-Log 'WebView2 runtime not detected - Teams may fail to launch for users.' 'WARN' }

  if (Test-PendingReboot) { Write-Log 'A reboot is pending. Continuing, but failures may clear after reboot.' 'WARN' }

  return $ok
}

function Get-ProvisionedTeams {
  # Provisioned = installs for every user incl. new profiles. This is what -p does,
  # and what we should check (Get-AppxPackage -AllUsers also matches one-off per-user installs).
  Get-AppxProvisionedPackage -Online -ErrorAction Ignore | Where-Object DisplayName -eq 'MSTeams'
}

function Invoke-Download {
  param([string]$Uri, [string]$OutFile, [int]$Retries = 3)
  for ($i = 1; $i -le $Retries; $i++) {
    try {
      Remove-Item $OutFile -Force -ErrorAction Ignore
      Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing
      $size = (Get-Item $OutFile).Length
      if ($size -le 0) { throw 'Downloaded file is empty.' }
      Write-Log ('Downloaded {0} ({1:N1} MB)' -f (Split-Path $OutFile -Leaf), ($size / 1MB))
      return
    }
    catch {
      if ($i -ge $Retries) { throw "Download failed after $Retries attempts [$Uri]: $($_.Exception.Message)" }
      Write-Log "Download attempt $i failed: $($_.Exception.Message). Retrying..." 'WARN'
      Start-Sleep -Seconds (10 * $i)
    }
  }
}

function Assert-MicrosoftSigned {
  param([string]$Path)
  $sig = Get-AuthenticodeSignature -FilePath $Path
  if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
    throw "Signature check failed for $Path (Status: $($sig.Status); Signer: $($sig.SignerCertificate.Subject))"
  }
  Write-Log "Signature OK: $(Split-Path $Path -Leaf)"
}

function Install-NewTeams {
  $existing = Get-ProvisionedTeams
  if ($existing -and -not $Force) {
    Write-Log "Microsoft Teams [$($existing.Version)] already provisioned - nothing to do."
    return $true
  }

  New-Item -Path $WorkDir -ItemType Directory -Force | Out-Null
  try {
    Write-Log 'Downloading Teams bootstrapper and MSIX...'
    Invoke-Download -Uri $BootstrapperURL -OutFile $Bootstrapper
    Invoke-Download -Uri (Get-TeamsMsixUrl) -OutFile $TeamsMsix

    Assert-MicrosoftSigned -Path $Bootstrapper
    Write-Log "Bootstrapper version: $((Get-Item $Bootstrapper).VersionInfo.ProductVersion)"
    if ((Get-Item $TeamsMsix).Length -lt ($MinMsixSizeMB * 1MB)) {
      throw "MSIX is smaller than $MinMsixSizeMB MB - download likely truncated or an error page."
    }

    if (-not (Wait-ForInstallerIdle)) { throw 'Another installer is still running.' }

    Write-Log 'Running bootstrapper (provision for all users)...'
    # Call operator captures stdout (the bootstrapper prints a JSON result) and sets $LASTEXITCODE
    $raw = & $Bootstrapper -p -o $TeamsMsix 2>&1 | Out-String
    $exitCode = $LASTEXITCODE
    Write-Log "Bootstrapper exit code: $exitCode"
    if ($raw.Trim()) { Write-Log "Bootstrapper output: $($raw.Trim())" }

    $reportedSuccess = $null
    $jsonText = [regex]::Match($raw, '\{[\s\S]*\}').Value
    if ($jsonText) {
      try { $reportedSuccess = [bool]($jsonText | ConvertFrom-Json).success } catch { }
    }

    # Give AppX a moment to register before verifying
    $installed = $null
    for ($i = 0; $i -lt 6 -and -not $installed; $i++) {
      $installed = Get-ProvisionedTeams
      if (-not $installed) { Start-Sleep -Seconds 10 }
    }

    if ($installed -and $reportedSuccess -ne $false) {
      Write-Log "Microsoft Teams [$($installed.Version)] provisioned successfully."
      return $true
    }
    Write-Log "Install verification failed (provisioned: $([bool]$installed); bootstrapper success: $reportedSuccess)." 'ERROR'
    return $false
  }
  catch {
    Write-Log "Unable to install Microsoft Teams: $($_.Exception.Message)" 'ERROR'
    return $false
  }
  finally {
    Remove-Item $Bootstrapper, $TeamsMsix -Force -ErrorAction Ignore
  }
}

function Remove-ClassicMachineWide {
  # Read the uninstall registry directly - more reliable under SYSTEM than Get-Package/Uninstall-Package
  $keys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  $entries = Get-ItemProperty -Path $keys -ErrorAction Ignore |
    Where-Object { $_.DisplayName -eq 'Teams Machine-Wide Installer' -and $_.PSChildName -match '^\{[0-9A-Fa-f-]+\}$' }

  if (-not $entries) { Write-Log 'Teams (classic) machine-wide installer not present.'; return $true }

  $allOk = $true
  foreach ($e in $entries) {
    Write-Log "Removing Teams (classic) machine-wide installer $($e.DisplayVersion) [$($e.PSChildName)]..."
    if (-not (Wait-ForInstallerIdle)) { $allOk = $false; continue }

    $msiLog = Join-Path $LogDir "TeamsClassicUninstall_$($e.PSChildName).log"
    $p = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" `
           -ArgumentList "/x $($e.PSChildName) /qn /norestart /l*v `"$msiLog`"" -Wait -PassThru
    switch ($p.ExitCode) {
      0       { Write-Log 'Removed.' }
      3010    { Write-Log 'Removed (reboot required to finish).' 'WARN' }
      1605    { Write-Log 'Already removed (1605).' }
      default { Write-Log "msiexec exit code $($p.ExitCode). See $msiLog" 'ERROR'; $allOk = $false }
    }
  }
  return $allOk
}

function Get-TeamsUserState {
  param([string]$Sid)
  $pkg = Get-AppxPackage -Name MSTeams -AllUsers -ErrorAction Ignore
  $info = $pkg.PackageUserInformation | Where-Object { $_.UserSecurityId.Sid -eq $Sid } | Select-Object -First 1
  if ($info) { return "$($info.InstallState)" } else { return 'NotPresent' }
}

function Register-TeamsForLoggedOnUsers {
  # A provisioned (staged) app only registers for a user at their next sign-in.
  # For users already signed in, run the registration in their session via a
  # one-time scheduled task (SYSTEM can't register an app for another user directly).
  $sessions = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction Ignore | ForEach-Object {
    $owner = Invoke-CimMethod -InputObject $_ -MethodName GetOwner
    $sid   = Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid
    if ($owner.ReturnValue -eq 0 -and $sid.Sid) {
      [pscustomobject]@{ User = "$($owner.Domain)\$($owner.User)"; Sid = $sid.Sid }
    }
  } | Sort-Object Sid -Unique

  if (-not $sessions) {
    Write-Log 'No users signed in - Teams will register at each user''s first sign-in.'
    return
  }

  $pending = @($sessions | Where-Object { (Get-TeamsUserState $_.Sid) -ne 'Installed' })
  foreach ($s in ($sessions | Where-Object { $_ -notin $pending })) { Write-Log "Teams already registered for $($s.User)." }
  if (-not $pending) { return }

  Write-Log "Registering Teams for signed-in user(s): $($pending.User -join ', ')"
  $taskName = 'PSEndpointAutomation_Register-Teams'
  try {
    # BUILTIN\Users by SID so it works on non-English Windows. A group principal makes the
    # task run in the session of every signed-in member when started.
    $usersGroup = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-545').Translate([Security.Principal.NTAccount]).Value
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument `
      '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command "Add-AppxPackage -RegisterByFamilyName -MainPackage MSTeams_8wekyb3d8bbwe"'
    $principal = New-ScheduledTaskPrincipal -GroupId $usersGroup -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
    Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    Start-ScheduledTask -TaskName $taskName

    # Wait up to 3 minutes for registration to show up for each user
    $deadline = (Get-Date).AddMinutes(3)
    do {
      Start-Sleep -Seconds 10
      $stillPending = @($pending | Where-Object { (Get-TeamsUserState $_.Sid) -ne 'Installed' })
    } while ($stillPending -and (Get-Date) -lt $deadline)

    foreach ($s in $pending) {
      $state = Get-TeamsUserState $s.Sid
      if ($state -eq 'Installed') { Write-Log "Teams registered for $($s.User)." }
      else { Write-Log "Teams not yet registered for $($s.User) (state: $state). It will register at their next sign-in." 'WARN' }
    }
  }
  catch {
    Write-Log "Could not register Teams for signed-in users: $($_.Exception.Message). It will register at their next sign-in." 'WARN'
  }
  finally {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Ignore
  }
}

function Get-ScriptLock {
  # Single-instance guard - stops overlapping RMM runs from colliding
  $script:mutex = New-Object System.Threading.Mutex($false, 'Global\PSEndpointAutomation_Install-Teams')
  try { return $script:mutex.WaitOne([TimeSpan]::FromMinutes($WaitTimeoutMinutes)) }
  catch [System.Threading.AbandonedMutexException] { return $true }  # previous run died; lock is ours now
}

function Remove-OldLogs {
  Get-ChildItem $LogDir -Filter 'TeamsInstall_*.log' -ErrorAction Ignore |
    Sort-Object LastWriteTime -Descending | Select-Object -Skip $LogsToKeep |
    Remove-Item -Force -ErrorAction Ignore
}
#endregion

#region ---------- Main ----------
New-Item -Path $LogDir -ItemType Directory -Force | Out-Null
Start-Transcript -Path $LogFile -Append | Out-Null

# Add TLS 1.2 without overwriting what's already enabled
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$ExitCode = $EXIT_OK
$mutex = $null
$gotLock = $false
try {
  # Report every bad script variable and stop before changing anything
  if ($InputErrors.Count -gt 0) {
    foreach ($e in $InputErrors) { Write-Log $e 'Error' }
    $ExitCode = $EXIT_INSTALL_FAIL
  }
  elseif (-not ($gotLock = Get-ScriptLock)) {
    Write-Log 'Another instance of this script is still running.' 'ERROR'
    $ExitCode = $EXIT_TIMEOUT
  }
  elseif (-not (Test-Prerequisites)) {
    $ExitCode = $EXIT_PREREQ_FAIL
  }
  elseif (-not (Install-NewTeams)) {
    # Don't remove classic Teams if the new client didn't land - users would be left with nothing
    $ExitCode = $EXIT_INSTALL_FAIL
  }
  else {
    if (-not $SkipClassicRemoval -and -not (Remove-ClassicMachineWide)) {
      $ExitCode = $EXIT_CLASSIC_FAIL
    }
    # Warn-only: if this can't finish, Teams still registers at the user's next sign-in
    if (-not $SkipUserRegistration) { Register-TeamsForLoggedOnUsers }
  }
}
catch {
  Write-Log "Unhandled error: $($_.Exception.Message)" 'ERROR'
  if ($ExitCode -eq $EXIT_OK) { $ExitCode = $EXIT_INSTALL_FAIL }
}
finally {
  if ($gotLock) { $mutex.ReleaseMutex() }
  if ($mutex) { $mutex.Dispose() }
  Write-Log "Finished with exit code $ExitCode. Log: $LogFile"
  Remove-OldLogs
  Stop-Transcript | Out-Null
}

exit $ExitCode
#endregion
