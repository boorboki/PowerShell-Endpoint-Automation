# Remove-FactoryOffice

Removes the **factory-installed (OEM) Microsoft Office / Microsoft 365 and OneNote Click-to-Run products, including every language pack**, so you can follow up with a clean, standardized Office install from your own Office Deployment Tool (ODT) configuration.

New devices often ship with entries like these in *Apps & features*:

```
Microsoft 365 - en-us      Microsoft OneNote - en-us
Microsoft 365 - es-es      Microsoft OneNote - es-es
Microsoft 365 - fr-fr      Microsoft OneNote - fr-fr
...
```

You could uninstall them one language at a time, but removing every language of a product removes the product anyway. This script uses the ODT's `<Remove All="TRUE" />` to clear them all in **one pass**.

# Files

| File | Purpose |
|---|---|
| `Remove-FactoryOffice.ps1` | Main script: safety check, removal, verification, logging |
| `remove-all.xml` | ODT configuration that removes all Click-to-Run Office products (the script writes this file itself if it is missing) |

# Requirements

- Windows 10 / 11
- Windows PowerShell 5.1, running as **SYSTEM or a local administrator**
- [Office Deployment Tool](https://www.microsoft.com/en-us/download/details.aspx?id=49117) (`setup.exe`) in the same folder as the script, or in the folder given by `-OdtPath`

# How it works

1. Reads the installed Click-to-Run products from
   `HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration` → `ProductReleaseIds`.
2. **Safety check:** if your standard product (`-CorporateProductId`) is already installed, it exits **without changing anything**. That makes it safe to target devices that are already deployed.
3. Otherwise it runs `setup.exe /configure remove-all.xml`.
4. Checks that nothing is left and returns an exit code your RMM can use.
5. Optionally (`-RemoveStoreApps`) removes the Store-based Office hub and OneNote for Windows 10 apps that some OEM images include.

# Parameters

| Parameter | Default | Description |
|---|---|---|
| `-OdtPath` | Script folder | Folder containing ODT `setup.exe` |
| `-CorporateProductId` | `O365ProPlusRetail` | Product ID(s) from **your** ODT install XML, e.g. `O365BusinessRetail`, `ProPlus2024Volume` |
| `-RemoveStoreApps` | Off | Also remove `Microsoft.MicrosoftOfficeHub` and `Microsoft.Office.OneNote` (all users + provisioned) |
| `-LogPath` | `%ProgramData%\EndpointAutomation\Logs` | Transcript log location |
| `-WhatIf` | | Show what would happen without making changes |

> **Important:** Set `-CorporateProductId` to match the `<Product ID="...">` in your install XML. If it doesn't match, the safety check won't recognize your standard install and the script **will remove it**.

# Usage

```powershell
# Preview only
.\Remove-FactoryOffice.ps1 -WhatIf

# Remove factory Office, then install your standard build
.\Remove-FactoryOffice.ps1 -CorporateProductId O365ProPlusRetail
.\setup.exe /configure .\your-install.xml

# Include Store apps and use a custom ODT folder
.\Remove-FactoryOffice.ps1 -OdtPath C:\Temp\ODT -RemoveStoreApps
```

# Deploying with an RMM / Intune / GPO

- Run it as **SYSTEM**. If your agent starts PowerShell as 32-bit, the script restarts itself in 64-bit PowerShell automatically.
- Run it **before** your Office install task, and only start the install if this script exits with `0`.
- Exit codes: `0` = success or nothing to do, `1` = failure (check the log).

# Logs

- Script transcript: `%ProgramData%\EndpointAutomation\Logs\Remove-FactoryOffice_<timestamp>.log`
- ODT logs: `%TEMP%` and `%WINDIR%\Temp` (files named `<COMPUTERNAME>-<timestamp>.log`)

# Troubleshooting

| Symptom | Fix |
|---|---|
| `setup.exe not found` | Put the ODT `setup.exe` next to the script, or pass `-OdtPath` |
| Exit code 1, products still listed | Check the ODT logs. Close any Office apps that are hung, or reboot and run it again |
| Install is too broken for the ODT to remove | Use Microsoft's Support and Recovery Assistant (SaRA) command-line Office uninstall |
| "Corporate product already installed" on a factory device | Your `-CorporateProductId` matches the OEM product ID. Use a different product or channel ID for your standard build |

# Disclaimer

Provided as-is, without warranty. Test on a non-production device before broad deployment.
