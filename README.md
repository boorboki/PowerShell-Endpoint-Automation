# PowerShell Endpoint Automation

PowerShell scripts for deploying applications and configuring Windows endpoints. Each script runs unattended as SYSTEM from an RMM, Intune, Group Policy or a scheduled task, and also works when run by hand from an elevated PowerShell prompt.

# Scripts

# [Application-Install](./Application-Install/README.md)

Silent installs and updates for common business applications. Each installer downloads from the vendor's official source, verifies the digital signature, and skips devices that are already up to date.

| Script | Description |
|---|---|
| [Install-BluebeamRevu](./Application-Install/Install-BluebeamRevu/README.md) | Installs or updates Bluebeam Revu 21 (subscription). Won't replace a perpetual-license version |
| [Install-Chrome](./Application-Install/Install-Chrome/README.md) | Installs Google Chrome Enterprise system-wide |
| [Install-Egnyte](./Application-Install/Install-Egnyte/README.md) | Installs or upgrades the Egnyte Desktop App (64-bit) |
| [Install-MSTeams](./Application-Install/Install-MSTeams/README.md) | Provisions the new Microsoft Teams for all users and removes classic Teams |
| [Install-Zoom](./Application-Install/Install-Zoom/README.md) | Installs or updates Zoom Workplace machine-wide. Won't interrupt a meeting in progress |
| [Install-ZoomPlugIn](./Application-Install/Install-ZoomPlugIn/README.md) | Installs or updates the Zoom Outlook Plug-in for classic Outlook |

# [Windows-Configuration](./Windows-Configuration/README.md)

Windows settings and cleanup, including clearing out software that ships preinstalled on new devices.

| Script | Description |
|---|---|
| [Set-PowerSettings](./Windows-Configuration/Set-PowerSettings/README.md) | Sets power and sleep settings with separate On battery / Plugged in values |
| [Remove-FactoryOffice](./Windows-Configuration/Remove-FactoryOffice/README.md) | Removes factory-installed (OEM) Microsoft 365 / Office and OneNote, including every language pack, in one pass, ahead of a clean Office install |
| [Uninstall-Bloatware](./Windows-Configuration/Uninstall-Bloatware/README.md) | Removes preinstalled consumer apps for all users and turns off Cortana and News/Widgets |

# Repository layout

```
PowerShell-Endpoint-Automation/
├── README.md
├── LICENSE.md
├── Application-Install/
│   ├── README.md
│   └── <Script-Name>/
│       ├── <Script-Name>.ps1
│       └── README.md
└── Windows-Configuration/
    ├── README.md
    └── <Script-Name>/
        ├── <Script-Name>.ps1
        └── README.md
```

Each script has its own folder and README covering what it does, its parameters or settings, RMM setup, exit codes and logging.

# Requirements

- Windows 10 or 11
- Windows PowerShell 5.1
- Run as Administrator or SYSTEM

Some scripts have additional requirements (for example, 64-bit Windows or a minimum Windows build). See each script's README.

# Common behavior

The scripts follow the same patterns, so they behave predictably in an RMM:

- **Input is validated first.** If anything is invalid, every problem is listed and nothing is changed.
- **Safe to re-run.** Devices that are already configured or up to date are skipped, so scripts can run on a schedule.
- **Real exit codes.** Failures are reported as failures, so RMM success and failure reporting is accurate.
- **No organization-specific values.** Nothing in the scripts is tied to a particular company or tenant.

# Before you deploy

These scripts install software and change system settings. Read each script's README, review its settings or parameters, and test on a small group of devices before rolling out widely.

# License

[MIT](./LICENSE.md). Use, modify and share freely. Provided as-is, with no warranty.

Third-party components are noted where they apply (for example, [Install-MSTeams third-party notices](./Application-Install/Install-MSTeams/THIRDPARTYNOTICES.md)).
