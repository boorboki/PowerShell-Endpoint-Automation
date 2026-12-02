# Install-Chrome

Installs **Google Chrome Enterprise** system-wide, silently, from Google's official MSI. Built to run unattended as SYSTEM from an RMM, with real exit codes so failures show up as failures.

# What it does

1. Validates input (parameters or RMM script variables). If anything is invalid, every problem is listed and nothing changes.
2. Makes sure only one copy of the script is running, and that it's running elevated.
3. Exits `0` without changes if system-wide Chrome is already installed (Chrome updates itself). Use `-Force` to reinstall.
4. Warns about per-user Chrome installs under `C:\Users\*\AppData\Local`. They aren't removed.
5. Checks for at least 1 GB of free space on the system drive.
6. Downloads the 64-bit or 32-bit MSI to match the OS. Retries with increasing waits and rejects tiny files such as proxy error pages.
7. Verifies the MSI's Authenticode signature is valid and signed by **Google LLC**.
8. Waits for any other MSI install to finish (Windows Installer's `Global\_MSIExecute` lock), then installs. Retries if msiexec returns `1618`.
9. Confirms Chrome is present after the install and returns the result.

# Requirements

- Windows 10 / 11
- Windows PowerShell 5.1
- Run elevated (SYSTEM or a local administrator)
- Outbound HTTPS to `dl.google.com`

# Parameters

| Parameter | Type | Default | Description |
|---|---|---|---|
| `InstallerWaitMinutes` | int (1–240) | `20` | How long to wait for another MSI install to finish. |
| `DownloadRetries` | int (1–10) | `3` | Download attempts before failing. |
| `LogDirectory` | string | `C:\ProgramData\RMM\Logs` | Where the transcript and verbose msiexec log are saved. |
| `Force` | switch | off | Reinstall even if Chrome is already installed. |

# Usage

Run by hand from an elevated PowerShell prompt:

```powershell
.\Install-Chrome.ps1
.\Install-Chrome.ps1 -Force -InstallerWaitMinutes 45
```

# RMM setup

1. Create a new PowerShell script in your RMM and paste in `Install-Chrome.ps1`.
2. Set it to run as **SYSTEM**. 64-bit PowerShell is preferred, but the script also detects Chrome correctly from 32-bit PowerShell.
3. Optional: add script variables. They are passed as environment variables and override the parameters above.

   | Variable name | Type | Example |
   |---|---|---|
   | `InstallerWaitMinutes` | Integer | `30` |
   | `DownloadRetries` | Integer | `3` |
   | `LogDirectory` | String | `C:\ProgramData\RMM\Logs` |
   | `Force` | Checkbox / String | `true` or `false` |

4. Treat exit codes `0` and `3010` as success.

# Exit codes

| Code | Meaning |
|---|---|
| `0` | Success: installed, or already installed |
| `3010` | Success, reboot required |
| `1` | Bad input or unexpected error |
| `2` | Not running elevated |
| `3` | Download or signature check failed |
| `4` | Timed out waiting for another install or for msiexec |
| `5` | Not enough free disk space |
| `6` | msiexec reported success but Chrome was not detected |
| `7` | Another copy of this script is already running |
| other | msiexec exit code, passed through. Check the msiexec log. |

Exit codes other than `0`/`1` are an exception to the repo-wide convention, so the RMM's failure output tells you why it failed without opening the log.

# Logs

Each run writes two files to `LogDirectory`:

- `Install-Chrome_<timestamp>.log` – the full script transcript
- `Install-Chrome_<timestamp>_msi.log` – verbose msiexec log, the place to look for `1603` errors

# Example output

```
[2026-12-02 11:43:26] [Info] Starting Google Chrome install on PC-0001 as NT AUTHORITY\SYSTEM
[2026-12-02 11:43:26] [Info] PowerShell 5.1.22621.2506, 64-bit process: True
[2026-12-02 11:43:28] [Info] Downloading https://dl.google.com/dl/chrome/install/googlechromestandaloneenterprise64.msi (attempt 1 of 3)
[2026-12-02 11:43:35] [Info] Signature valid (CN=Google LLC, O=Google LLC, ...)
[2026-12-02 11:43:35] [Info] Running: msiexec /i "C:\Windows\TEMP\ChromeInstall_<guid>\googlechromestandaloneenterprise64.msi" /qn /norestart /l*v "C:\ProgramData\RMM\Logs\Install-Chrome_20261202_114326_msi.log"
[2026-12-02 11:44:32] [Info] msiexec exit code: 0
[2026-12-02 11:44:37] [Info] Installed Google Chrome 158.0.8127.108
[2026-12-02 11:44:37] [Info] Exiting with code 0
```

# Notes

- **ARM64 devices** get the x64 build, which runs under emulation. A warning is logged.
- **Chrome policies** (homepage, extensions, updates) aren't set here. Manage those with Group Policy, Intune, or Chrome Browser Cloud Management.
- **Already installed** means a system-wide install in Program Files. Per-user installs don't count and only trigger a warning.

# Testing checklist

- [ ] Device without Chrome: installs, exits `0`
- [ ] Run again on the same device: exits `0` with "already installed", no download
- [ ] `Force` set: reinstalls, exits `0`
- [ ] Bad download URL (edit `$BaseURL` on a test copy): retries, exits `3`
- [ ] Another MSI install running: logs that it's waiting, then continues
- [ ] Invalid script variable (for example `DownloadRetries = abc`): exits `1`, nothing changed

# Changelog

| Version | Date | Changes |
|---|---|---|
| 1.0 | 2026-12-02 | First release: signature check, MSI lock wait, single-instance lock, real exit codes, install verification, RMM script variable support. |
