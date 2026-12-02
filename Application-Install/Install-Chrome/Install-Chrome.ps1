<#
  .SYNOPSIS
    Installs Google Chrome Enterprise (system-wide).

  .DESCRIPTION
    Built to run unattended as SYSTEM from an RMM. Downloads the latest Chrome
    Enterprise MSI from Google, verifies its digital signature, waits for any
    other MSI install to finish, installs silently, then confirms Chrome is
    present. Each outcome returns its own exit code so the RMM reports real
    success or failure.

    If system-wide Chrome is already installed the script exits 0 without
    changing anything (Chrome keeps itself updated). Use -Force to reinstall.

  .PARAMETER InstallerWaitMinutes
    Minutes to wait for another MSI install to finish before giving up. 1-240. Default 20.

  .PARAMETER DownloadRetries
    Number of download attempts before failing. 1-10. Default 3.

  .PARAMETER LogDirectory
    Folder for the script transcript and the verbose msiexec log.
    Default: C:\ProgramData\RMM\Logs

  .PARAMETER Force
    Reinstall even if system-wide Chrome is already present.

  .EXAMPLE
    .\Install-Chrome.ps1

  .EXAMPLE
    .\Install-Chrome.ps1 -Force -InstallerWaitMinutes 45

  .NOTES
    Author:   boorboki
    Requires: Windows PowerShell 5.1, Windows 10/11, run elevated (SYSTEM or admin)

    RMM script variables (environment variables) override parameters:
      InstallerWaitMinutes, DownloadRetries, LogDirectory, Force ("true"/"false")

    Exit codes:
      0     Success (installed, or already installed)
      3010  Success, reboot required
      1     Bad input or unexpected error
      2     Not running elevated
      3     Download or signature check failed
      4     Timed out waiting for another install or for msiexec
      5     Not enough free disk space
      6     msiexec reported success but Chrome was not detected
      7     Another copy of this script is already running
      other msiexec exit code, passed through (see the msiexec log)

  .LINK
    https://github.com/boorboki/PowerShell-Endpoint-Automation
#>
[CmdletBinding()]
param(
  [int]$InstallerWaitMinutes = 20,
  [int]$DownloadRetries = 3,
  [string]$LogDirectory = (Join-Path $env:ProgramData 'RMM\Logs'),
  [switch]$Force
)

# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------
$AppName        = 'Google Chrome'
$BaseURL        = 'https://dl.google.com/dl/chrome/install'
$ExpectedSigner = 'O=Google LLC'
$MinFreeMB      = 1024
$MsiTimeoutMin  = 30
$ScriptMutexName = 'Global\PSEndpointAutomation_Install-Chrome'

$ProgressPreference    = 'SilentlyContinue'
$ErrorActionPreference = 'Stop'

# Add TLS 1.2 to whatever is already enabled (SecurityProtocol is a flags enum, not a list)
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$script:ScriptMutex   = $null
$script:WorkDir       = $null
$script:TranscriptOn  = $false

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Write-Log {
  param([string]$Message, [ValidateSet('Info', 'Warn', 'Error')][string]$Level = 'Info')
  $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
  # Write-Host, NOT Write-Output: anything written to the output stream inside a
  # function becomes part of that function's return value. Write-Host still shows
  # in RMM output and in the transcript.
  switch ($Level) {
    'Warn'  { Write-Host $line -ForegroundColor Yellow }
    'Error' { Write-Host $line -ForegroundColor Red }
    default { Write-Host $line }
  }
}

