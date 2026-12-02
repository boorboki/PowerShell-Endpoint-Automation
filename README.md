# PowerShell Endpoint Automation

PowerShell scripts for deploying applications and configuring Windows endpoints. Each script runs unattended from an RMM, Intune, Group Policy or a scheduled task, and also works when run by hand from an elevated PowerShell prompt.

# Scripts

# [Application-Install](./Application-Install/README.md)
Silent installs for common business applications.

| Script | Description |
|---|---|
| [Install-Chrome](./Application-Install/README.md#install-chrome) | Google Chrome (Enterprise) |
| [Install-BluebeamRevu](./Application-Install/README.md#install-bluebeamrevu) | Bluebeam Revu |
| [Install-Zoom](./Application-Install/README.md#install-zoom) | Zoom Workplace |
| [Install-ZoomOutlookPlugin](./Application-Install/README.md#install-zoomoutlookplugin) | Zoom plugin for Microsoft Outlook |
| [Install-Egnyte](./Application-Install/README.md#install-egnyte) | Egnyte Desktop App |
| [Install-Teams](./Application-Install/README.md#install-teams) | Microsoft Teams |

# [Windows-Configuration](./Windows-Configuration/README.md)
Windows settings and cleanup.

| Script | Description |
|---|---|
| [Set-PowerSettings](./Windows-Configuration/README.md#set-powersettings) | Power and sleep settings with separate On battery / Plugged in values |
| [Remove-LanguagePacks](./Windows-Configuration/README.md#remove-languagepacks) | Removes unneeded Windows language packs |
| [Remove-Bloatware](./Windows-Configuration/README.md#remove-bloatware) | Removes preinstalled consumer apps |

# Requirements

- Windows 10 or 11
- Windows PowerShell 5.1
- Run as Administrator or SYSTEM

# Before you deploy

These scripts install software and change system settings. Review the configuration section at the top of each script, replace any placeholder values (such as `example.com`), and test on a small group of devices before rolling out widely.

# License

[MIT](./LICENSE). Use, modify and share freely. Provided as-is, with no warranty.
