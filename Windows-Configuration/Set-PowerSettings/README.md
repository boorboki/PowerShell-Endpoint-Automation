# Set-PowerSettings

Sets Windows power and sleep settings from one PowerShell script, with separate **On battery** and **Plugged in** values. Use it to apply a standard configuration across a fleet of laptops and desktops.

You edit a settings block at the top of the script. There are no parameters, no prompts, and no RMM variables to set up, so it runs the same way from any deployment tool.

# What it can set

The settings in the script line up with Windows' own Power Options pages.

| Windows setting | Script variables | Accepted values |
|---|---|---|
| Turn off the display | `$ScreenTimeoutOnBattery`, `$ScreenTimeoutPluggedIn` | Timeout |
| Put the computer to sleep | `$SleepTimeoutOnBattery`, `$SleepTimeoutPluggedIn` | Timeout |
| When I press the power button | `$PowerButtonOnBattery`, `$PowerButtonPluggedIn` | Do nothing, Sleep, Hibernate, Shut down, Turn off the display |
| When I press the sleep button | `$SleepButtonOnBattery`, `$SleepButtonPluggedIn` | Do nothing, Sleep, Hibernate, Turn off the display |
| When I close the lid *(laptops only)* | `$LidActionOnBattery`, `$LidActionPluggedIn` | Do nothing, Sleep, Hibernate, Shut down |
| Hibernate after | `$HibernateTimeoutOnBattery`, `$HibernateTimeoutPluggedIn` | Timeout |
| Turn off hard disk after *(HDDs only)* | `$DiskTimeoutOnBattery`, `$DiskTimeoutPluggedIn` | Timeout |
| Active power plan | `$PowerPlan` | Plan name as Windows shows it, e.g. `Balanced` |
| Allow wake timers | `$WakeTimers` | Enable, Disable, Important Only |
| USB selective suspend | `$USBSuspend` | Enable, Disable |
| Critical battery action | `$CriticalAction` | Do nothing, Sleep, Hibernate, Shut down |
| Low battery action | `$LowAction` | Do nothing, Sleep, Hibernate, Shut down |
| Critical battery level | `$CriticalLevel` | Percent, 0–100 (numbers only) |
| Low battery level | `$LowLevel` | Percent, 0–100 (numbers only) |
| Low battery notification | `$LowNotification` | Enable, Disable |

**Timeout values** can be written as `"15"` (minutes), `"15 Minutes"`, `"1 Hour"`, `"2 Hours"` or `"Never"`.

Values aren't case-sensitive. Any setting left as `""` is **not changed** on the device.

# Usage

1. Open `Set-PowerSettings.ps1` and fill in the **SETTINGS** section at the top. Only fill in what you want to enforce.
2. Deploy it to run as **Administrator** or **SYSTEM**. Any of these work:
   - an RMM tool, as a script with no parameters
   - Intune (Platform script / Remediation)
   - a GPO startup script
   - a scheduled task
   - by hand, from an elevated PowerShell window: `.\Set-PowerSettings.ps1`
3. Test on a small group first, including at least one laptop and one desktop.

# Example

This example turns the display off after 15 minutes. It sleeps after an hour on battery and never sleeps when plugged in, and closing the lid does nothing.

```powershell
#                            On battery                       Plugged in
$ScreenTimeoutOnBattery    = "15 Minutes";  $ScreenTimeoutPluggedIn    = "15 Minutes"
$SleepTimeoutOnBattery     = "1 Hour";      $SleepTimeoutPluggedIn     = "Never"
$LidActionOnBattery        = "Do nothing";  $LidActionPluggedIn        = "Do nothing"
```

Example output:

```
Set Screen timeout: Plugged in = 15 min, On battery = 15 min.
Set Sleep timeout: Plugged in = Never, On battery = 1 hr.
[Warn] Lid close action set (Plugged in = Do nothing, On battery = Do nothing), but Windows didn't report it back, so it couldn't be verified.
Done.
```

The lid warning is expected on many laptops. See [Notes and limitations](#notes-and-limitations).

# How it behaves

- **It checks every value before changing anything.** If any value is wrong (e.g. `"Nevr"`, or `"Shut down"` for the sleep button), every problem is listed and the device isn't touched.
- **It confirms each change.** After setting a value, the script reads it back from Windows to confirm it.
- **It skips what a device can't use.** Lid action is skipped on desktops. On battery values and battery settings are skipped on devices without a battery. Options the hardware doesn't expose are skipped too. Each skip is reported in the output, and none of them count as a failure.
- **It can switch the power plan first.** If `$PowerPlan` is set, the script makes that plan active, then applies the other settings to it.
- **Changes take effect right away.** The script re-applies the active plan when it finishes, so no reboot is needed.

# Exit codes

| Code | Meaning |
|---|---|
| `0` | All settings applied, or skipped as not applicable |
| `1` | Invalid setting value, not run as Administrator, power plan not found, or a setting failed to apply |

# Notes and limitations

- **Only the active power plan is changed.** If a user switches plans, they get that plan's settings instead.
- **Users who are local admins can change the settings back.** To lock settings down, use Group Policy or Intune power policies. This script is for setting a baseline.
- **Lid action may not be confirmed on some laptops.** Windows hides the lid setting from `powercfg /query` on some devices. The value still gets set, but the script can't read it back, so it reports a warning rather than success. Check it under *Power Options → Choose what the power buttons do*.
- **Hibernate options need hibernation turned on.** These are the hibernate timeout and any action set to Hibernate. The script warns if hibernation is off (`powercfg /hibernate on` enables it).
- **Many newer devices only offer the Balanced plan.** These are devices with Modern Standby. `$PowerPlan` will fail on them if you ask for a plan that doesn't exist, and the error lists the plans that are available.
- **A critical battery action of `Do nothing` is allowed but risky.** The device will run until the battery dies, so the script prints a warning.

# Requirements

- Windows 10 or Windows 11
- Windows PowerShell 5.1
- Administrator or SYSTEM rights

# Reference

- [Microsoft: Power policy settings](https://learn.microsoft.com/en-us/windows/win32/power/power-policy-settings)
- `powercfg /?` for the underlying command
