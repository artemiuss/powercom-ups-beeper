# Changelog

## Unreleased

- Treat a UPS that opens but returns no usable data as a failed read. The publisher sends `unavailable` for all nine states after two such reads, so the feed status reports `ups_unreadable` instead of `ok`. Without `-IntervalSeconds`, the script stops with an error and publishes nothing.
- Read the power source and flags of `Mute-UpsBeeper.ps1` only from a complete status reply. Leftovers of an earlier reply could show `mains` from old data. `-Status -Detailed` now waits up to four seconds for a reply and otherwise shows `unknown`. The watch log shows `flags=?` when the beeper changes between two replies, or after 12 polls without one. Muting does not depend on these flags.

## v0.3.1

- Add a Home Assistant [dashboard card](https://github.com/artemiuss/powercom-ups-beeper/blob/v0.3.1/docs/home-assistant.md#5-add-the-dashboard-card) for the nine published states. It labels the firmware runtime as an estimate of 8 s per percent that ignores the load.
- Add an optional package that reports whether the states are current, frozen, missing or sent while the UPS cannot be read. It uses `last_reported`, so it works with the v0.3.0 publisher.
- Add optional notifications for mains failure and return. They never fire when the publisher goes silent or the UPS cannot be read.
- Document how to keep one set of UPS entities. The card lists sensors that look like a second source for the same UPS.
- Accept a reply only when two full reads of reports `0xA0`–`0xA6` match, and poll those reports only when the device has the 8-byte reply layout.
- In loop mode, log startup errors such as a missing token or a second instance. Log the full message for refused redirects, and an HTTP error on one line with its status code instead of the response page.
- The launcher accepts only plain numbers. An enabled beeper shows a loud speaker icon.
- Test the Home Assistant files in isolated Home Assistant Core 2026.11 and 2026.12 with the exact v0.3.0 payloads.

## v0.3.0

- Read battery charge, estimated runtime, battery voltage, power source, input and output voltage, input frequency, load and alarm state with `.\Get-UpsMetrics.ps1`. The telemetry reader opens the device read-only.
- Add `-Diagnostics` for a local HID dump and [compatibility notes](https://github.com/artemiuss/powercom-ups-beeper/blob/v0.3.0/docs/compatibility.md) on Powercom USB IDs from NUT and upower. Battery voltage is decoded only after a valid Powercom reply, and the alarm state only when it agrees with that reply's beeper flag, because another unit with ID 0004 uses different alarm values.
- Replay a captured Powercom 0D9F:0004 sample with `.\Get-UpsMetrics.ps1 -Sample -Preview`. Keep the `tests\fixtures` folder when extracting the ZIP.
- Optionally send nine states to Home Assistant. The publisher uses a separate sign-in task, Windows user token storage and retries after connection errors.
- Add offline tests for captured reports, a synthetic outage, missing readings, mocked REST calls and scheduled task management. Live Home Assistant publishing and a physical outage remain unverified.

[Setup and removal instructions](https://github.com/artemiuss/powercom-ups-beeper/blob/v0.3.0/docs/home-assistant.md)

## v0.2.0

- List Powercom interfaces and inspect alternate product IDs in read-only mode.
- Configure the watch interval and rotate logs by size.
- Test ambiguous device matches, write restrictions and log rotation. Hardware writes remain limited to USB 0D9F:0004.

## v0.1.0

USB HID status, alarm control and automatic monitoring for the tested Powercom unit.
