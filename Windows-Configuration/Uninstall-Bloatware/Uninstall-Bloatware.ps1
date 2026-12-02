# Requires -Version 5.1
# Requires -RunAsAdministrator

<#
.SYNOPSIS
    Removes preinstalled consumer apps from Windows 10/11 and turns off Cortana and News.

.DESCRIPTION
    Builds a removal plan from a built-in list of consumer apps (plus any extra package names you
    pass in), checks each one against a protected list, then removes what is present for every user
    profile along with its provisioned copy, so new profiles don't get it either.

    Apps that aren't installed are skipped quietly. Protected packages - daily-use tools, work apps
    and platform components - are never removed, even if requested by name or matched by a wildcard.

    Optionally sets machine policies that turn off Cortana, the News/Widgets feed and Microsoft
    consumer experiences.

    Supports -WhatIf. Safe to run repeatedly.

.PARAMETER Remove
    Additional package names to remove. Accepts an array or a single comma/semicolon/newline-separated
    string. Exact names are tried first; if nothing matches, a wildcard search is used and must resolve
    to exactly one package name.

.PARAMETER Keep
    Package names from the built-in list to leave installed on this run (exact names).

.PARAMETER NoDefaults
    Ignore the built-in list and only process names given in -Remove.

.PARAMETER NoPolicies
    Don't set the Cortana / News / consumer-experience policies.

.PARAMETER LogPath
    Log file location. Set to an empty string to turn off file logging.

.EXAMPLE
    .\Uninstall-Bloatware.ps1 -WhatIf
    Shows what would be removed and which policies would be set, without changing anything.

.EXAMPLE
    .\Uninstall-Bloatware.ps1 -Keep 'Microsoft.YourPhone','Microsoft.WindowsSoundRecorder'
    Runs the built-in list but leaves Phone Link and Sound Recorder installed.

.EXAMPLE
    .\Uninstall-Bloatware.ps1 -NoDefaults -Remove 'Microsoft.BingFinance'
    Removes only the named package.

.NOTES
    Environment variable overrides (for RMM tools that pass script variables as environment variables):
        appsToRemove     -> added to -Remove
        appsToKeep       -> added to -Keep
        skipDefaultList  -> 'true' sets -NoDefaults
        skipPolicies     -> 'true' sets -NoPolicies
        dryRun           -> 'true' behaves like -WhatIf

    Exit codes: 0 = success (including nothing to do), 1 = bad input (nothing changed) or a step failed.

    Version: 1.0

.LINK
    https://github.com/boorboki/PowerShell-Endpoint-Automation/tree/main/Windows-Configuration/Uninstall-Bloatware
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]]$Remove = @(),
    [string[]]$Keep = @(),
    [switch]$NoDefaults,
    [switch]$NoPolicies,
    [string]$LogPath = (Join-Path $env:ProgramData 'EndpointAutomation\Logs\Uninstall-Bloatware.log')
)

#region ---------- Configuration ----------

