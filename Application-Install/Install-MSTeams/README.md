# Install-Teams

Installs the new Microsoft Teams client for every user on a Windows device and removes the classic Teams Machine-Wide Installer. Built to run unattended as SYSTEM from an RMM, and also works from an elevated PowerShell prompt.

It uses Microsoft's `teamsbootstrapper.exe` to **provision** Teams. Provisioning stages the app on the device so it installs into every profile, including users who sign in for the first time later. Users who are already signed in get it registered right away, so it shows up without a sign-out.

## What it does

1. **Checks input.** Bad RMM script variables are all reported, and nothing is changed.
2. **Makes sure only one copy runs.** A second run waits for the first to finish.
3. **Checks prerequisites:**
   - Running elevated or as SYSTEM
   - Windows build 19041 or later
   - At least 2 GB free on the system drive
   - The AppX Deployment Service (`AppXSvc`) isn't disabled
   - Warns if a policy restricts sideloaded apps, if the WebView2 runtime is missing, or if a reboot is pending
4. **Skips the install if Teams is already provisioned**, unless `-Force` is used.
5. **Downloads the bootstrapper and the correct MSIX** for the device's architecture (x64, x86 or ARM64), retrying up to 3 times.
6. **Checks the downloads.** The bootstrapper must have a valid Microsoft signature, and the MSIX must be a sensible size.
7. **Waits for other installs to finish.** This covers any Windows Installer (MSI) job and any other running `teamsbootstrapper.exe`.
8. **Provisions Teams and confirms it worked.** It reads the bootstrapper's result and checks that the provisioned package exists, instead of assuming success.
9. **Removes the classic Teams Machine-Wide Installer**, but only after the new client is confirmed, so users are never left without Teams.
10. **Registers Teams for signed-in users** through a temporary scheduled task that runs in each user's session. The task is deleted afterward.
11. **Logs everything** and exits with a specific code.

## Requirements

- Windows 10 (build 19041+) or Windows 11
- Windows PowerShell 5.1
- Run elevated (RMM agents normally run as SYSTEM)
- Internet access to `go.microsoft.com` and Microsoft's download servers

## Usage

```powershell
# Standard run
.\Install-Teams.ps1

# Reinstall even if Teams is already provisioned
.\Install-Teams.ps1 -Force

# Install only - leave classic Teams and signed-in users alone
.\Install-Teams.ps1 -SkipClassicRemoval -SkipUserRegistration
```

## Parameters

| Parameter | Default | Description |
|---|---|---|
| `-Force` | off | Install even if Teams is already provisioned. |
| `-WaitTimeoutMinutes` | `15` | How long to wait for other installers or another copy of this script (1–240). |
| `-SkipClassicRemoval` | off | Don't remove the classic Teams Machine-Wide Installer. |
| `-SkipUserRegistration` | off | Don't register Teams for users who are already signed in. They get it at their next sign-in instead. |

## RMM setup

Run the script as **SYSTEM**. Give it a timeout of at least 30 minutes: the downloads, the wait for other installers and the user registration step can add up on a slow connection.

RMM script variables override the parameters above. They arrive as environment variables. Create any you want using these names:

| Script variable | Type | Values |
|---|---|---|
| `force` | Checkbox | `true` / `false` |
| `skipClassicRemoval` | Checkbox | `true` / `false` |
| `skipUserRegistration` | Checkbox | `true` / `false` |
| `waitTimeoutMinutes` | Integer | `1`–`240` |

**Tip:** to report the installed Teams version across your fleet, add a line at the end of the script that writes `(Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'MSTeams').Version` to a custom field. Use your RMM's own command for writing custom fields.

## Exit codes

| Code | Meaning |
|---|---|
| `0` | Success. Teams was installed, or was already present. |
| `1` | Bad input, or the new Teams install failed. Classic Teams is left in place. |
| `2` | New Teams installed, but removing the classic machine-wide installer failed. |
| `3` | A prerequisite check failed. Nothing was changed. |
| `4` | Timed out waiting for another installer or another copy of this script. |

