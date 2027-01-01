# Powercom UPS beeper

[![Checks](https://github.com/artemiuss/powercom-ups-beeper/actions/workflows/checks.yml/badge.svg)](https://github.com/artemiuss/powercom-ups-beeper/actions/workflows/checks.yml) · [![Release](https://img.shields.io/github/v/release/artemiuss/powercom-ups-beeper)](https://github.com/artemiuss/powercom-ups-beeper/releases/latest) [![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Read battery charge, runtime, voltage, load and power source from Windows PowerShell. Optionally publish nine sensor states to [Home Assistant](docs/home-assistant.md). A separate script controls the alarm and can mute it again if the UPS turns it back on.

**Tested hardware** — one Powercom USB device with VID `0D9F` and PID `0004`. Firmware behavior can vary. The script refuses ambiguous device matches.

> Muting can silence an important warning during a power outage. Keep an independent way to monitor battery state. Watch mode also mutes on battery power.

## Preview the data offline

Open the extracted [release](https://github.com/artemiuss/powercom-ups-beeper/releases/latest) directory in Windows PowerShell 5.1. Both commands below replay a sample from a Powercom 0D9F:0004. They need no UPS, network or credentials.

```powershell
.\Get-UpsMetrics.ps1 -Sample
.\Get-UpsMetrics.ps1 -Sample -Preview
```

![PowerShell preview of nine sensor states, including 100 percent charge and 800 seconds of estimated runtime](docs/images/metrics.png)

## Read a connected UPS

```powershell
.\Get-UpsMetrics.ps1
.\Get-UpsMetrics.ps1 | Select-Object Power, BatteryCharge, BatteryRuntime, Load
```

The metrics script opens the USB HID device for reading only. A reading can take several seconds while the controller refreshes. Runtime is in seconds, load and charge are percentages, voltage is in volts and frequency is in hertz. An empty value means the report was missing or could not be interpreted. If the UPS opens but returns no usable data at all, the script stops with an error. Battery voltage appears only after the UPS has sent a complete Powercom reply. The alarm state must also agree with the beeper flag in that reply. Battery runtime is the device's estimate.

On the tested unit, `OL` means mains power and `OB` means battery power. Status flags can also include `LB` for low battery, `CHRG` for charging and `DISCHRG` for discharging. The offline checks simulate an outage. The sample was captured on mains power.

See the [Home Assistant setup](docs/home-assistant.md) for the optional publisher, its separate scheduled task and removal instructions. It also has a dashboard card, a feed status that tells a silent publisher from an unreadable UPS, and optional outage notifications that ignore lost connections.

![Home Assistant card with sample readings and a 13 min firmware runtime estimate](docs/images/home-assistant-dark.png)

*Sample readings replayed from the captured 0D9F:0004 fixture.*

## Check and control the alarm

Connect the UPS by USB. In Windows PowerShell 5.1, open the extracted project directory. Start with the read-only command.

```powershell
.\Mute-UpsBeeper.ps1 -Status
```

For a read-only report of the power source, beeper and raw status flags, run `.\Mute-UpsBeeper.ps1 -Status -Detailed`. It waits up to four seconds for a complete status reply. Power shows `unknown` if none arrives. The detailed result is a PowerShell object, so you can pipe it to `ConvertTo-Json`.

![Powercom status report with mains power and a muted beeper](docs/images/status.png)

| Command | Effect |
| --- | --- |
| `.\Mute-UpsBeeper.ps1` | Mute once if currently enabled |
| `.\Mute-UpsBeeper.ps1 -Watch` | Check every five seconds and mute again if needed |
| `.\Mute-UpsBeeper.ps1 -Enable` | Restore the beeper after stopping watch mode |

Stop an interactive watcher with Ctrl+C. Run only one watcher across all sessions. Status can be read while a watcher runs. State changes and errors go to `Mute-UpsBeeper.log` beside the script. Keep the folder writable.

## Identify other Powercom devices

```powershell
.\Mute-UpsBeeper.ps1 -List
.\Mute-UpsBeeper.ps1 -Status -ProductId 0004 -Detailed
```

Use a four-digit hexadecimal product ID from the list. Other Powercom interfaces with VID `0D9F` can be queried for the raw AudibleAlarmControl value if their firmware exposes it. Only `0004` has verified alarm semantics. For other product IDs, the script skips vendor-specific status reports and disables writes. A matching USB vendor alone does not establish compatibility.

## Watch options

```powershell
.\Mute-UpsBeeper.ps1 -Watch -PollSeconds 15 -MaxLogMB 10
```

The poll interval accepts 2–3600 seconds and defaults to 5. After sending a toggle the watcher waits at least 20 seconds before another write. When the log reaches its limit (1–256 MiB, default 5), the next entry moves the previous log to `Mute-UpsBeeper.log.1`. Only one previous log is retained.

## Start at sign-in

Keep the scripts together in a permanent directory. The optional launcher requires Windows Script Host and VBScript. Preview the task before registering it.

```powershell
.\Set-WatchTask.ps1 -WhatIf
.\Set-WatchTask.ps1 -PollSeconds 15 -MaxLogMB 10
```

To stop and remove the task and restore sound, run

```powershell
.\Set-WatchTask.ps1 -Remove
.\Mute-UpsBeeper.ps1 -Enable
.\Mute-UpsBeeper.ps1 -Status
```

## Why read before writing?

On the tested unit, HID Power Device usage `0x84:0x5A` (AudibleAlarmControl) reports `2` for enabled and `3` for muted. Writing `1` toggled the setting. The next few reads could still show the old state. Repeating a write too soon could undo the first one. At least one other unit with the same USB ID reports `1` for normal and `2` for muted and ignores writes to this report. Read the [compatibility notes](docs/compatibility.md) before using a write mode on another unit.

The embedded C# locates the feature report, reads it and changes only that usage. A one-shot command waits up to 20 seconds for confirmation before a retry. Watch mode also records diagnostic flags from complete status replies in reports `0xA0` through `0xA6`. It logs `flags=? power=unknown` when the beeper changes between two such replies, or after 12 polls in a row without one. Unknown states do not trigger writes.

## Checks

Run `.\tests\check.ps1` in Windows PowerShell 5.1. It compiles the embedded C# and exercises alarm logic, captured HID reports, incomplete replies, synthetic power loss, log rotation and token storage with dummy data. Mock commands record REST requests and scheduled task actions. No device, server or real task is used.

The Home Assistant files are checked on Linux in isolated Home Assistant Core. Install `homeassistant` in a fresh Python 3.14 environment and run `python -B tests/test_home_assistant.py`. It posts the exact v0.3.0 payloads through the REST API and needs no network access. `tools/screenshots.py` renders the card images with the same sample states.

For local diagnostics, run `.\Get-UpsMetrics.ps1 -Diagnostics | ConvertTo-Json -Depth 8`. This includes raw USB reports and Windows battery information. Review the output before sharing and omit raw buffers, serial numbers, private paths and identifiers. The included fixture retains only selected fields, parsed frames and reference metrics.

[MIT license](LICENSE)

[Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
