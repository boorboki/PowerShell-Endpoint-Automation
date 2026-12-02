<#
.SYNOPSIS
    Removes factory-installed (OEM) Microsoft Office Click-to-Run products and all of their
    language packs, so a clean, standardized Office install can follow.

.DESCRIPTION
    New Windows devices often ship with Microsoft 365 / Office and OneNote preinstalled in
    several languages (e.g. "Microsoft 365 - en-us", "- es-es", "- fr-fr"...). This script
    removes all of them in one pass using the Office Deployment Tool (ODT):

        setup.exe /configure remove-all.xml     (<Remove All="TRUE" />)

    Safety check: if your organization's standard Office product (-CorporateProductId) is
    already installed, the script exits WITHOUT making changes. That makes it safe to run
    against devices that have already been deployed.

    Optional -RemoveStoreApps also removes the Microsoft Store "Office" / Microsoft 365 hub
    and OneNote for Windows 10 apps that some OEM images include.

.PARAMETER OdtPath
    Folder containing setup.exe from the Office Deployment Tool. Defaults to the script folder.

.PARAMETER CorporateProductId
    ProductReleaseId(s) of your standard Office install, as used in your ODT install XML
    (e.g. O365ProPlusRetail, O365BusinessRetail, ProPlus2024Volume).

.PARAMETER RemoveStoreApps
    Also remove the Store-based Office hub and OneNote for Windows 10 apps (all users + provisioned).

.PARAMETER LogPath
    Folder for the transcript log. Defaults to %ProgramData%\EndpointAutomation\Logs.

.EXAMPLE
    .\Remove-FactoryOffice.ps1 -WhatIf
    Shows what would be removed without changing anything.

.EXAMPLE
    .\Remove-FactoryOffice.ps1 -OdtPath C:\Temp\ODT -CorporateProductId O365BusinessRetail -RemoveStoreApps

.NOTES
    Run as SYSTEM or a local administrator. Exit code 0 = success / nothing to do, 1 = failure.
    See the README in this folder for deployment guidance. License: see LICENSE in the repo root.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$OdtPath = $PSScriptRoot,
    [string[]]$CorporateProductId = @('O365ProPlusRetail'),
    [switch]$RemoveStoreApps,
    [string]$LogPath = (Join-Path $env:ProgramData 'EndpointAutomation\Logs')
)

# --- Relaunch in 64-bit PowerShell if started as 32-bit (some RMM agents do this) -------------
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $ps64 = "$env:WINDIR\SysNative\WindowsPowerShell\v1.0\powershell.exe"
    $passArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [switch]) { if ($kv.Value) { $passArgs += "-$($kv.Key)" } }
        else { $passArgs += "-$($kv.Key)"; $passArgs += "`"$(@($kv.Value) -join ',')`"" }
    }
    & $ps64 @passArgs
    exit $LASTEXITCODE
}

New-Item -Path $LogPath -ItemType Directory -Force | Out-Null
Start-Transcript -Path (Join-Path $LogPath "Remove-FactoryOffice_$(Get-Date -Format yyyyMMdd_HHmmss).log") | Out-Null

$exitCode = 0
try {
    # --- Which Click-to-Run products are installed? -----------------------------------------
    $c2rKey   = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'
    $products = @()
    if (Test-Path $c2rKey) {
        $ids = (Get-ItemProperty -Path $c2rKey -ErrorAction SilentlyContinue).ProductReleaseIds
        if ($ids) { $products = $ids -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
    }

    if (-not $products) {
        Write-Output 'No Click-to-Run Office products found.'
    }
    elseif ($products | Where-Object { $CorporateProductId -contains $_ }) {
        Write-Output "Corporate product already installed ($($products -join ', ')). No changes made."
    }
    else {
        Write-Output "Factory Office products found: $($products -join ', ')"

        $setup = Join-Path $OdtPath 'setup.exe'
        if (-not (Test-Path $setup)) { throw "setup.exe not found in '$OdtPath'. Download the Office Deployment Tool first." }

        # Use the XML shipped next to the script if present; otherwise write it.
        $xmlPath = Join-Path $OdtPath 'remove-all.xml'
        if (-not (Test-Path $xmlPath)) {
            @'
<Configuration>
  <Remove All="TRUE" />
  <Display Level="None" AcceptEULA="TRUE" />
  <Property Name="FORCEAPPSHUTDOWN" Value="TRUE" />
</Configuration>
'@ | Set-Content -Path $xmlPath -Encoding UTF8
        }

        if ($PSCmdlet.ShouldProcess(($products -join ', '), 'Remove all Click-to-Run Office products')) {
            $proc = Start-Process -FilePath $setup -ArgumentList "/configure `"$xmlPath`"" `
                                  -WorkingDirectory $OdtPath -WindowStyle Hidden -Wait -PassThru
            Write-Output "ODT exit code: $($proc.ExitCode)"

            $after = (Get-ItemProperty -Path $c2rKey -ErrorAction SilentlyContinue).ProductReleaseIds
            if ($proc.ExitCode -ne 0 -or $after) {
                Write-Warning "Removal incomplete. Remaining: $after  (ODT logs: $env:TEMP and $env:WINDIR\Temp)"
                $exitCode = 1
            }
            else {
                Write-Output 'All Click-to-Run Office products removed.'
            }
        }
    }

    # --- Optional: Store versions shipped on some OEM images --------------------------------
    if ($RemoveStoreApps) {
        foreach ($name in 'Microsoft.MicrosoftOfficeHub', 'Microsoft.Office.OneNote') {
            if (-not $PSCmdlet.ShouldProcess($name, 'Remove Store app (all users + provisioned)')) { continue }
            Get-AppxPackage -AllUsers -Name $name -ErrorAction SilentlyContinue |
                Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue
            Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
                Where-Object DisplayName -eq $name |
                Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Out-Null
            Write-Output "Processed Store app: $name"
        }
    }
}
catch {
    Write-Error $_
    $exitCode = 1
}
finally {
    Stop-Transcript | Out-Null
}
exit $exitCode