# Built-in removal list: package name = friendly name.
# Processed in this order, so Xbox apps come before the Xbox components they depend on.
$DefaultRemovals = [ordered]@{
    # Cortana, News and Bing
    'Microsoft.549981C3F5F10'                = 'Cortana'
    'Microsoft.BingNews'                     = 'News'
    'Microsoft.BingWeather'                  = 'Weather'
    'Microsoft.BingSearch'                   = 'Bing Search'

    # Microsoft consumer apps
    'Microsoft.SkypeApp'                     = 'Skype'
    'MicrosoftCorporationII.MicrosoftFamily' = 'Microsoft Family'
    'Microsoft.ZuneVideo'                    = 'Movies & TV'
    'Microsoft.MicrosoftSolitaireCollection' = 'Solitaire Collection'
    'Microsoft.WindowsFeedbackHub'           = 'Feedback Hub'
    'Clipchamp.Clipchamp'                    = 'Clipchamp'
    'Microsoft.Getstarted'                   = 'Tips'
    'Microsoft.People'                       = 'People'
    'Microsoft.WindowsMaps'                  = 'Maps'
    'microsoft.windowscommunicationsapps'    = 'Mail and Calendar (retired)'
    'MicrosoftTeams'                         = 'Teams (personal)'
    'Microsoft.MixedReality.Portal'          = 'Mixed Reality Portal'
    'Microsoft.Microsoft3DViewer'            = '3D Viewer'
    'Microsoft.MSPaint'                      = 'Paint 3D'
    'Microsoft.Print3D'                      = 'Print 3D'
    'Microsoft.OneConnect'                   = 'Mobile Plans'
    'Microsoft.Messaging'                    = 'Messaging'
    'Microsoft.Wallet'                       = 'Wallet'
    'Microsoft.Windows.DevHome'              = 'Dev Home (retired)'

    # Optional for some users - pass with -Keep to leave installed
    'Microsoft.WindowsSoundRecorder'         = 'Sound Recorder'
    'Microsoft.YourPhone'                    = 'Phone Link'
    'Microsoft.PowerAutomateDesktop'         = 'Power Automate Desktop'

    # Xbox
    'Microsoft.GamingApp'                    = 'Xbox'
    'Microsoft.XboxApp'                      = 'Xbox Console Companion'
    'Microsoft.XboxGamingOverlay'            = 'Xbox Game Bar'
    'Microsoft.XboxGameOverlay'              = 'Xbox Game Bar plugin'
    'Microsoft.XboxSpeechToTextOverlay'      = 'Xbox speech-to-text overlay'
    'Microsoft.XboxIdentityProvider'         = 'Xbox Identity Provider'
    'Microsoft.Xbox.TCUI'                    = 'Xbox Live UI'

    # Third-party apps promoted in the Start menu or preloaded by OEMs
    'Amazon.com.Amazon'                      = 'Amazon'
    'AmazonVideo.PrimeVideo'                 = 'Prime Video'
    'Disney.37853FC22B2CE'                   = 'Disney+'
    'DropboxInc.Dropbox'                     = 'Dropbox promotion'
    'Facebook.Facebook'                      = 'Facebook'
    'Facebook.InstagramBeta'                 = 'Instagram'
    'king.com.BubbleWitch3Saga'              = 'Bubble Witch 3 Saga'
    'king.com.CandyCrushSaga'                = 'Candy Crush Saga'
    'king.com.CandyCrushSodaSaga'            = 'Candy Crush Soda Saga'
    '5A894077.McAfeeSecurity'                = 'McAfee (Store app)'
    '4DF9E0F8.Netflix'                       = 'Netflix'
    'SpotifyAB.SpotifyMusic'                 = 'Spotify'
    'BytedancePte.Ltd.TikTok'                = 'TikTok'
    '5319275A.WhatsAppDesktop'               = 'WhatsApp'
}

# Never removed. Wildcards allowed. Takes priority over everything else.
$ProtectedPatterns = @(
    # Everyday tools
    'Microsoft.WindowsCalculator'            # Calculator
    'Microsoft.ScreenSketch'                 # Snipping Tool
    'Microsoft.WindowsCamera'                # Camera
    'Microsoft.WindowsAlarms'                # Clock
    'Microsoft.Copilot'                      # Copilot
    'Microsoft.Windows.Ai.Copilot.Provider'
    'Microsoft.ZuneMusic'                    # Media Player (Windows 11 reuses the Groove package name)
    'Microsoft.Todos'                        # To Do
    'Microsoft.WindowsNotepad'               # Notepad
    'Microsoft.Windows.Photos'               # Photos
    'Microsoft.MicrosoftStickyNotes'         # Sticky Notes
    'Microsoft.WindowsTerminal'              # Terminal
    'Microsoft.Paint'                        # Paint

    # Work and support apps
    'MSTeams'                                # Teams (work or school)
    'Microsoft.OutlookForWindows'            # Outlook (new)
    'Microsoft.MicrosoftOfficeHub'           # Microsoft 365 Copilot app
    'Microsoft.CompanyPortal'                # Intune Company Portal
    'MicrosoftCorporationII.QuickAssist'     # Quick Assist
    'Microsoft.GetHelp'                      # Get Help (hosts Windows troubleshooters)

    # Platform components
    'Microsoft.WindowsStore'
    'Microsoft.StorePurchaseApp'
    'Microsoft.DesktopAppInstaller'          # winget
    'Microsoft.SecHealthUI'                  # Windows Security
    'Microsoft.MicrosoftEdge*'
    'MicrosoftWindows.Client.WebExperience'  # Widgets host - turned off by policy instead
    'Microsoft.*Extension*'                  # Image/video codecs used by Photos and Media Player
    'Microsoft.UI.Xaml*'
    'Microsoft.VCLibs*'
    'Microsoft.NET.*'
    'Microsoft.WindowsAppRuntime*'
    'Microsoft.Services.Store.Engagement'
)

