# Install-Zoom

Installs or updates **Zoom Workplace** machine-wide using Zoom's official MSI. Built to run unattended from an RMM as SYSTEM, and safe to schedule: if Zoom is already current, it does nothing.

# What it does

1. Checks its inputs. If any are bad, it lists every problem and exits without changing anything.
2. Takes a lock so two copies of the script can't run at the same time.
3. Checks for admin rights and at least 1 GB free on the system drive.
4. Reports any existing machine-wide Zoom install, and warns about per-user installs in `C:\Users\*\AppData\Roaming\Zoom`.
5. If Zoom is installed and a meeting seems to be in progress, defers instead of closing someone's call (unless `-Force`).
6. Downloads the latest MSI from `zoom.us` (x64 or x86 to match the OS), retrying up to 3 times.
7. Checks the MSI's Authenticode signature is valid and signed by Zoom.
8. Reads the MSI's version and skips the install if the same or newer version is already installed.
9. Waits for any other Windows Installer job to finish, then installs silently. If Windows Installer reports another install in progress (1618), it waits and retries once.
10. Confirms the new version in the registry, checking both 64-bit and 32-bit views so it works even if the RMM agent runs 32-bit PowerShell.

Install options used: all users, auto-update enabled, no desktop shortcut, no restart.

# Requirements

- Windows 10 / 11, Windows PowerShell 5.1
- Run as SYSTEM or from an elevated prompt
- Outbound HTTPS to `zoom.us`

# Parameters

| Parameter | Default | Description |
|---|---|---|
| `-MsiWaitMinutes` | `15` | How long to wait for another Windows Installer job to finish (1-120). |
| `-LogDirectory` | `C:\ProgramData\RMM\Logs` | Folder for the MSI log and PowerShell transcript. Must be a full path. |
| `-Force` | off | Install even if a Zoom meeting seems to be in progress. |

# RMM script variables

If your RMM passes script variables as environment variables, these override the parameters above. Create them in your RMM with these names:

| Variable | Type | Example |
|---|---|---|
| `msiWaitMinutes` | Integer | `30` |
| `logDirectory` | Text | `C:\ProgramData\IT\Logs` |
| `force` | Checkbox / text | `true` or `false` |

# Exit codes

| Code | Meaning | Suggested RMM handling |
|---|---|---|
| `0` | Installed, or already current | Success |
| `1` | Bad input or failure | Failure; check the output and logs |
| `2` | Deferred: a meeting seems to be in progress | Retry later |
| `1618` | Another install was still running after the wait period, or another copy of this script was running | Retry later |
| `3010` | Installed; a reboot is required to finish | Success; schedule a reboot |

Check how your RMM treats non-zero codes. Some mark every non-zero code as failed, which is what you want for `2` and `1618` so deferred devices don't look finished, but may also flag `3010`.

# Logs

Each run writes two files to the log folder:

- `ZoomInstall_<timestamp>.ps.log`: transcript of the script's output
- `ZoomInstall_<timestamp>.msi.log`: verbose Windows Installer log. When an install fails, the reason is usually here (search for `Return value 3`).

# Examples

```powershell
# Default run
.\Install-Zoom.ps1

# Install even if a meeting is in progress, and wait up to 30 minutes for other installs
.\Install-Zoom.ps1 -Force -MsiWaitMinutes 30

# Custom log folder
.\Install-Zoom.ps1 -LogDirectory 'C:\ProgramData\IT\Logs'
```

Example output from a fresh install:

```
[Info] Zoom Workplace is not installed machine-wide.
[Info] Downloading Zoom Workplace from https://zoom.us/client/latest/ZoomInstallerFull.msi?archType=x64
[Info] Signature OK: CN="Zoom Communications, Inc.", O="Zoom Communications, Inc.", ...
[Info] Downloaded MSI version: 7.2.51704
[Info] Installing (attempt 1). MSI log: C:\ProgramData\RMM\Logs\ZoomInstall_20261202_111044.msi.log
[Info] msiexec exit code: 0
[Info] Verified: Zoom Workplace (64-bit) [7.2.51704]
[Info] Exit code: 0
```

# Testing checklist

Before rolling out widely, test each path on a test device:

- [ ] **Fresh install**: no Zoom installed; exits `0` with a `Verified` line.
- [ ] **Already current**: run again right after; reports "Nothing to do" and exits `0`.
- [ ] **Upgrade**: install an older Zoom MSI first; the script upgrades it.
- [ ] **Meeting in progress**: join a test meeting; exits `2`. Run again with `-Force` to check the override.
- [ ] **Another install running**: start another MSI install and leave it open; the script waits, then installs.
- [ ] **Overlapping runs**: start the script twice back to back; the second exits `1618`.
- [ ] **RMM reporting**: confirm your RMM marks `2` and `1618` as not finished.

# Known limitations

- **Meeting check is a best guess.** It looks for `CptHost.exe`, which Zoom runs during meetings and screen sharing. Confirm this in your environment by joining a meeting and running `Get-Process CptHost`.
- **Per-user installs aren't removed.** They're only reported. Users may keep launching the old per-user copy until it's removed (Zoom provides a cleanup tool for this).
- **No ARM64 build.** On ARM64 devices, the x64 MSI is installed. Zoom publishes ARM64 builds; an ARM64 branch may be added later.
- **Downloads from Zoom at run time.** Devices without internet access, or with `zoom.us` blocked by a proxy, will fail at the download step.

# Changelog

| Version | Date | Changes |
|---|---|---|
| 1.0.0 | 2026-12-02 | First release. |
