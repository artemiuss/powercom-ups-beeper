# Publish UPS readings to Home Assistant

The optional Windows publisher sends nine sensor states with the [Home Assistant REST API](https://developers.home-assistant.io/docs/api/rest/). It reads the UPS and leaves the alarm setting alone. It sends one request per state. These are direct state updates, so restart or resume the publisher if the states disappear after a Home Assistant restart.

The automated checks use captured data and mock requests. Test with a spare entity prefix first. Keep another way to monitor outages, since the last state can remain visible if the publisher or network stops.

## 1. Preview the sensor list

In Windows PowerShell 5.1, open the extracted release directory and run `.\Get-UpsMetrics.ps1 -Sample -Preview`. This works offline. Then connect the UPS and confirm that `.\Get-UpsMetrics.ps1` returns the expected measurements.

| Sensor suffix | Meaning |
| --- | --- |
| `battery_charge` | Percent remaining |
| `battery_runtime` | Device estimate in seconds |
| `battery_voltage` | Battery volts |
| `input_voltage`, `output_voltage` | AC volts |
| `input_frequency` | Hertz |
| `load` | Percent load |
| `power_source` | `mains`, `battery` or `unknown`, with `ups_status` and `flags` attributes |
| `beeper` | `enabled`, `muted` or `unknown` |

## 2. Choose a destination

Create `Get-UpsMetrics.local.json` beside the script, substituting your Home Assistant base URL. Use HTTPS with a trusted certificate. Plain HTTP sends the bearer token unencrypted. Use the final address directly because the publisher refuses redirects.

```json
{
  "url": "https://ha.example.org",
  "entityPrefix": "powercom_ups_test"
}
```

Check **Developer Tools → States** for collisions before publishing. This example writes `sensor.powercom_ups_test_battery_charge` and eight related IDs. The default prefix is `powercom_ups`. Only use a prefix dedicated to this publisher, as it can overwrite or remove the corresponding states. Use lowercase letters, digits and single underscores between words, starting with a letter.

## 3. Save the token and send once

Create a long-lived access token in your Home Assistant profile. In a directory writable only by trusted users, run these commands as the Windows user who will publish the readings.

```powershell
.\Get-UpsMetrics.ps1 -SaveToken
.\Get-UpsMetrics.ps1 -HomeAssistant
```

Paste the token into the hidden prompt. The script stores it under `%LOCALAPPDATA%\PowercomUpsBeeper\homeassistant.token` using [Windows DPAPI](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/convertfrom-securestring?view=powershell-5.1). Keep the token out of the JSON file and command line. Anyone who can change the script or URL can change where the token goes.

Check the entity IDs and values in **Developer Tools → States**. If a measurement is missing, the publisher sends `unavailable` for that sensor. Zero remains a valid measurement. A failed request ends the cycle, so earlier sensors may have updated before the error.

## 4. Optional continuous updates

```powershell
.\Get-UpsMetrics.ps1 -HomeAssistant -IntervalSeconds 30
```

Stop with Ctrl+C. The loop waits 10–3600 seconds between cycles, according to `-IntervalSeconds`. It tolerates one failed UPS read and sends `unavailable` after two consecutive failures. It backs off after server errors and rotates `Get-UpsMetrics.log` at 5 MiB by default.

To start at the next sign-in, first stop the foreground loop. Keep the project in a permanent location and use the default token path and local JSON file. The launcher requires Windows Script Host and VBScript.

```powershell
.\Set-WatchTask.ps1 -Metrics -WhatIf
.\Set-WatchTask.ps1 -Metrics -IntervalSeconds 30
```

The `Powercom UPS metrics` task is separate from the alarm watcher. Always include `-Metrics` when managing this task.

## 5. Remove the publisher

If you registered the metrics task, stop and remove it with `.\Set-WatchTask.ps1 -Metrics -Remove`. Stop any foreground loop as well. To delete only the nine states for the configured prefix, verify the destination and prefix again and run the following command **before** changing the configuration or revoking the token.

```powershell
.\Get-UpsMetrics.ps1 -HomeAssistant -RemoveStates
```

Finally, revoke the token in Home Assistant and delete the local token file if no longer needed.