# Machine policies applied unless -NoPolicies.
$Policies = @(
    @{ Label = 'Turn off Cortana'
       Path  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'; Name = 'AllowCortana'; Value = 0 }
    @{ Label = 'Turn off News and Interests (Windows 10 taskbar)'
       Path  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds'; Name = 'EnableFeeds'; Value = 0 }
    @{ Label = 'Turn off Widgets and News (Windows 11)'
       Path  = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'; Name = 'AllowNewsAndInterests'; Value = 0 }
    @{ Label = 'Turn off Microsoft consumer experiences (Enterprise/Education only)'
       Path  = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'; Name = 'DisableWindowsConsumerFeatures'; Value = 1 }
)

#endregion

#region ---------- Helpers ----------

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('Info', 'Warn', 'Error')][string]$Level = 'Info'
    )
    # Console (RMM activity log): plain "[Level] message". Log file: same line with a timestamp.
    $Line = '[{0}] {1}' -f $Level, $Message
    Write-Host $Line
    if ($script:LogPath) {
        $Stamped = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Line
        try { Add-Content -Path $script:LogPath -Value $Stamped -WhatIf:$false -ErrorAction Stop }
        catch { $script:LogPath = $null }   # Stop trying if the log can't be written.
    }
}

# Returns an environment variable's value, or $null when it's unset, blank or the literal 'null'.
function Get-EnvSetting([string]$Name) {
    $Value = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($Value) -or $Value.Trim() -eq 'null') { return $null }
    $Value.Trim()
}

# Flattens arrays and delimited strings into a clean list of names.
function ConvertTo-NameList([string[]]$InputValue) {
    @($InputValue |
        ForEach-Object { $_ -split '[,;\r\n]+' } |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ })
}

# Package names: 3-50 characters of letters, digits, '.' and '-'; must start and end with a letter
# or digit; separators can't be adjacent.
function Test-PackageName([string]$Name) {
    $Name -match '^[A-Za-z0-9](?:[A-Za-z0-9]|[.-](?=[A-Za-z0-9])){2,49}$'
}

# Returns $true when a change should go ahead; in preview mode logs what would happen instead.
function Test-ShouldChange([string]$Target, [string]$Action) {
    if ($script:Preview) {
        Write-Log "[Preview] Would ${Action}: $Target"
        return $false
    }
    $true
}

function Test-Protected([string]$Name) {
    foreach ($Pattern in $ProtectedPatterns) {
        if ($Name -like $Pattern) { return $true }
    }
    $false
}

#endregion

#region ---------- Setup ----------

$FailureCount = 0

if ($LogPath) {
    try { New-Item -ItemType Directory -Path (Split-Path $LogPath) -Force -WhatIf:$false -ErrorAction Stop | Out-Null }
    catch { $LogPath = $null }
}

# RMM overrides
if ($Value = Get-EnvSetting 'appsToRemove') { $Remove += $Value }
if ($Value = Get-EnvSetting 'appsToKeep') { $Keep += $Value }
if ((Get-EnvSetting 'skipDefaultList') -eq 'true') { $NoDefaults = $true }
if ((Get-EnvSetting 'skipPolicies') -eq 'true') { $NoPolicies = $true }

# Preview mode: -WhatIf on the command line, or dryRun from the RMM.
$Preview = [bool]$WhatIfPreference -or ((Get-EnvSetting 'dryRun') -eq 'true')

Write-Log "Starting on $env:COMPUTERNAME$(if ($Preview) { ' (preview only - no changes)' })"

$RemoveNames = ConvertTo-NameList $Remove
$KeepNames = ConvertTo-NameList $Keep

# Validate every input before changing anything. If anything is wrong, list it all and stop.
$InputErrors = New-Object System.Collections.Generic.List[string]
foreach ($Name in $RemoveNames) {
    if (-not (Test-PackageName $Name)) { $InputErrors.Add("Apps to remove: '$Name' is not a valid package name.") }
}
foreach ($Name in $KeepNames) {
    if (-not (Test-PackageName $Name)) { $InputErrors.Add("Apps to keep: '$Name' is not a valid package name.") }
}
if ($NoDefaults -and $RemoveNames.Count -eq 0) {
    $InputErrors.Add('Nothing to process: the default list is skipped and no apps to remove were given.')
}

if ($InputErrors.Count -gt 0) {
    foreach ($Message in $InputErrors) { Write-Log $Message 'Error' }
    Write-Log "Package names are 3-50 characters of letters, digits, '.' and '-', start and end with a letter or digit, and have no adjacent '.' or '-'. No changes were made." 'Error'
    exit 1
}

# Build the request list.
$Requests = New-Object System.Collections.Generic.List[object]

if (-not $NoDefaults) {
    foreach ($Name in $DefaultRemovals.Keys) {
        $Requests.Add([pscustomobject]@{ Name = $Name; Label = $DefaultRemovals[$Name]; AllowWildcard = $false })
    }
}

foreach ($Name in $RemoveNames) {
    if ($Requests.Name -notcontains $Name) {
        $Requests.Add([pscustomobject]@{ Name = $Name; Label = $Name; AllowWildcard = $true })
    }
}

