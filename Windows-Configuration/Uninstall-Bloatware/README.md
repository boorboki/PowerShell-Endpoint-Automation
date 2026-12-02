# Uninstall-Bloatware

Removes preinstalled consumer apps from Windows 10 and 11, and turns off Cortana and the News/Widgets feed. It leaves alone the apps people actually use for work.

- Removes each app for **every user profile** and removes its **provisioned copy**, so new profiles don't get it either.
- Skips apps that aren't installed, so one script works across mixed hardware and Windows versions.
- A **protected list** keeps core tools and platform components safe, even if one is requested by name.
- Supports `-WhatIf` (or the `dryRun` RMM variable) to preview changes, and writes a log file.
- Safe to re-run. Windows feature updates sometimes bring apps back, so it works well as a monthly scheduled job.

[Back to all scripts](../../README.md)

# Requirements

- Windows 10 1809+ or Windows 11
- Windows PowerShell 5.1
- Administrator rights or SYSTEM. Running it from an RMM agent covers this.

# What gets removed

| Category | Apps |
|---|---|
| Cortana, News, Bing | Cortana, News, Weather, Bing Search |
| Microsoft consumer apps | Skype, Family, Movies & TV, Solitaire Collection, Feedback Hub, Clipchamp, Tips, People, Maps, Mail and Calendar, Teams (personal), Mixed Reality Portal, 3D Viewer, Paint 3D, Dev Home, and older Windows 10 extras (Print 3D, Mobile Plans, Messaging, Wallet) |
| Optional for some users | Sound Recorder, Phone Link, Power Automate Desktop |
| Xbox | Xbox app, Console Companion, Game Bar, Identity Provider, Xbox Live components |
| Promoted third-party apps | Amazon, Prime Video, Disney+, Dropbox promotion, Facebook, Instagram, Candy Crush and other King games, McAfee Store app, Netflix, Spotify, TikTok, WhatsApp |

The script lists the exact package names in `$DefaultRemovals`.

# What is never removed

Calculator, Snipping Tool, Camera, Clock, Copilot, Media Player, To Do, Notepad, Photos, Sticky Notes, Terminal and Paint.

Some other apps are protected too, because removing them breaks things or gets in the way of IT support: Microsoft Store, winget, Windows Security, Edge, image and video codecs, Teams (work or school), Outlook (new), the Microsoft 365 Copilot app, Company Portal, Quick Assist and Get Help.

OneDrive is a desktop app rather than a Store app, so this script doesn't touch it.

> **Media Player note:** on Windows 11, Media Player uses the old Groove Music package name, `Microsoft.ZuneMusic`. Debloat lists that remove "Groove" take Media Player with it, so this script protects that package.

# Policies

Unless you pass `-NoPolicies`, the script sets these machine policies:

| Policy | Registry value |
|---|---|
| Turn off Cortana | `HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Search\AllowCortana = 0` |
| Turn off News and Interests (Windows 10) | `HKLM\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds\EnableFeeds = 0` |
| Turn off Widgets and News (Windows 11) | `HKLM\SOFTWARE\Policies\Microsoft\Dsh\AllowNewsAndInterests = 0` |
| Turn off Microsoft consumer experiences | `HKLM\SOFTWARE\Policies\Microsoft\Windows\CloudContent\DisableWindowsConsumerFeatures = 1` |

Windows only honors the consumer-experiences policy on Enterprise and Education editions. On other editions it has no effect and does no harm. The taskbar changes usually show up after the user signs out and back in.

# Parameters

| Parameter | Type | Description |
|---|---|---|
| `-Remove` | String[] | Extra package names to remove, on top of the built-in list. Accepts an array or a comma/semicolon/newline-separated string. Exact names are matched first. If nothing matches exactly, a wildcard search runs, and it must resolve to exactly one package. |
| `-Keep` | String[] | Package names from the built-in list to leave installed on this run (exact names). |
| `-NoDefaults` | Switch | Ignore the built-in list and process only `-Remove`. |
| `-NoPolicies` | Switch | Skip the policy changes. |
| `-LogPath` | String | Log file location. Default: `%ProgramData%\EndpointAutomation\Logs\Uninstall-Bloatware.log`. Pass `''` to turn file logging off. |
| `-WhatIf` | Switch | Preview what would be removed and set, without changing anything. |

