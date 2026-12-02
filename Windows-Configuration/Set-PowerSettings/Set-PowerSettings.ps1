<#
.SYNOPSIS
    Sets Windows power and sleep settings, with separate On battery and Plugged in values.

.DESCRIPTION
    Edit the SETTINGS section below, then run the script as Administrator or SYSTEM
    (RMM tool, Intune, GPO startup script, scheduled task, or by hand).

    - A setting left as "" is not changed on the device.
    - Settings a device can't use are skipped and reported, not treated as errors:
      lid action on desktops, battery settings and On battery values on devices without
      a battery, and options the hardware doesn't expose.
    - Every value is checked before anything is changed. One bad value = nothing changes.
    - Each change is read back from Windows to confirm it took effect.

    Exit codes: 0 = success, 1 = invalid setting value or a setting failed to apply.

.LINK
    https://learn.microsoft.com/en-us/windows/win32/power/power-policy-settings

.NOTES
    Requires Windows PowerShell 5.1 (Windows 10 / 11). Changes apply to the active power plan.
#>

# =====================================================================================
#  SETTINGS  -  edit these values. Leave a value as "" to keep the device's current setting.
#
#  Timeouts: minutes ("15"), "15 Minutes", "1 Hour", "2 Hours", or "Never"
#  Actions:  "Do nothing", "Sleep", "Hibernate", "Shut down", or "Turn off the display"
#            (each line notes which of these Windows allows for it)
# =====================================================================================

# --- Control Panel > Power Options > "Change plan settings" ---
#                            On battery                       Plugged in
$ScreenTimeoutOnBattery    = "";            $ScreenTimeoutPluggedIn    = ""             # Turn off the display
$SleepTimeoutOnBattery     = "";            $SleepTimeoutPluggedIn     = ""             # Put the computer to sleep

# --- Control Panel > Power Options > "Choose what the power buttons do" ---
$PowerButtonOnBattery      = "";            $PowerButtonPluggedIn      = ""             # When I press the power button  (any action)
$SleepButtonOnBattery      = "";            $SleepButtonPluggedIn      = ""             # When I press the sleep button  (not Shut down)
$LidActionOnBattery        = "";            $LidActionPluggedIn        = ""             # When I close the lid           (not Turn off the display; laptops only)

# --- Advanced power settings (less common) ---
$HibernateTimeoutOnBattery = "";            $HibernateTimeoutPluggedIn = ""             # Hibernate after (needs hibernation on)
$DiskTimeoutOnBattery      = "";            $DiskTimeoutPluggedIn      = ""             # Turn off hard disk after (HDDs only)

$PowerPlan       = ""   # Plan to make active first, as Windows names it, e.g. "Balanced"
$WakeTimers      = ""   # "Enable", "Disable", or "Important Only"  (both sides)
$USBSuspend      = ""   # "Enable" or "Disable"                     (both sides)

# --- Battery (only applied on devices with a battery) ---
$CriticalAction  = ""   # Action at critical battery level
$LowAction       = ""   # Action at low battery level
$CriticalLevel   = ""   # Percent, numbers only, e.g. "5". Can't be higher than LowLevel.
$LowLevel        = ""   # Percent, numbers only, e.g. "10"
$LowNotification = ""   # "Enable" or "Disable"

# =====================================================================================
#  Nothing below this line needs editing.
# =====================================================================================

$InputErrors = New-Object System.Collections.Generic.List[string]
$MaxMinutes  = [int]([int]::MaxValue / 60)

function ConvertTo-ValidatedInt {
    param([string]$Value, [string]$Name, [int]$Min, [int]$Max)
    $Number = 0
    if (-not [int]::TryParse($Value, [ref]$Number) -or $Number -lt $Min -or $Number -gt $Max) {
        $InputErrors.Add("$Name must be a whole number from $Min to $Max (got '$Value').")
        return $null
    }
    return $Number
}

