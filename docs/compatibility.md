# Compatibility notes

The scripts were tested on one Powercom UPS with USB ID `0D9F:0004`. Windows binds it to the built-in *HID UPS Battery* driver. This page records what that unit reports and what other projects say about Powercom USB IDs. Everything outside the tested unit is unverified.

## Tested unit

All values below come from read-only captures on mains power in December 2026. The device has 8-byte feature reports, 3-byte input reports and no output reports. It names no manufacturer, product or serial number.

| Value | Feature report and HID usage | Sample | Notes |
| --- | --- | --- | --- |
| Battery charge | `0x0E` PowerSummary.RemainingCapacity | 100 % | Agrees with the DQ1 reply and `Win32_Battery` |
| Runtime | `0x37` PowerSummary.RunTimeToEmpty | 800 s | Device estimate. It stayed at 800 s while the load changed |
| Battery voltage | `0x1A` Battery.Voltage | bytes `1A 05`, 26.5 V | Low byte holds volts, high byte tenths. Agrees with the Q1 reply |
| Input voltage | `0x1D` and `0x2E` Input.Voltage | 214–240 V | |
| Input frequency | `0x1E` Input.Frequency | 50 Hz | |
| Output voltage | `0x21` Output.Voltage | 214–240 V | Equal to input on mains power |
| Output frequency | `0x22` Output.Frequency | 50 Hz | Not published to Home Assistant |
| Load | `0x1F` Output.PercentLoad | 9–17 % | |
| Power source | `0x0A` and `0x26` PresentStatus.ACPresent | 1 | Captured on mains power only. The value on battery is not yet confirmed by a capture |
| Alarm | `0x13` and `0x25` AudibleAlarmControl | 2 enabled, 3 muted | Agrees with bit 0 of the status flags |
| Ratings | ConfigVoltage, ConfigCurrent, ConfigFrequency | 230 V, 9 A, 50 Hz | Agree with the F reply, which adds a 24 V battery |
| Temperature | `0x2C` and `0x2D` Temperature | 35 or 50 | Unverified. See below |

The scripts ignore these fields:

- DelayBeforeStartup (`0x10`, `0x1B`, `0x24`) holds the ASCII bytes `8815`.
- Battery.ConfigVoltage (`0x19`) repeats the 230 V mains rating.
- PowerSummary.Voltage (`0x12`) holds the mains voltage.
- Reports `0xA7`–`0xAE` hold no readable values. On another unit, `0xAD` is part of a vendor command channel. See below.

### Replies in feature reports 0xA0–0xA6

The USB controller copies the UPS serial replies into feature reports `0xA0`–`0xA6`. Byte 0 counts the received bytes. The text follows, seven bytes per report. The buffer changes about every three seconds:

| Reply | Captured text | Fields |
| --- | --- | --- |
| Q1 status | `(218.0 218.0 218.0 010 50.0 26.5 35.0 00001000` | input, fault and output voltage, load %, frequency, battery voltage, temperature, flags |
| DQ1 status | `(220.0 220.0 220.0 012 50.0 0100 50.0 00001000` | as Q1, but the sixth field is battery level in percent |
| F rating | `#230.0 009 24.00 50.0` | voltage, current, battery voltage, frequency |

Flags from left to right mean utility failure, low battery, voltage regulation, UPS failure, line-interactive type, self-test, shutdown and beeper on. Powercom's [serial protocol description](https://www.upspowercom.com/pcm-download/UPS-Protocol.pdf) ([NUT mirror](https://networkupstools.org/protocols/powercom/UPS-Protocol.pdf)) names the DQ1 fields: battery level is the sixth and temperature the seventh. The seventh field reads 35.0 in Q1 and 50.0 in DQ1. HID usage Temperature switches between those two values, so the scripts don't publish it.

`Get-UpsMetrics.ps1` reads reports `0xA0`–`0xA6` twice and uses a reply only when both reads match byte for byte, the byte count equals the full length and the text matches the expected format. `Mute-UpsBeeper.ps1` checks a Q1 or DQ1 reply in the same way before it uses the flags. This lowers the chance of a reply mixed from two buffer updates but cannot rule it out, since the controller gives no sequence number. `Get-UpsMetrics.ps1` polls these reports only when `0xA0` holds seven bytes of an 8-byte feature report. The other captures in [`tests/fixtures`](../tests/fixtures/0d9f-0004-reply-buffers.txt) are partial or torn buffers that both scripts must reject.

