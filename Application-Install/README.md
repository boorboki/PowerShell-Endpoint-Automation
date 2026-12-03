# Application-Install

[← Back to main README](../README.md)

Silent install and update scripts for common business applications. They all work the same way:

- **Run unattended** as SYSTEM from an RMM, Intune, Group Policy or a scheduled task, or by hand from an elevated PowerShell prompt.
- **Download from the vendor's official source** and **verify the digital signature** before installing.
- **Skip devices that are already up to date**, so they're safe to run on a schedule.
- **Wait for other installs.** If another Windows Installer job is running, they wait for it instead of failing, and only one copy of a script runs at a time.
- **Return real exit codes** and **write logs** (default: `C:\ProgramData\RMM\Logs`).
- **Accept RMM script variables** as well as normal PowerShell parameters.

| Script | Installs | Details |
|---|---|---|
| [Install-BluebeamRevu](./Install-BluebeamRevu/README.md) | Bluebeam Revu 21 (subscription) | [Summary](#install-bluebeamrevu) |
| [Install-Chrome](./Install-Chrome/README.md) | Google Chrome Enterprise | [Summary](#install-chrome) |
| [Install-Egnyte](./Install-Egnyte/README.md) | Egnyte Desktop App (64-bit) | [Summary](#install-egnyte) |
| [Install-MSTeams](./Install-MSTeams/README.md) | New Microsoft Teams (all users) | [Summary](#install-msteams) |
| [Install-Zoom](./Install-Zoom/README.md) | Zoom Workplace | [Summary](#install-zoom) |
| [Install-ZoomPlugIn](./Install-ZoomPlugIn/README.md) | Zoom Outlook Plug-in (classic Outlook) | [Summary](#install-zoomplugin) |

---

# Install-BluebeamRevu

Installs or updates **Bluebeam Revu 21** (subscription) silently. Users sign in with their Bluebeam ID to apply their plan.

- **Protects perpetual licenses.** Stops if a perpetual-license version (below Revu 21) is installed, so it's never replaced with a subscription version.
- **Pins the major version.** Checks that the downloaded installer is the expected major version (21 by default), so a new major release isn't rolled out before you've tested it.
- **Doesn't interrupt users.** Waits for Revu to close (optional) or stops if it's open.
- **64-bit aware.** Relaunches in 64-bit PowerShell if the RMM started a 32-bit host.

**Requires:** Windows 10/11 64-bit, access to `bluebeam.com`, 5 GB free (adjustable).
**Key parameters:** `RequiredMajorVersion`, `WaitForAppMinutes`, `InstallTimeoutMinutes`, `ForceReinstall`, `InstallerUrl`.
**Exit codes:** `0` = installed or already current. Specific codes for each failure, e.g. `10` app still running, `11` perpetual version found, `20` download/signature failed, `23` unexpected major version.

[Full documentation →](./Install-BluebeamRevu/README.md)

# Install-Chrome

Installs **Google Chrome Enterprise** system-wide from Google's official MSI (64-bit or 32-bit to match the OS).

- **Skips if already installed.** Chrome updates itself, so devices with system-wide Chrome are left alone unless `-Force` is used.
- **Flags per-user installs.** Warns about per-user Chrome installs in user profiles without removing them.
- **Signature check.** Verifies the MSI is signed by **Google LLC**.
- **Confirms the result.** Checks that Chrome is actually present after the install.

**Requires:** Windows 10/11, access to `dl.google.com`, 1 GB free.
**Key parameters:** `Force`, `InstallerWaitMinutes`, `DownloadRetries`, `LogDirectory`.
**Exit codes:** `0` success, `3010` success with reboot required. Failure codes: `1` bad input, `2` not elevated, `3` download/signature, `4` timeout, `5` disk space, `6` not detected after install, `7` already running.

[Full documentation →](./Install-Chrome/README.md)

# Install-Egnyte

Installs or upgrades the **Egnyte Desktop App (64-bit)** from Egnyte's latest MSI.

- **Never restarts the device itself.** It suppresses the installer's restart and leaves a `REBOOT_REQUIRED.txt` marker until the device restarts.
- **Pre-configure the app.** MSI properties such as the drive domain and SSO can be passed in, e.g. `ED_DRIVE_DOMAIN=example ED_DRIVE_SSO=1`.
- **Point at a pinned build.** Can download from an internal share or a specific version instead of "latest".
- **Reboot-code choice.** The reboot exit code is configurable: `0` for RMMs that treat any non-zero code as failure, `3010` for Intune/MECM.

**Requires:** Windows 10/11 **64-bit**, access to `egnyte-cdn.egnyte.com`, about 2 GB free.
**Key parameters:** `DownloadUrl`, `MsiProperties`, `AbortOnPendingReboot`, `RebootExitCode`.
**Exit codes:** `0` installed, already current, or restart needed. `3010` restart needed (only if configured). `1` failed, with the reason in the output.

[Full documentation →](./Install-Egnyte/README.md)

# Install-MSTeams

**Provisions the new Microsoft Teams** for every user on the device with Microsoft's `teamsbootstrapper.exe`, and removes the classic Teams Machine-Wide Installer.

- **Every profile gets it.** Teams installs for existing users and for anyone who signs in for the first time later.
- **No sign-out needed.** Users who are already signed in get it registered right away.
- **Prerequisite checks.** Confirms the Windows build, disk space and that the AppX Deployment Service is available before changing anything.
- **Classic Teams is safe if the install fails.** It's only removed after the new Teams installs successfully.

**Requires:** Windows 10 build 19041+ or Windows 11, access to Microsoft's download servers.
**Key parameters:** `Force`, `SkipClassicRemoval`, `SkipUserRegistration`, `WaitTimeoutMinutes`.
**Exit codes:** `0` success. `1` install failed (classic left in place), `2` installed but classic removal failed, `3` prerequisite failed (nothing changed), `4` timed out waiting.

Third-party notices: [THIRDPARTYNOTICES.md](./Install-MSTeams/THIRDPARTYNOTICES.md)

[Full documentation →](./Install-MSTeams/README.md)

# Install-Zoom

Installs or updates **Zoom Workplace** machine-wide from Zoom's official MSI (x64 or x86 to match the OS).

- **Won't interrupt a meeting.** If a meeting seems to be in progress, it defers instead of closing the user's call, unless `-Force` is used.
- **Skips current devices.** Reads the MSI version and skips the install if the same or a newer version is already installed.
- **Flags per-user installs.** Warns about per-user Zoom installs in user profiles.

**Requires:** Windows 10/11, access to `zoom.us`.
**Key parameters:** `Force`, `MsiWaitMinutes`, `LogDirectory`.
**Exit codes:** `0` installed or current, `3010` reboot required. `2` deferred (meeting in progress) and `1618` (another install running) both mean retry later. `1` failure.

[Full documentation →](./Install-Zoom/README.md)

# Install-ZoomPlugIn

Installs or updates the **Zoom Outlook Plug-in** for all users from Zoom's latest MSI.

- **Classic Outlook only.** For new Outlook and Outlook on the web, deploy Zoom's web add-in from the Microsoft 365 admin center instead.
- **Matches Outlook's bitness.** Picks the installer to match Outlook, or Windows if Office isn't installed yet, so Office doesn't need to be installed first.
- **Skips current devices.** Version-based, checking both 32-bit and 64-bit registry views.

**Requires:** Windows 10/11, access to `zoom.us`.
**Key parameters:** `ForceReinstall`, `MsiWaitMinutes`, `DownloadRetries`, `LogPath`.
**Exit codes:** `0` installed or current, `3010` restart required, `1618` another install running (retry later), `1` failure.

[Full documentation →](./Install-ZoomPlugIn/README.md)

---

# License

MIT. See [LICENSE](../LICENSE.md).
