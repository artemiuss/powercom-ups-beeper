# Powercom UPS beeper

[![Checks](https://github.com/artemiuss/powercom-ups-beeper/actions/workflows/checks.yml/badge.svg)](https://github.com/artemiuss/powercom-ups-beeper/actions/workflows/checks.yml) · [![Release](https://img.shields.io/github/v/release/artemiuss/powercom-ups-beeper)](https://github.com/artemiuss/powercom-ups-beeper/releases/latest) [![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Read, mute or re-enable a Powercom UPS alarm from Windows PowerShell. A watch mode handles units that turn the beeper back on after a while. It uses Windows USB HID directly.

**Tested hardware** — one Powercom USB device with VID `0D9F` and PID `0004`. Firmware behavior can vary. The script refuses ambiguous device matches.

> Muting can silence an important warning during a power outage. Keep an independent way to monitor battery state. Watch mode also mutes on battery power.

## Try it

Connect the UPS by USB. In Windows PowerShell 5.1, open the extracted project directory. Start with the read-only command.

```powershell
.\Mute-UpsBeeper.ps1 -Status
```

For a read-only report of the power source, beeper and raw status flags, run `.\Mute-UpsBeeper.ps1 -Status -Detailed`. Power shows `unknown` if the status text is unavailable. The detailed result is a PowerShell object, so you can pipe it to `ConvertTo-Json`.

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

On the tested unit, HID Power Device usage `0x84:0x5A` (AudibleAlarmControl) reports `2` for enabled and `3` for muted. Writing `1` toggled the setting. The next few reads could still show the old state. Repeating a write too soon could undo the first one.

The embedded C# locates the feature report, reads it and changes only that usage. A one-shot command waits up to 20 seconds for confirmation before a retry. Watch mode also records diagnostic flags from reports `0xA0` through `0xA6` when available. Unknown states do not trigger writes.

## Checks

Run `.\tests\check.ps1` to compile the embedded code and test device selection with mock IDs, state decoding and power flags. The check never opens a device. For hardware diagnostics, use `-Status` and verify the USB ID in Device Manager before trying any write.

[MIT license](LICENSE)

[Changelog](CHANGELOG.md) · [Roadmap](ROADMAP.md)