# Turns a SETTINGS value into the number powercfg expects plus a friendly label.
# Returns $null for "" (leave unchanged) or for an invalid value (error recorded).
$ActionMap = @{
    'Nothing' = 0; 'Do Nothing' = 0; 'Sleep' = 1; 'Hibernate' = 2; 'Shutdown' = 3; 'Shut Down' = 3
    'Turn off the display' = 4; 'Turn off display' = 4; 'Display off' = 4
}
$ActionNames = @{ 0 = 'Do nothing'; 1 = 'Sleep'; 2 = 'Hibernate'; 3 = 'Shut down'; 4 = 'Turn off the display' }

function ConvertFrom-SettingText {
    param([string]$Type, [string]$Text, [string]$Name, [int[]]$Allowed = @(0, 1, 2, 3))
    $Text = "$Text".Trim()
    if (-not $Text) { return $null }

    switch ($Type) {
        'Timeout' {
            $Minutes = $null
            if ($Text -match '^(never|disabled?|off|none)$')            { $Minutes = 0 }
            elseif ($Text -match '^(\d+)\s*(m|min|mins|minutes?)?$')     { $Minutes = ConvertTo-ValidatedInt $Matches[1] $Name 0 $MaxMinutes }
            elseif ($Text -match '^(\d+)\s*(h|hr|hrs|hours?)$') {
                $Hours = ConvertTo-ValidatedInt $Matches[1] $Name 0 ([int]($MaxMinutes / 60))
                if ($null -ne $Hours) { $Minutes = $Hours * 60 }
            }
            else { $InputErrors.Add("$Name must be minutes, 'X Hours', or 'Never' (got '$Text')."); return $null }
            if ($null -eq $Minutes) { return $null }
            $Label = if ($Minutes -eq 0) { 'Never' } elseif ($Minutes % 60 -eq 0) { "$($Minutes / 60) hr" } else { "$Minutes min" }
            return @{ Value = $Minutes * 60; Display = $Label }
        }
        'Action' {
            if ($ActionMap.ContainsKey($Text) -and $Allowed -contains $ActionMap[$Text]) {
                $Value = $ActionMap[$Text]
                return @{ Value = $Value; Display = $ActionNames[$Value] }
            }
            $Options = ($Allowed | ForEach-Object { $ActionNames[$_] }) -join ', '
            $InputErrors.Add("$Name must be one of: $Options (got '$Text').")
        }
        'Toggle' {
            $Map = @{ 'Enable' = 1; 'Disable' = 0 }
            if ($Map.ContainsKey($Text)) { return @{ Value = $Map[$Text]; Display = "$($Text)d" } }
            $InputErrors.Add("$Name must be Enable or Disable (got '$Text').")
        }
        'WakeTimers' {
            $Map = @{ 'Enable' = 1; 'Disable' = 0; 'Important Only' = 2 }
            if ($Map.ContainsKey($Text)) { return @{ Value = $Map[$Text]; Display = $Text } }
            $InputErrors.Add("$Name must be Enable, Disable or Important Only (got '$Text').")
        }
        'Percent' {
            $Number = ConvertTo-ValidatedInt $Text $Name 0 100
            if ($null -ne $Number) { return @{ Value = $Number; Display = "$Number%" } }
        }
    }
    return $null
}