function Exit-Script {
  param([int]$Code, [string]$Message)
  if ($Message) { Write-Log $Message -Level $(if ($Code -in 0, 3010) { 'Info' } else { 'Error' }) }
  if ($script:WorkDir) { Remove-Item -Path $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
  if ($script:ScriptMutex) {
    try { $script:ScriptMutex.ReleaseMutex() } catch { }
    $script:ScriptMutex.Dispose()
  }
  Write-Log "Exiting with code $Code"
  if ($script:TranscriptOn) { try { Stop-Transcript | Out-Null } catch { } }
  exit $Code
}

function Resolve-Settings {
  # RMM script variables arrive as environment variables and override parameters.
  # Every problem is collected and reported together; nothing changes if any input is bad.
  $problems = @()

  foreach ($name in 'InstallerWaitMinutes', 'DownloadRetries') {
    $raw = [Environment]::GetEnvironmentVariable($name)
    if ($raw) {
      $value = 0
      if ([int]::TryParse($raw, [ref]$value)) { Set-Variable -Name $name -Value $value -Scope Script }
      else { $problems += "$name must be a whole number (got '$raw')." }
    }
  }

  if ($env:LogDirectory) { $script:LogDirectory = $env:LogDirectory }

  if ($env:Force) {
    switch ($env:Force.Trim().ToLower()) {
      { $_ -in 'true', '1', 'yes' }  { $script:Force = [switch]$true }
      { $_ -in 'false', '0', 'no' }  { }
      default { $problems += "Force must be true or false (got '$env:Force')." }
    }
  }

  if ($script:InstallerWaitMinutes -lt 1 -or $script:InstallerWaitMinutes -gt 240) {
    $problems += "InstallerWaitMinutes must be between 1 and 240 (got $script:InstallerWaitMinutes)."
  }
  if ($script:DownloadRetries -lt 1 -or $script:DownloadRetries -gt 10) {
    $problems += "DownloadRetries must be between 1 and 10 (got $script:DownloadRetries)."
  }
  if ([string]::IsNullOrWhiteSpace($script:LogDirectory)) {
    $problems += 'LogDirectory cannot be empty.'
  }

  return , $problems
}

function Test-IsElevated {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-MsiBusy {
  # Windows Installer holds this mutex while any MSI install is running
  try {
    $m = [System.Threading.Mutex]::OpenExisting('Global\_MSIExecute')
    $m.Dispose()
    return $true
  }
  catch [System.Threading.WaitHandleCannotBeOpenedException] { return $false }
  catch { return $true }  # exists but access denied = still busy
}

function Wait-MsiIdle {
  param([int]$TimeoutMinutes)
  $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
  while (Test-MsiBusy) {
    if ((Get-Date) -ge $deadline) { return $false }
    Write-Log 'Another MSI install is running. Waiting 30 seconds...'
    Start-Sleep -Seconds 30
  }
  return $true
}

function Get-ChromeInstall {
  # chrome.exe is the most reliable signal. $env:ProgramW6432 is the real 64-bit
  # Program Files even from a 32-bit process.
  $exePaths = @($env:ProgramW6432, ${env:ProgramFiles(x86)}, $env:ProgramFiles) |
    Where-Object { $_ } | Select-Object -Unique |
    ForEach-Object { Join-Path $_ 'Google\Chrome\Application\chrome.exe' }

  $exe = $exePaths | Where-Object { Test-Path $_ } | Select-Object -First 1
  if ($exe) {
    return [pscustomobject]@{ Source = $exe; Version = (Get-Item $exe).VersionInfo.ProductVersion }
  }

  # Fall back to the uninstall registry. Read the 64-bit and 32-bit views on purpose:
  # many RMM agents run 32-bit PowerShell, which otherwise only sees WOW6432Node.
  foreach ($view in 'Registry64', 'Registry32') {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $view)
    $root = $base.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
    try {
      if ($root) {
        foreach ($name in $root.GetSubKeyNames()) {
          $key = $root.OpenSubKey($name)
          if ($key) {
            try {
              if ($key.GetValue('DisplayName') -eq $AppName) {
                return [pscustomobject]@{ Source = "Registry ($view)"; Version = $key.GetValue('DisplayVersion') }
              }
            }
            finally { $key.Close() }
          }
        }
      }
    }
    finally {
      if ($root) { $root.Close() }
      $base.Close()
    }
  }
  return $null
}

function Get-InstallerUrl {
  $arch = (Get-CimInstance -ClassName Win32_Processor | Select-Object -First 1).Architecture
  if ($arch -eq 12) {
    Write-Log 'ARM64 CPU detected. Installing x64 Chrome, which runs under emulation.' -Level Warn
  }
  if ([Environment]::Is64BitOperatingSystem) { return "$BaseURL/googlechromestandaloneenterprise64.msi" }
  return "$BaseURL/googlechromestandaloneenterprise.msi"
}

function Save-Installer {
  param([string]$Url, [string]$Path)
  for ($i = 1; $i -le $DownloadRetries; $i++) {
    try {
      Write-Log "Downloading $Url (attempt $i of $DownloadRetries)"
      # -UseBasicParsing avoids the IE-engine error in Windows PowerShell 5.1 under SYSTEM
      Invoke-WebRequest -Uri $Url -OutFile $Path -UseBasicParsing
      if ((Get-Item $Path).Length -gt 1MB) { return $true }
      Write-Log 'Downloaded file is too small. Probably an error page or a proxy block.' -Level Warn
    }
    catch { Write-Log "Download failed: $($_.Exception.Message)" -Level Warn }
    Remove-Item $Path -Force -ErrorAction SilentlyContinue
    if ($i -lt $DownloadRetries) { Start-Sleep -Seconds (15 * $i) }
  }
  return $false
}

function Test-InstallerSignature {
  param([string]$Path)
  $sig = Get-AuthenticodeSignature -FilePath $Path
  if ($sig.Status -ne 'Valid') {
    Write-Log "Signature status: $($sig.Status)" -Level Warn
    return $false
  }
  if ($sig.SignerCertificate.Subject -notmatch [regex]::Escape($ExpectedSigner)) {
    Write-Log "Unexpected signer: $($sig.SignerCertificate.Subject)" -Level Warn
    return $false
  }
  Write-Log "Signature valid ($($sig.SignerCertificate.Subject))"
  return $true
}

function Invoke-MsiInstall {
  param([string]$Path, [string]$MsiLog)
  $msiexec = Join-Path $env:SystemRoot 'System32\msiexec.exe'
  # Quoted string instead of an array: Start-Process doesn't quote paths with spaces
  $arguments = "/i `"$Path`" /qn /norestart /l*v `"$MsiLog`""

  for ($attempt = 1; $attempt -le 3; $attempt++) {
    if (-not (Wait-MsiIdle -TimeoutMinutes $InstallerWaitMinutes)) { return 4 }

    Write-Log "Running: msiexec $arguments"
    $proc = Start-Process -FilePath $msiexec -ArgumentList $arguments -PassThru -WindowStyle Hidden
    $null = $proc.Handle  # cache the handle so ExitCode is filled in reliably
    if (-not $proc.WaitForExit($MsiTimeoutMin * 60 * 1000)) {
      Write-Log "msiexec still running after $MsiTimeoutMin minutes." -Level Error
      return 4
    }
    $code = $proc.ExitCode
    Write-Log "msiexec exit code: $code"

    if ($code -ne 1618) { return $code }   # 1618 = another install grabbed the lock first
    Write-Log 'Another install started first (1618). Retrying in 60 seconds...' -Level Warn
    Start-Sleep -Seconds 60
  }
  return 1618
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
try {
  $problems = Resolve-Settings
  if ($problems.Count -gt 0) {
    foreach ($p in $problems) { Write-Log $p -Level Error }
    Exit-Script 1 'Invalid input. Nothing was changed.'
  }

  $stamp         = Get-Date -Format 'yyyyMMdd_HHmmss'
  $transcriptLog = Join-Path $LogDirectory "Install-Chrome_$stamp.log"
  $msiLog        = Join-Path $LogDirectory "Install-Chrome_${stamp}_msi.log"

  New-Item -Path $LogDirectory -ItemType Directory -Force | Out-Null
  Start-Transcript -Path $transcriptLog -Force | Out-Null
  $script:TranscriptOn = $true

  Write-Log "Starting $AppName install on $env:COMPUTERNAME as $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
  Write-Log "PowerShell $($PSVersionTable.PSVersion), 64-bit process: $([Environment]::Is64BitProcess)"

  # Stop if the RMM fires this script twice at once
  $createdNew = $false
  $script:ScriptMutex = [System.Threading.Mutex]::new($true, $ScriptMutexName, [ref]$createdNew)
  if (-not $createdNew) {
    $script:ScriptMutex.Dispose(); $script:ScriptMutex = $null
    Exit-Script 7 'Another copy of this script is already running.'
  }

  if (-not (Test-IsElevated)) { Exit-Script 2 'Must run as SYSTEM or an administrator.' }

  # Already installed? Chrome keeps itself updated, so there's nothing to do.
  $existing = Get-ChromeInstall
  if ($existing -and -not $Force) {
    Exit-Script 0 "$AppName $($existing.Version) is already installed ($($existing.Source)). Use -Force to reinstall."
  }
  if ($existing) { Write-Log "Found $AppName $($existing.Version). Reinstalling because Force was set." }

  # Flag per-user installs. They aren't removed, but they can confuse users and inventory.
  $perUser = Get-ChildItem -Path "$env:SystemDrive\Users\*\AppData\Local\Google\Chrome\Application\chrome.exe" -ErrorAction SilentlyContinue
  foreach ($p in $perUser) { Write-Log "Per-user Chrome found: $($p.FullName)" -Level Warn }

  # Disk space
  $drive  = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'"
  $freeMB = [math]::Round($drive.FreeSpace / 1MB)
  if ($freeMB -lt $MinFreeMB) { Exit-Script 5 "Only $freeMB MB free on $env:SystemDrive (need $MinFreeMB MB)." }

  # Download and verify
  $script:WorkDir = Join-Path $env:TEMP ('ChromeInstall_{0}' -f [guid]::NewGuid().ToString('N'))
  New-Item -Path $script:WorkDir -ItemType Directory -Force | Out-Null
  $url       = Get-InstallerUrl
  $installer = Join-Path $script:WorkDir ($url -split '/')[-1]

  if (-not (Save-Installer -Url $url -Path $installer)) { Exit-Script 3 'Download failed after all retries.' }
  if (-not (Test-InstallerSignature -Path $installer)) { Exit-Script 3 'Installer signature check failed. Not installing.' }

  # Install. [int] + last item guards against stray output leaking into the return value.
  $msiCode = [int](@(Invoke-MsiInstall -Path $installer -MsiLog $msiLog)[-1])
  if ($msiCode -eq 4) { Exit-Script 4 'Timed out waiting on Windows Installer.' }
  if ($msiCode -notin 0, 1641, 3010) {
    Exit-Script $msiCode "msiexec failed with exit code $msiCode. See $msiLog"
  }

  # Verify: poll instead of a fixed sleep
  $installed = $null
  for ($i = 0; $i -lt 12 -and -not $installed; $i++) {
    Start-Sleep -Seconds 5
    $installed = Get-ChromeInstall
  }
  if (-not $installed) { Exit-Script 6 "msiexec returned $msiCode but $AppName was not detected." }

  $final = if ($msiCode -in 1641, 3010) { 3010 } else { 0 }
  Exit-Script $final "Installed $AppName $($installed.Version)$(if ($final -eq 3010) { ' (reboot required)' })"
}
catch {
  Write-Log "Unexpected error: $($_.Exception.Message)" -Level Error
  Write-Log $_.ScriptStackTrace -Level Error
  Exit-Script 1
}
