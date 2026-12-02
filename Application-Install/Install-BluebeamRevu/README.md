# Install-BluebeamRevu

Installs or updates **Bluebeam Revu 21** (subscription) silently. Built to run unattended from an RMM as SYSTEM, and safe to run on a schedule: devices that are already current are skipped, and users with Revu open aren't interrupted.

# What it does

1. Checks every input first. If anything is wrong, it lists every problem and exits without changing anything.
2. Relaunches in 64-bit PowerShell if the RMM started a 32-bit host, so it can see 64-bit installs.
3. Makes sure only one copy is running, that it's elevated, and that there's enough free disk space. Warns if a reboot is already pending.
4. Stops if a perpetual-license version (below Revu 21) is installed, so it never replaces one with a subscription version.
5. Downloads the installer (3 attempts), then checks its size and digital signature.
6. Checks that the installer is the expected major version (21 by default), so a new major release isn't rolled out before you've tested it.
7. Exits successfully without installing if the device is already on that version or newer.
8. Waits for Revu to close (optional), and for any other Windows Installer job to finish.
9. Runs the installer with a time limit and checks its exit code.
10. Confirms the version went up, then logs the result.

The download link (`https://bluebeam.com/FullRevuTRIAL`) is Bluebeam's "latest full installer" redirect, so each run gets whatever Bluebeam currently publishes. Despite the name, Revu 21 installs as a normal subscription install. Users sign in with their Bluebeam ID to apply their plan.

# Requirements

- Windows 10 or 11, 64-bit
- Windows PowerShell 5.1
- Run elevated (SYSTEM through an RMM is fine)
- Internet access to `bluebeam.com` and its download host

# Parameters

Every parameter can also be set with an **environment variable of the same name** (for example, RMM script variables). Environment variables win over parameters. Blank values are ignored.

| Parameter / variable | Default | Description |
|---|---|---|
| `InstallerUrl` | `https://bluebeam.com/FullRevuTRIAL` | Where to download the installer. Use a version-specific link from Bluebeam's [download archive](https://support.bluebeam.com/download-archive.html) to pin a version. |
| `RequiredMajorVersion` | `21` | The installer's major version must match. `0` turns the check off. |
| `WaitForAppMinutes` | `0` | Minutes to wait for users to close Revu. `0` = stop straight away if it's open. |
| `WaitForMsiMinutes` | `15` | Minutes to wait for another Windows Installer job to finish. |
| `InstallTimeoutMinutes` | `45` | Maximum time the installer may run before it's stopped. |
| `MinFreeSpaceGB` | `5` | Minimum free space on the system drive. |
| `BlockingProcesses` | `Revu,PbMngr5` | Comma-separated process names that block the install while running. |
| `ForceReinstall` | off | Install even if the same or a newer version is already there. Variable accepts `true` / `false`. |
| `VersionCustomField` | blank (off) | NinjaOne only: a custom field to write the installed version to. |
| `LogDirectory` | `C:\ProgramData\RMM\Logs` | Folder for transcript logs. |

# Usage

Run by hand from an elevated PowerShell prompt:

```powershell
.\Install-BluebeamRevu.ps1
```

Wait up to 30 minutes for users to close Revu, and also wait for Outlook:

```powershell
.\Install-BluebeamRevu.ps1 -WaitForAppMinutes 30 -BlockingProcesses 'Revu,PbMngr5,OUTLOOK'
```

Pin a specific release (link copied from Bluebeam's download archive):

```powershell
.\Install-BluebeamRevu.ps1 -InstallerUrl 'https://<version-specific-link-from-the-archive>'
```

# RMM setup

Written and tested with NinjaOne. Other RMMs work the same way if they run PowerShell as SYSTEM and pass variables as environment variables.

1. Create a new PowerShell script and paste in `Install-BluebeamRevu.ps1`.
2. Set it to run as **System**, with **64-bit** PowerShell if that's an option.
3. Set the script timeout longer than the waits you've configured (for example, `WaitForAppMinutes` + `WaitForMsiMinutes` + `InstallTimeoutMinutes` + 10 minutes).
4. Optional: add script variables named after the parameters above, such as `waitForAppMinutes` (integer) or `forceReinstall` (checkbox).
5. Optional: create a text custom field (for example, `bluebeamRevuVersion`) and set `VersionCustomField` to its name.
6. Run it on a test group first, then schedule it (for example, weekly outside working hours) to keep devices current.

# Exit codes

`0` means success. Anything else means failure, and RMMs report it that way. The specific number tells you why.

| Code | Meaning |
|---|---|
| `0` | Installed or updated, or already current. A reboot may be needed; check the output. |
| `1` | Invalid input (nothing changed) or an unexpected error |
| `2` | Not running elevated |
| `10` | Revu (or another blocking process) still running after the wait |
| `11` | Perpetual-license version (below 21) installed. Not updated. |
| `12` | Another Windows Installer job still running after the wait |
| `13` | Not enough free disk space |
| `14` | Another copy of this script is already running |
| `20` | Download failed, or the installer failed the size or signature check |
| `21` | Installer failed or timed out |
| `22` | Install finished but the version check afterwards failed |
| `23` | Installer is a different major version than `RequiredMajorVersion` |

# Logs

Output is plain text with `[Info]`, `[Warn]` and `[Error]` prefixes. A full transcript of each run is also saved to:

```
C:\ProgramData\RMM\Logs\Install-BluebeamRevu_<date>_<time>.log
```

The last 10 logs for this script are kept. Change the folder with `LogDirectory`.

# Before you deploy

Check these on a test device first, because they depend on Bluebeam's current installer:

- **Process names.** Open Revu and Revu Administrator, then confirm the names with `Get-Process`. Update `BlockingProcesses` if they're different.
- **Signer name.** Run `Get-AuthenticodeSignature` on a downloaded installer and make sure the signer matches `$SignerPattern` near the top of the script.
- **Installer version.** Check that `(Get-Item .\installer.exe).VersionInfo.ProductVersion` matches the version Revu installs. If it doesn't, set `RequiredMajorVersion` to `0`. The script will then install on every run instead of skipping devices that are already current.
- **Office add-ins.** Revu adds plugins to Outlook and Office. Bluebeam says Outlook must be closed for the install to finish, so consider adding `OUTLOOK` (and `WINWORD`, `EXCEL`) to `BlockingProcesses`.

# Changelog

| Version | Changes |
|---|---|
| 1.0 | First release. Inspired by an earlier install script by Aaron J. Stevenson; rewritten with input validation, wait logic, download checks, version guards, exit-code handling and logging. |