# Everything the script can set. AC = Plugged in, DC = On battery.
$Specs = @(
    @{ Name = 'Screen timeout';           Type = 'Timeout';    Sub = 'SUB_VIDEO';   Guid = '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e'; AC = $ScreenTimeoutPluggedIn;    DC = $ScreenTimeoutOnBattery }
    @{ Name = 'Sleep timeout';            Type = 'Timeout';    Sub = 'SUB_SLEEP';   Guid = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'; AC = $SleepTimeoutPluggedIn;     DC = $SleepTimeoutOnBattery }
    @{ Name = 'Hibernate timeout';        Type = 'Timeout';    Sub = 'SUB_SLEEP';   Guid = '9d7815a6-7ee4-497e-8888-515a05f02364'; AC = $HibernateTimeoutPluggedIn; DC = $HibernateTimeoutOnBattery; UsesHibernate = $true }
    @{ Name = 'Disk timeout';             Type = 'Timeout';    Sub = 'SUB_DISK';    Guid = '6738e2c4-e8a5-4a42-b16a-e040e769756e'; AC = $DiskTimeoutPluggedIn;      DC = $DiskTimeoutOnBattery }
    @{ Name = 'Power button action';      Type = 'Action';     Sub = 'SUB_BUTTONS'; Guid = '7648efa3-dd9c-4e3e-b566-50f11c09ce98'; AC = $PowerButtonPluggedIn;      DC = $PowerButtonOnBattery; Allowed = 0, 1, 2, 3, 4 }
    @{ Name = 'Sleep button action';      Type = 'Action';     Sub = 'SUB_BUTTONS'; Guid = '96996bc0-ad50-47ec-923b-6f41874dd9eb'; AC = $SleepButtonPluggedIn;      DC = $SleepButtonOnBattery; Allowed = 0, 1, 2, 4 }
    @{ Name = 'Lid close action';         Type = 'Action';     Sub = 'SUB_BUTTONS'; Guid = '5ca83367-6e45-459f-a27b-476b1d01c936'; AC = $LidActionPluggedIn;        DC = $LidActionOnBattery; NeedsLid = $true }
    @{ Name = 'Wake timers';              Type = 'WakeTimers'; Sub = 'SUB_SLEEP';   Guid = 'bd3b718a-0680-4d9d-8ab2-e1d2b4ac806d'; AC = $WakeTimers;                DC = $WakeTimers }
    @{ Name = 'USB selective suspend';    Type = 'Toggle';     Sub = '2a737441-1930-4402-8d77-b2bebba308a3'; Guid = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'; AC = $USBSuspend; DC = $USBSuspend }
    @{ Name = 'Critical battery action';  Type = 'Action';     Sub = 'SUB_BATTERY'; Guid = '637ea02f-bbcb-4015-8e2c-a1c7b9c0b546'; AC = $CriticalAction;  DC = $CriticalAction;  NeedsBattery = $true }
    @{ Name = 'Low battery action';       Type = 'Action';     Sub = 'SUB_BATTERY'; Guid = 'd8742dcb-3e6a-4b3c-b3fe-374623cdcf06'; AC = $LowAction;       DC = $LowAction;       NeedsBattery = $true }
    @{ Name = 'Critical battery level';   Type = 'Percent';    Sub = 'SUB_BATTERY'; Guid = '9a66d8d7-4ff7-4ef9-b5a2-5a326ca2a469'; AC = $CriticalLevel;   DC = $CriticalLevel;   NeedsBattery = $true }
    @{ Name = 'Low battery level';        Type = 'Percent';    Sub = 'SUB_BATTERY'; Guid = '8183ba9a-e910-48da-8769-14ae6dc1170a'; AC = $LowLevel;        DC = $LowLevel;        NeedsBattery = $true }
    @{ Name = 'Low battery notification'; Type = 'Toggle';     Sub = 'SUB_BATTERY'; Guid = 'bcded951-187b-4d05-bccc-f7e51960c258'; AC = $LowNotification; DC = $LowNotification; NeedsBattery = $true }
)

foreach ($Spec in $Specs) {
    $Allowed = if ($Spec.Allowed) { [int[]]$Spec.Allowed } else { [int[]](0, 1, 2, 3) }
    $Spec.ACParsed = ConvertFrom-SettingText $Spec.Type $Spec.AC "$($Spec.Name) (Plugged in)" $Allowed
    $Spec.DCParsed = ConvertFrom-SettingText $Spec.Type $Spec.DC "$($Spec.Name) (On battery)" $Allowed
}

$CritLevelSpec = $Specs | Where-Object { $_.Name -eq 'Critical battery level' }
$LowLevelSpec  = $Specs | Where-Object { $_.Name -eq 'Low battery level' }
if ($CritLevelSpec.DCParsed -and $LowLevelSpec.DCParsed -and $CritLevelSpec.DCParsed.Value -gt $LowLevelSpec.DCParsed.Value) {
    $InputErrors.Add("CriticalLevel ($($CritLevelSpec.DCParsed.Value)) can't be higher than LowLevel ($($LowLevelSpec.DCParsed.Value)).")
}

$AnythingToDo = $PowerPlan -or @($Specs | Where-Object { $_.ACParsed -or $_.DCParsed }).Count -gt 0
if (-not $AnythingToDo -and $InputErrors.Count -eq 0) {
    $InputErrors.Add("No settings filled in. Edit the SETTINGS section at the top of the script.")
}

if ($InputErrors.Count -gt 0) {
    $InputErrors | ForEach-Object { Write-Host "[Error] $_" }
    Write-Host "Nothing was changed."
    exit 1
}

# ---- Environment checks ----
$CurrentUser = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $CurrentUser.IsInRole([Security.Principal.WindowsBuiltInRole]'Administrator')) {
    Write-Host "[Error] This script changes system power settings and must run as Administrator or SYSTEM."
    exit 1
}

if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
    $Batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    $Chassis   = @(Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue | ForEach-Object { $_.ChassisTypes })
}
else {
    $Batteries = @(Get-WmiObject -Class Win32_Battery -ErrorAction SilentlyContinue)
    $Chassis   = @(Get-WmiObject -Class Win32_SystemEnclosure -ErrorAction SilentlyContinue | ForEach-Object { $_.ChassisTypes })
}
$HasBattery = $Batteries.Count -gt 0
# Portable, Laptop, Notebook, Hand Held, Sub Notebook, Tablet, Convertible, Detachable (Surface Pro etc.)
$PortableChassis = 8, 9, 10, 11, 14, 30, 31, 32
$HasLid = @($Chassis | Where-Object { $PortableChassis -contains $_ }).Count -gt 0