## Two firmware families share 0D9F:0004

- **Megatec text**, like the tested unit. Reports `0xA0`–`0xA6` repeat the UPS replies without any request. NUT issue [#2766](https://github.com/networkupstools/nut/issues/2766) shows an RPT-800AP returning Battery.Voltage bytes `0d 07`, which is 13.7 V in the same encoding.
- **Binary data.** A BNT-600AP in NUT issue [#3045](https://github.com/networkupstools/nut/issues/3045) returns binary bytes in `0xA0`–`0xA2`. On an IMD-1025AP in NUT issue [#3903](https://github.com/networkupstools/nut/issues/3903), reports `0xAD` and `0xA0`–`0xA4` form a vendor command channel. Software writes a command and reads a 16-byte binary status frame back. AudibleAlarmControl there is a read-only status where 1 means normal and 2 means muted.

`Get-UpsMetrics.ps1` never writes, so it never sends such commands. It decodes the battery voltage only after a valid reply. It names the alarm state only when the HID value agrees with the beeper bit of that reply, and shows the raw value otherwise. `Mute-UpsBeeper.ps1` has no such check yet. On the unit in issue #3903 it would read 2, which means muted there, as enabled and keep writing to a report that ignores writes. Run `.\Get-UpsMetrics.ps1` on another unit first. If `Beeper` shows a raw value, don't use the write modes.

## Powercom USB IDs in other projects

| Product ID | Series named by the sources | NUT 2.8.5 driver | upower |
| --- | --- | --- | --- |
| `0001` | BNT-xxxAP | usbhid-ups, interrupt reports only | UPS |
| `0002` | WOW and other models up to 2009 | `powercom` over a USB serial adapter. usbhid-ups refuses it | — |
| `0004` | Vanguard, BNT-xxxAP. RPT-600AP, RPT-800AP, Raptor 2000 and Imperial IMD units also report it | usbhid-ups | UPS |
| `00A2` | Imperial (IMP) | usbhid-ups | UPS |
| `00A3` | Smart KING Pro (SKP) | usbhid-ups | UPS |
| `00A4` | WOW | usbhid-ups | UPS |
| `00A5` | Vanguard (VGD) | usbhid-ups | UPS |
| `00A6` | Black Knight Pro (BNT) | usbhid-ups | UPS |

All IDs use vendor ID `0D9F`. Only `0004` is tested here. `Get-UpsMetrics.ps1 -ProductId` and `Mute-UpsBeeper.ps1 -Status -ProductId` can read other IDs, but there they decode only standard HID usages. Fields that declare a physical unit or unit exponent are skipped on every device. The tested unit declares none, but on devices that do, most voltages and the runtime stay empty.

Sources:

- NUT v2.8.5 [`drivers/powercom-hid.c`](https://github.com/networkupstools/nut/blob/0e051f9f6853e9ae0087b388b70840c9651a5eed/drivers/powercom-hid.c#L37-L51) device table. Lines [754–772](https://github.com/networkupstools/nut/blob/0e051f9f6853e9ae0087b388b70840c9651a5eed/drivers/powercom-hid.c#L754-L772) refuse `0002` and read `0001` through interrupt reports only. Lines [291–295](https://github.com/networkupstools/nut/blob/0e051f9f6853e9ae0087b388b70840c9651a5eed/drivers/powercom-hid.c#L291-L295) map alarm values 1 and 2, with a "muted?" comment. That mapping disagrees with the tested unit.
- NUT v2.8.5 [`data/driver.list.in`](https://github.com/networkupstools/nut/blob/0e051f9f6853e9ae0087b388b70840c9651a5eed/data/driver.list.in#L1175-L1192), the hardware compatibility list. It includes RPT-600AP and Raptor 2000 from issue [#633](https://github.com/networkupstools/nut/issues/633).
- upower [`rules/95-upower-hid.hwdb`](https://gitlab.freedesktop.org/upower/upower/-/blob/v1.91.6/rules/95-upower-hid.hwdb#L151-160) at v1.91.6.
- NUT device dumps for [Powercom](https://github.com/networkupstools/nut-ddl/tree/73fa48cd4280385fc15dcfc616793489f3699c61/Powercom) units with ID `0004` show 800 s of runtime at full charge and 592 s at 74 %, which suggests a fixed 8 s per percent.

Send diagnostics from another model with a [bug report](https://github.com/artemiuss/powercom-ups-beeper/issues/new?template=bug.yml). Remove raw buffers and identifiers first.
