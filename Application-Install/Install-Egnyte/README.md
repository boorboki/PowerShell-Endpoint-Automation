# Install-Egnyte

Silently installs or upgrades the **Egnyte Desktop App (64-bit)** on Windows 10/11. Built to run unattended from an RMM as SYSTEM; also works from an elevated PowerShell prompt.

The script downloads the latest MSI straight from Egnyte, checks that it is signed by Egnyte, installs it with the restart suppressed, and confirms the app is registered afterwards. It never restarts the device itself.

# Requirements

- Windows 10 or 11, **64-bit** (Egnyte dropped 32-bit Windows from Desktop App 4.2.1)
- Windows PowerShell 5.1
- Run elevated (SYSTEM via RMM is fine)
- Outbound HTTPS to `egnyte-cdn.egnyte.com`
- About 2 GB free on the system drive (the MSI alone is ~300 MB)

# What it does

1. **Relaunches in 64-bit PowerShell** if the RMM agent started a 32-bit host. Otherwise registry redirection hides the 64-bit app and detection fails.
2. **Validates input.** Every problem is listed, and nothing is changed if any input is bad.
3. **Pre-flight checks:** elevation, 64-bit OS, free disk space, pending reboot, and a lock so two copies of the script can't run at once.
4. **Downloads the MSI** (3 attempts) and checks its **Authenticode signature** is valid and issued to Egnyte, Inc.
5. **Skips the install** if the same or a newer 64-bit version is already installed.
6. **Waits for other installs.** If another Windows Installer job is running (`Global\_MSIExecute`), the script waits up to 15 minutes, and retries if msiexec returns `1618`.
7. **Installs** with:
   ```
   msiexec /i <msi> ALLUSERS=1 ED_UPDATE_ON_BOOT=1 REBOOT=ReallySuppress [MsiProperties] /norestart /qn /l*v <log>
   ```
8. **Verifies** the app is registered, then writes a restart-required marker file.

# Restarts

The 64-bit Desktop App finishes installing on the next boot. Egnyte requires `ED_UPDATE_ON_BOOT=1` whenever the restart is suppressed (`/norestart` or `REBOOT=ReallySuppress`). Using `REBOOT=ReallySuppress` without it can leave a corrupt install. The script always sets all three, so the device is **never restarted by the script**.

Plan the restart yourself, for example:

- Add a reboot step after this script in the same RMM task or policy, with your usual user warning or deferral.
- Let your normal patch-cycle reboot finish it.
- Find devices still waiting by checking for the marker file (see below). The script deletes the marker on its next run if the device has restarted since.

# Parameters

Every parameter is optional.

| Parameter | Default | Description |
|---|---|---|
| `-DownloadUrl` | Egnyte "latest" x64 MSI | Must be `https://`. Point this at an internal share or a pinned version if you don't want "latest". |
| `-MsiProperties` | *(none)* | Extra MSI properties, space separated, e.g. `ED_DRIVE_DOMAIN=example ED_DRIVE_SSO=1`. May not set `REBOOT`, `ED_UPDATE_ON_BOOT` or `ALLUSERS`. |
| `-MinFreeGB` | `2` | Minimum free space on the system drive. |
| `-AbortOnPendingReboot` | off | Stop without installing if Windows already has a reboot pending. When off, a pending reboot is only reported as a warning. |
| `-RebootExitCode` | `0` | Exit code when the install succeeded but needs a restart. `0` suits RMMs that treat any non-zero code as failure (e.g. NinjaOne). Use `3010` for MECM, Intune Win32 apps, PDQ, etc. Only `0` and `3010` are accepted. |
| `-LogDirectory` | `C:\ProgramData\RMM\Logs` | Where the transcript and verbose MSI log go. |

# RMM script variables

If your RMM passes script variables as environment variables (NinjaOne does), these override the parameters above:

| Variable | Type | Example |
|---|---|---|
| `downloadUrl` | Text | `https://files.example.com/egnyte/EgnyteDesktopApp_x64.msi` |
| `msiProperties` | Text | `ED_DRIVE_DOMAIN=example ED_DRIVE_SSO=1` |
| `minFreeGB` | Integer | `2` |
| `abortOnPendingReboot` | Checkbox | `true` / `false` |
| `rebootExitCode` | Integer | `0` or `3010` |
| `logDirectory` | Text | `C:\ProgramData\RMM\Logs` |