# Usage

```powershell
# Preview without changing anything
.\Uninstall-Bloatware.ps1 -WhatIf

# Default run
.\Uninstall-Bloatware.ps1

# Keep a couple of the optional apps
.\Uninstall-Bloatware.ps1 -Keep 'Microsoft.YourPhone','Microsoft.WindowsSoundRecorder'

# Remove an extra package as well
.\Uninstall-Bloatware.ps1 -Remove 'Microsoft.BingFinance'

# Remove only specific packages, skip the built-in list and policies
.\Uninstall-Bloatware.ps1 -NoDefaults -NoPolicies -Remove 'Microsoft.BingFinance'
```

To list the package names on a machine:

```powershell
Get-AppxPackage -AllUsers | Select-Object -ExpandProperty Name | Sort-Object -Unique
```

# RMM setup

The script reads these environment variables, which is how NinjaOne and many other RMM tools pass script variables. Create the variables in your RMM with these names, and they override the matching parameters:

| Variable | Field type | Effect |
|---|---|---|
| `appsToRemove` | Text (multiline works) | Extra package names, comma- or newline-separated |
| `appsToKeep` | Text | Package names from the built-in list to leave installed |
| `skipDefaultList` | Checkbox | `true` processes only `appsToRemove` |
| `skipPolicies` | Checkbox | `true` skips the policy changes |
| `dryRun` | Checkbox | `true` previews only, the same as `-WhatIf` |

Unset values, blank values and the literal string `null` are all treated as not provided.

In NinjaOne, the environment variable name is the camelCase form of the script variable's name. For example, a script variable named **Apps To Remove** arrives as `appsToRemove`.

# Example output

From a test run on a Windows 11 laptop:

```
2026-12-02 14:06:45 [INFO] Starting on DESKTOP-EXAMPLE
2026-12-02 14:06:45 [INFO] Reading installed and provisioned packages...
2026-12-02 14:06:48 [INFO] Removed Cortana (Microsoft.549981C3F5F10).
2026-12-02 14:06:49 [INFO] Removed News (Microsoft.BingNews).
2026-12-02 14:06:58 [INFO] Removed Clipchamp (Clipchamp.Clipchamp).
...
2026-12-02 14:07:15 [INFO] Policy set: Turn off Cortana.
2026-12-02 14:07:15 [INFO] Policy set: Turn off Widgets and News (Windows 11).
...
2026-12-02 14:07:15 [INFO] ---------- Summary ----------
2026-12-02 14:07:15 [INFO] Not present (26): Bing Search, Skype, Microsoft Family, Teams (personal), ...
2026-12-02 14:07:15 [INFO] Removed (21): Cortana, News, Weather, Movies & TV, Solitaire Collection, ...
2026-12-02 14:07:15 [INFO] Finished successfully.
```

The log file has the same lines. Summary groups are listed alphabetically.

# Exit codes

| Code | Meaning |
|---|---|
| `0` | Success, including runs where there was nothing to remove |
| `1` | Something needs a look: a removal or policy change failed, a name in `-Remove` matched more than one package, or a name in `-Remove` wasn't a valid package name. An invalid name is skipped with a warning and the rest of the run still goes ahead. Check the summary at the end of the output. |

# Customizing

- **Change what's removed by default:** edit `$DefaultRemovals`. Entries are processed top to bottom, so keep each Xbox app above the Xbox components it depends on.
- **Protect something:** add its name or a wildcard pattern to `$ProtectedPatterns`. The protected list takes priority over everything else.
- **Leave an app on certain machines only:** use `-Keep` or `appsToKeep` instead of editing the script.

# Notes

- Removing Xbox Game Bar also removes the Win+G screen recorder. Snipping Tool can record the screen as an alternative.
- This script only removes Store apps (Appx/MSIX). Desktop programs installed by OEMs, such as full antivirus suites or vendor utilities, need their own uninstallers.
- Test with `-WhatIf` on a few machines before deploying widely.

# Changelog

| Version | Notes |
|---|---|
| 1.0 | Initial release. |