Warnings (pending reboot, missing WebView2, a user not registered yet) don't change the exit code.

## Logs

- Full transcript of each run: `C:\ProgramData\RMM\Logs\TeamsInstall_<date>_<time>.log` (the last 10 runs are kept)
- Classic Teams uninstall log: `C:\ProgramData\RMM\Logs\TeamsClassicUninstall_<GUID>.log`

Example output:

```
[Info] 2026-01-15 09:12:01  Running as: NT AUTHORITY\SYSTEM
[Info] 2026-01-15 09:12:01  OS build: 22621
[Info] 2026-01-15 09:12:01  Free space on C:: 180.4 GB
[Info] 2026-01-15 09:12:01  WebView2 runtime: 131.0.2903.70
[Info] 2026-01-15 09:12:02  Microsoft Teams [25000.0000.0000.000] already provisioned - nothing to do.
[Info] 2026-01-15 09:12:02  Teams (classic) machine-wide installer not present.
[Info] 2026-01-15 09:12:03  Registering Teams for signed-in user(s): CONTOSO\jdoe
[Info] 2026-01-15 09:12:15  Teams registered for CONTOSO\jdoe.
[Info] 2026-01-15 09:12:17  Finished with exit code 0. Log: C:\ProgramData\RMM\Logs\TeamsInstall_20260115_091200.log
```

## Checking the result on a device

New Teams is an MSIX app, so it **won't appear in Control Panel → Programs and Features**. Look in **Settings → Apps → Installed apps**, or run this from an elevated PowerShell:

```powershell
# Provisioned for all users (returns a version if installed)
Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'MSTeams' | Select-Object DisplayName, Version

# Per-user state: "Installed" = ready for that user, "Staged" = registers at their next sign-in
(Get-AppxPackage -Name MSTeams -AllUsers).PackageUserInformation
```

If a signed-in user still shows `Staged`, they can sign out and back in. Or run this as that user in a normal (not elevated) PowerShell:

```powershell
Add-AppxPackage -RegisterByFamilyName -MainPackage MSTeams_8wekyb3d8bbwe
```

## Notes and limitations

- **Per-user classic Teams isn't removed.** This script removes the machine-wide installer only. Copies of classic Teams that users installed in their own profile (`%LocalAppData%\Microsoft\Teams`) need a separate cleanup.
- **Users may see a brief window flash** while Teams is registered for them. It's the hidden PowerShell window from the registration task.
- **Minimum build:** `$MinOSBuild` is set to 19041. Check it against Microsoft's current [Teams client system requirements](https://learn.microsoft.com/en-us/microsoftteams/teams-client-system-requirements) and adjust if needed.
- **First sign-in timing:** for new profiles, Windows registers Teams in the background while the profile loads. It can take a minute before it appears in Start.

## Testing checklist

Test on a small group first, covering these cases:

- [ ] Device with Teams already provisioned → exit `0`, "already provisioned"
- [ ] Device with classic Teams installed → new Teams provisioned, classic removed, exit `0`
- [ ] Device with a user signed in → "Teams registered for &lt;user&gt;", and Teams appears in Start without a sign-out
- [ ] Another MSI install running, with `waitTimeoutMinutes` = `1` → exit `4`, and the RMM shows a failure
- [ ] Bad script variable value (e.g. `waitTimeoutMinutes` = `999`) → exit `1`, and nothing changed

## Credits

Based on [`InstallTeams.ps1`](https://github.com/wise-io/scripts) by Aaron J. Stevenson, used under the MIT License. See [THIRD-PARTY-NOTICES.md](./THIRD-PARTY-NOTICES.md).

## Changelog

| Version | Changes |
|---|---|
| 1.0 | First release. Adds to the original: prerequisite checks, installer waits, single-instance lock, download retries and verification, bootstrapper result checking, provisioned-package detection, msiexec-based classic removal, signed-in user registration, RMM script variables, logging and exit codes. |