# Examples

```powershell
# Defaults: latest 64-bit build, exit 0 when a restart is needed
.\Install-Egnyte.ps1

# Pre-set the drive domain and SSO, report 3010 to a tool that understands it
.\Install-Egnyte.ps1 -MsiProperties 'ED_DRIVE_DOMAIN=example ED_DRIVE_SSO=1' -RebootExitCode 3010

# Refuse to install on devices that already need a reboot
.\Install-Egnyte.ps1 -AbortOnPendingReboot
```

See Egnyte's *Desktop App for Windows Mass Deployment* guide for the full list of `ED_*` properties.

# RMM setup

- **Run as:** System
- **Architecture:** 64-bit if your RMM offers the choice (the script relaunches itself in 64-bit PowerShell either way)
- **Timeout:** at least 30 minutes. The download is ~300 MB, and the script can wait up to 15 minutes for other installs to finish.
- **Success:** exit code `0` (or `3010` if you set `-RebootExitCode 3010`)

# Exit codes

| Code | Meaning |
|---|---|
| `0` | Installed (restart needed), already up to date, or the installer started a restart itself |
| `3010` | Installed, restart needed. Only when `-RebootExitCode 3010` is set |
| `1` | Failed or blocked: bad input, pre-flight check, download, signature, msiexec error, or app not detected afterwards. The output says which, including the msiexec code. |

# Files and logs

| Path | Purpose |
|---|---|
| `C:\ProgramData\RMM\Logs\Egnyte-Install-<timestamp>.log` | PowerShell transcript |
| `C:\ProgramData\RMM\Logs\Egnyte-MSI-<timestamp>.log` | Verbose msiexec log. Check here first for any msiexec failure. |
| `C:\ProgramData\RMM\Egnyte\REBOOT_REQUIRED.txt` | Present until the device restarts after an install |
| `C:\ProgramData\RMM\Egnyte\EgnyteDesktopApp_x64.msi` | Deleted after success; **kept after a failure** for troubleshooting |

# Sample output

```
[Info] Egnyte Desktop App install started 2026-12-02T11:17:53 on PC-0001
[Info] OS architecture: 64-bit | 64-bit PowerShell: True
[Warn] Windows already has a reboot pending: PendingFileRename
[Info] No existing Egnyte Desktop App found.
[Info] Downloading (attempt 1 of 3): https://egnyte-cdn.egnyte.com/egnytedrive/win/en-us/latest/EgnyteConnectWin.msi?archType=x64
[Info] Downloaded 307.13 MB
[Info] Signature: Valid | CN="Egnyte, Inc.", O="Egnyte, Inc.", ...
[Info] Downloaded MSI version: 4.9.0.213
[Info] Running msiexec (attempt 1 of 3): /i "..." ALLUSERS=1 ED_UPDATE_ON_BOOT=1 REBOOT=ReallySuppress /norestart /qn /l*v "..."
[Info] msiexec exit code: 0
[Info] Installed: Egnyte Desktop App 4.9.0.213 at C:\Program Files\Egnyte Connect
[Info] RESULT: SUCCESS - RESTART REQUIRED to finish the installation.
[Info] Restart the device (or let your RMM schedule it) to complete setup.
[Info] Exit code: 0
```

# Notes

- **Antivirus exclusions:** from 4.2.1 the app installs to `C:\Program Files\Egnyte Connect\` instead of `C:\Program Files (x86)\Egnyte Connect\`. Update any exclusions, and cover both paths while devices are mid-upgrade.
- **`PendingFileRename` warnings** are common and usually harmless. Most installers and updates set this flag.
- **ARM64 devices** get a warning only. The x64 build runs under emulation; confirm Egnyte supports your hardware.
- **Detection** looks for an Uninstall registry entry whose DisplayName starts with `Egnyte Desktop App`.

# Changelog

| Date | Change |
|---|---|
| 2026-12-02 | Initial public version |
