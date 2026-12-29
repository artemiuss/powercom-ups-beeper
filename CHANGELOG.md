# Changelog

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