#endregion

#region ---------- Remove apps ----------

Write-Log 'Reading installed and provisioned packages...'
$InstalledAll = @(Get-AppxPackage -AllUsers)
$ProvisionedAll = @(Get-AppxProvisionedPackage -Online)

$Results = New-Object System.Collections.Generic.List[object]

foreach ($Request in $Requests) {
    $Installed = @($InstalledAll | Where-Object { $_.Name -eq $Request.Name })
    $Provisioned = @($ProvisionedAll | Where-Object { $_.DisplayName -eq $Request.Name })

    if ($Request.AllowWildcard -and -not $Installed -and -not $Provisioned) {
        $Installed = @($InstalledAll | Where-Object { $_.Name -like "*$($Request.Name)*" })
        $Provisioned = @($ProvisionedAll | Where-Object { $_.DisplayName -like "*$($Request.Name)*" })
    }

    $Names = @(@($Installed | ForEach-Object { $_.Name }) + @($Provisioned | ForEach-Object { $_.DisplayName }) | Sort-Object -Unique)
    $Package = if ($Names.Count -eq 1) { $Names[0] } else { $Request.Name }

    $Outcome =
        if ($Names.Count -eq 0) { 'Not present' }
        elseif ($Names.Count -gt 1) { 'Ambiguous' }
        elseif (Test-Protected $Package) { 'Protected' }
        elseif ($KeepNames -contains $Package) { 'Kept' }
        elseif ($Installed | Where-Object { $_.NonRemovable }) { 'System package' }
        else { 'Remove' }

    switch ($Outcome) {
        'Ambiguous' {
            Write-Log "'$($Request.Name)' matches several packages: $($Names -join ', '). Use the exact name." 'Error'
            $FailureCount++
        }
        'Protected' { Write-Log "$Package is protected and was skipped." 'Warn' }
    }

    if ($Outcome -eq 'Remove') {
        if (-not (Test-ShouldChange "$($Request.Label) ($Package)" 'remove for all users')) {
            $Outcome = 'Would remove'
        }
        else {
            try {
                # Provisioned copy first, so the app isn't staged again for new profiles.
                foreach ($Item in $Provisioned) {
                    Remove-AppxProvisionedPackage -Online -AllUsers -PackageName $Item.PackageName -ErrorAction Stop | Out-Null
                }
                foreach ($Item in ($Installed | Sort-Object PackageFullName -Unique)) {
                    Remove-AppxPackage -Package $Item.PackageFullName -AllUsers -ErrorAction Stop
                }
                Write-Log "Removed $($Request.Label) ($Package)."
                $Outcome = 'Removed'
            }
            catch {
                Write-Log "Could not remove $($Request.Label) ($Package): $($_.Exception.Message)" 'Error'
                $Outcome = 'Failed'
                $FailureCount++
            }
        }
    }

    $Results.Add([pscustomobject]@{ Package = $Package; Label = $Request.Label; Outcome = $Outcome })
}

#endregion

#region ---------- Policies ----------

if (-not $NoPolicies) {
    foreach ($Policy in $Policies) {
        if (-not (Test-ShouldChange $Policy.Label 'set policy')) { continue }
        try {
            if (-not (Test-Path $Policy.Path)) { New-Item -Path $Policy.Path -Force -ErrorAction Stop | Out-Null }
            New-ItemProperty -Path $Policy.Path -Name $Policy.Name -Value $Policy.Value -PropertyType DWord -Force -ErrorAction Stop | Out-Null
            Write-Log "Policy set: $($Policy.Label)."
        }
        catch {
            Write-Log "Could not set policy '$($Policy.Label)': $($_.Exception.Message)" 'Error'
            $FailureCount++
        }
    }
}

#endregion

#region ---------- Summary ----------

Write-Log '---------- Summary ----------'
# Most important outcomes first; anything unexpected sorts to the end.
$OutcomeOrder = @('Removed', 'Would remove', 'Failed', 'Ambiguous', 'Protected', 'Kept', 'System package', 'Not present')
$Groups = $Results | Group-Object Outcome |
    Sort-Object { $Index = $OutcomeOrder.IndexOf($_.Name); if ($Index -lt 0) { 99 } else { $Index } }
foreach ($Group in $Groups) {
    Write-Log ('{0} ({1}): {2}' -f $Group.Name, $Group.Count, (($Group.Group | ForEach-Object { $_.Label }) -join ', '))
}

if ($FailureCount -gt 0) {
    Write-Log "Finished with $FailureCount error(s)." 'Error'
    exit 1
}

Write-Log 'Finished successfully.'
exit 0

#endregion
