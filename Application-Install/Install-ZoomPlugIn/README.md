# Install-ZoomOutlookPlugIn

Installs or updates the **Zoom Outlook Plug-in** for classic Outlook on Windows. The script downloads the latest MSI straight from Zoom, checks it, installs it silently for all users, and confirms the install worked.

The script is built to run unattended as SYSTEM from an RMM, and it also works from an elevated PowerShell prompt.

> **Classic Outlook only.** The plug-in is a COM add-in, so it doesn't work in the new Outlook for Windows or Outlook on the web. For those, use Zoom's web add-in ("Zoom for Outlook"), deployed from the Microsoft 365 admin center under **Integrated apps**.

# What it does

1. **Validates input.** If any parameter or RMM variable is bad, the script lists every problem, changes nothing and exits with `1`.
2. **Prevents overlapping runs.** If the RMM re-queues or double-runs the job, a second copy waits for the first one (up to 5 minutes) and doesn't start on top of it.
3. **Checks what's installed.** It reads both the 64-bit and 32-bit registry views, so it gets the right answer from either kind of PowerShell host.
4. **Picks the installer** based on Outlook's bitness. If Office isn't installed yet, it uses the Windows architecture instead, so Office doesn't need to be installed first. The plug-in registers itself for both 32-bit and 64-bit Outlook.
5. **Downloads the MSI**, retrying with increasing waits if the download fails.
6. **Verifies the digital signature.** The file must be validly signed by Zoom, or nothing is installed.
7. **Skips the install** if the same or a newer version is already installed. This makes it safe to run on a schedule.
8. **Waits for other installs.** If Windows Update, an Office install or another RMM job is running, it waits up to `MsiWaitMinutes`, and retries if msiexec still reports that another install is in progress (exit code `1618`).
9. **Installs silently** with a verbose MSI log. If Outlook is open, it doesn't close it; the plug-in loads the next time Outlook starts.
10. **Confirms the result.** It checks that the app is registered in Windows and that Outlook will load the add-in at startup (`LoadBehavior=3`).
11. **Cleans up** the downloaded installer, keeps the logs and returns a meaningful exit code.

# Requirements

- Windows 10 / 11
- Windows PowerShell 5.1
- Admin rights (SYSTEM via an RMM, or an elevated prompt)
- Outbound HTTPS to `zoom.us`

# Usage

```powershell
# Default run
.\Install-ZoomOutlookPlugIn.ps1

# Reinstall even if it's already current, and wait longer for other installs
.\Install-ZoomOutlookPlugIn.ps1 -ForceReinstall -MsiWaitMinutes 30
```

# Parameters

| Parameter | Type | Default | Description |
|---|---|---|---|
| `MsiWaitMinutes` | Int (1–120) | `15` | Maximum minutes to wait for another MSI installation to finish. |
| `DownloadRetries` | Int (1–10) | `3` | Number of download attempts. |
| `ForceReinstall` | Switch | Off | Reinstall even if the same or a newer version is already installed. |
| `LogPath` | String | `C:\ProgramData\RMM\Logs\ZoomOutlookPlugin` | Folder for the script transcript and the MSI log. |

# RMM setup

Run the script as **SYSTEM** in a 64-bit PowerShell host if your RMM lets you choose. 32-bit hosts work too.

Every parameter can also be set with an RMM script variable. These are passed to the script as environment variables, and they override the parameters:

| Variable name | Type | Example |
|---|---|---|
| `MsiWaitMinutes` | Integer | `30` |
| `DownloadRetries` | Integer | `5` |
| `ForceReinstall` | Checkbox / text | `true` or `false` |
| `LogPath` | Text | `D:\Logs\Zoom` |

Script variables are passed as environment variables in NinjaOne. Other RMMs that do the same will work, and most others can pass the values as parameters instead.

# Exit codes

| Code | Meaning |
|---|---|
| `0` | Installed, or already up to date |
| `1` | Bad input, or the install failed (see the logs) |
| `1618` | Another installation was still running after the wait period. Safe to retry later. |
| `3010` | Installed; restart required (msiexec's `1641` is also reported as `3010`) |
| Other | Raw msiexec exit code |

> This script returns `1618` and `3010` in addition to the repo's standard `0` / `1`, so the RMM can tell "try again later" and "restart needed" apart from a real failure. If your RMM treats any non-zero code as a failure, you can set up conditions or alerts on these two codes.

# Logs

The logs are written to `LogPath` on each device:

- `Install-<timestamp>.log`: the script transcript (the same output the RMM shows)
- `MSI-<timestamp>.log`: the verbose msiexec log. For `1603` errors, search it for `Return value 3`.

# Example output

```
[Info] [2026-01-01 09:00:00] Starting Zoom Outlook Plug-in install. Host: PC-0001 | User: NT AUTHORITY\SYSTEM | 64-bit process: True
[Info] [2026-01-01 09:00:00] Not currently installed.
[Info] [2026-01-01 09:00:00] Office/Outlook not detected (may be installed later). Using Windows architecture (x64).
[Info] [2026-01-01 09:00:00] Downloading (1/3): https://zoom.us/client/latest/ZoomOutlookPluginSetup.msi?archType=x64
[Info] [2026-01-01 09:00:01] Signature OK: CN="Zoom Communications, Inc.", O="Zoom Communications, Inc.", ...
[Info] [2026-01-01 09:00:01] Downloaded version: 7.2.0
[Info] [2026-01-01 09:00:01] Running msiexec (attempt 1/3).
[Info] [2026-01-01 09:00:05] msiexec exit code: 0
[Info] [2026-01-01 09:00:05] MSI reported success.
[Info] [2026-01-01 09:00:05] Verified: Zoom Outlook Plugin [7.2.0]
[Info] [2026-01-01 09:00:05] Outlook add-in registration: ZoomOutlookPlugin.OutlookConnector [Registry64] LoadBehavior=3
[Info] [2026-01-01 09:00:05] Outlook add-in registration: ZoomOutlookPlugin.OutlookConnector [Registry32] LoadBehavior=3
[Info] [2026-01-01 09:00:05] Exiting with code 0. Logs: C:\ProgramData\RMM\Logs\ZoomOutlookPlugin
```

# Troubleshooting

- **The Zoom button is missing in Outlook after a successful install.** Restart Outlook. If the button is still missing, Outlook may have turned the add-in off for that user because it was slow to load or crashed. Turn it back on under **File → Options → Add-ins → Manage: COM Add-ins / Disabled Items**. The script can't check this, because it runs as SYSTEM and the setting is stored separately for each user.
- **Exit code `1618`.** Another install was running for the whole wait period. Run the script again later, or raise `MsiWaitMinutes`.
- **The signature check failed.** The download was incomplete or intercepted (for example, by a proxy doing SSL inspection). Nothing was installed.
- **The download failed.** Check that the device can reach `zoom.us` over HTTPS.

# Changelog

| Version | Date | Changes |
|---|---|---|
| 2.0 | 2026-12-02 | Rewrite: correct exit codes, signature check, version-based skip, waits for other MSI installs, single-instance lock, download retries, bitness-aware download, registry checks for 32-bit and 64-bit hosts, add-in registration check, RMM variable support, verbose logging. |
| 1.0 | — | Initial version: download and silent install. |