$HibernateEnabled = $true
try {
    $HibernateEnabled = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabled -ErrorAction Stop).HibernateEnabled -ne 0
}
catch { }

# ---- Helpers ----
$script:Failed = 0
$GuidPattern = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'

function Get-PowerPlans {
    foreach ($Line in (& powercfg.exe /LIST)) {
        if ($Line -match "($GuidPattern)\s+\((.+)\)(\s*\*)?\s*$") {
            New-Object psobject -Property @{ GUID = $Matches[1]; Name = $Matches[2]; Active = [bool]$Matches[3] }
        }
    }
}

function Get-ActivePlanGuid {
    if (((& powercfg.exe /GETACTIVESCHEME) -join ' ') -match $GuidPattern) { return $Matches[0] }
}

# Reads the current AC and DC values of one setting. Language-independent: the last two hex
# values in powercfg's output are always Current AC, then Current DC.
function Get-PowerSettingValue {
    param([string]$SubGroup, [string]$Setting)
    $Output = & powercfg.exe /QUERY SCHEME_CURRENT $SubGroup $Setting 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $Output) { return $null }
    $Hex = @([regex]::Matches(($Output -join "`n"), '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
    if ($Hex.Count -lt 2) { return $null }
    @{ AC = [Convert]::ToInt64($Hex[-2], 16); DC = [Convert]::ToInt64($Hex[-1], 16) }
}

function Set-PowerSetting {
    param($Spec)

    $Targets = @()
    if ($Spec.ACParsed) { $Targets += @{ Mode = 'AC'; Label = 'Plugged in'; Value = $Spec.ACParsed.Value; Display = $Spec.ACParsed.Display } }
    if ($Spec.DCParsed -and $HasBattery) { $Targets += @{ Mode = 'DC'; Label = 'On battery'; Value = $Spec.DCParsed.Value; Display = $Spec.DCParsed.Display } }
    if ($Targets.Count -eq 0) { return }

    foreach ($T in $Targets) {
        $Output = & powercfg.exe "/SET$($T.Mode)VALUEINDEX" SCHEME_CURRENT $Spec.Sub $Spec.Guid $T.Value 2>&1
        if ($LASTEXITCODE -ne 0) {
            if ($null -eq (Get-PowerSettingValue $Spec.Sub $Spec.Guid)) {
                Write-Host "[Warn] $($Spec.Name) isn't available on this device. Skipped."
            }
            else {
                Write-Host "[Error] Failed to set $($Spec.Name) ($($T.Label)): $(($Output | Out-String).Trim())"
                $script:Failed++
            }
            return
        }
    }

    $Summary = ($Targets | ForEach-Object { "$($_.Label) = $($_.Display)" }) -join ', '
    $Current = Get-PowerSettingValue $Spec.Sub $Spec.Guid
    if ($null -eq $Current) {
        Write-Host "[Warn] $($Spec.Name) set ($Summary), but Windows didn't report it back, so it couldn't be verified."
        return
    }
    foreach ($T in $Targets) {
        if ($Current[$T.Mode] -ne $T.Value) {
            Write-Host "[Error] $($Spec.Name) ($($T.Label)) reads back as $($Current[$T.Mode]), expected $($T.Value)."
            $script:Failed++
            return
        }
    }
    Write-Host "Set $($Spec.Name): $Summary."
}

# =====================================================================================
#  Apply
# =====================================================================================

# ---- Power plan first: every other setting is written to whichever plan is active ----
if ($PowerPlan) {
    $Plans = @(Get-PowerPlans)
    $Target = $Plans | Where-Object { $_.Name -eq $PowerPlan -or $_.GUID -eq $PowerPlan } | Select-Object -First 1
    if (-not $Target) {
        Write-Host "[Error] Power plan '$PowerPlan' not found. Available: $(($Plans | ForEach-Object { $_.Name }) -join ', ')"
            exit 1
    }
    if (-not $Target.Active) { & powercfg.exe /SETACTIVE $Target.GUID | Out-Null }
    if ((Get-ActivePlanGuid) -ne $Target.GUID) {
        Write-Host "[Error] Failed to switch to power plan '$($Target.Name)'."
        exit 1
    }
    Write-Host "Active power plan: $($Target.Name)"
}

if (-not $HasBattery -and @($Specs | Where-Object { $_.DCParsed -and -not $_.NeedsBattery }).Count -gt 0) {
    Write-Host "[Info] No battery detected. On battery values skipped; Plugged in values applied."
}

$BatterySkipNoted = $false
foreach ($Spec in $Specs) {
    if (-not $Spec.ACParsed -and -not $Spec.DCParsed) { continue }

    if ($Spec.NeedsLid -and -not $HasLid) {
        Write-Host "[Info] Not a laptop/tablet chassis. $($Spec.Name) skipped."
        continue
    }
    if ($Spec.NeedsBattery -and -not $HasBattery) {
        if (-not $BatterySkipNoted) { Write-Host "[Info] No battery detected. Battery settings skipped." }
        $BatterySkipNoted = $true
        continue
    }

    $UsesHibernate = $Spec.UsesHibernate -or ($Spec.Type -eq 'Action' -and (($Spec.ACParsed -and $Spec.ACParsed.Value -eq 2) -or ($Spec.DCParsed -and $Spec.DCParsed.Value -eq 2)))
    if ($UsesHibernate -and -not $HibernateEnabled) {
        Write-Host "[Warn] $($Spec.Name) uses hibernation, which is turned off on this device ('powercfg /hibernate on' to enable)."
    }
    if ($Spec.Name -eq 'Critical battery action' -and $Spec.DCParsed -and $Spec.DCParsed.Value -eq 0) {
        Write-Host "[Warn] Critical battery action is 'Do nothing': the device will run until it dies, and unsaved work can be lost."
    }

    Set-PowerSetting $Spec
}

# Re-apply the active plan so the new values take effect immediately.
& powercfg.exe /SETACTIVE SCHEME_CURRENT | Out-Null

if ($script:Failed -gt 0) {
    Write-Host "[Error] $($script:Failed) setting(s) failed. See above."
    exit 1
}
Write-Host "Done."
exit 0
