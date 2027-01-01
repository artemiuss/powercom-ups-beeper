# Publish UPS readings to Home Assistant

The optional Windows publisher sends nine sensor states with the [Home Assistant REST API](https://developers.home-assistant.io/docs/api/rest/). It reads the UPS and leaves the alarm setting alone. It sends one request per state. These are direct state updates, so restart or resume the publisher if the states disappear after a Home Assistant restart.

The automated checks use captured data and mock requests. Test with a spare entity prefix first. Keep another way to monitor outages. The last state stays visible if the publisher or network stops, so add the [feed status](#6-detect-stale-readings) before relying on the dashboard.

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

Stop with Ctrl+C. The loop waits 10–3600 seconds between cycles, according to `-IntervalSeconds`. It tolerates one failed UPS read and sends `unavailable` after two consecutive failures. A read also fails when the UPS opens but returns no usable data. A partial reading is still published. It backs off after server errors and rotates `Get-UpsMetrics.log` at 5 MiB by default.

To start at the next sign-in, first stop the foreground loop. Keep the project in a permanent location and use the default token path and local JSON file. The launcher requires Windows Script Host and VBScript.

```powershell
.\Set-WatchTask.ps1 -Metrics -WhatIf
.\Set-WatchTask.ps1 -Metrics -IntervalSeconds 30
```

The `Powercom UPS metrics` task is separate from the alarm watcher. Always include `-Metrics` when managing this task. The loop takes a lock for the signed-in Windows session, whatever the prefix, so a second loop in the same session exits. If the task cannot start, for example without a token, the reason is in `Get-UpsMetrics.log`.

## 5. Add the dashboard card

![Home Assistant card with sample readings: mains power, 100% charge, 11% load, 224 V in and out, muted beeper and a 13 min firmware runtime estimate](images/home-assistant.png)

*Sample readings replayed from the captured 0D9F:0004 fixture.*

Open a dashboard, choose **Edit dashboard → Add card → Manual** and paste [`home-assistant/card.yaml`](../home-assistant/card.yaml). The card needs no helpers. With another prefix, replace every `powercom_ups` in the YAML.

The text below the readings says whether they are current:

| Text | Meaning |
| --- | --- |
| **Live** · Updated 20 s ago | All nine states arrived within `stale_after` seconds (default 120) |
| **On battery** · Updated 20 s ago | As above, and the UPS runs on battery |
| **UPS not readable** | The publisher still runs but sends `unavailable`, after two failed USB reads |
| **Readings frozen for 7 min** | No update from the publisher, the PC or the network. The values above are the last received |
| **No UPS readings** · 0 of 9 states present | Nothing was published since Home Assistant started, or the states were removed |

![The same card when no update arrived for seven minutes](images/home-assistant-stale.png)

The firmware runtime estimate is the device's own figure. The tested unit reports 8 s per 1% charge, so 100% always reads about 13 min whatever the load. Use it as a rough lower bound, not a forecast. The status is checked when a reading changes and at the start of every minute, so a resumed publisher can take up to a minute to show as live again.

## 6. Detect stale readings

The states sent through the REST API have no `unique_id` and no device. Home Assistant keeps them unchanged when updates stop. Each identical cycle still refreshes `last_reported`, so the age of the oldest of the nine states shows whether the publisher is alive.

For automations, add [`home-assistant/powercom_ups.yaml`](../home-assistant/powercom_ups.yaml) as a [package](https://www.home-assistant.io/docs/configuration/packages/), check the configuration and restart Home Assistant. It requires Home Assistant 2025.9 or later, the first release whose template entities accept `default_entity_id`, and was tested on 2026.11 and 2026.12. It creates two entities and copies no reading:

| Entity | State |
| --- | --- |
| `sensor.powercom_feed_status` | `ok`, `ups_unreadable`, `stale` or `missing` |
| `binary_sensor.powercom_feed_problem` | `on` unless the status is `ok`, with the status in the `reason` attribute |

Set `prefix` to your entity prefix. Keep `stale_after` at least three times `-IntervalSeconds` plus 30 s, because one failed UPS read skips a cycle. The default of 120 s suits a 30 s interval. After a Home Assistant restart the status is `missing` until the publisher's next successful request. Its retry delay doubles after each error up to 10 minutes, so allow up to 10 minutes.

## 7. Keep one set of UPS entities

The publisher owns exactly `sensor.<prefix>_` plus the nine suffixes in the first table. Repeated cycles and restarts update those same nine entities and never create `_2` copies.

- Run one publisher per UPS, with one prefix. After a test with `powercom_ups_test`, run `-RemoveStates` with that prefix before switching to the default.
- Don't create template or helper sensors that repeat a reading. Use the published entities in cards and automations. The package above only adds the two status entities.
- If you add NUT, a future MQTT discovery version or another integration for the same UPS, stop the publisher and remove its states first. An integration entity that finds the ID taken gets a `_2` suffix.

The card lists other sensors that look like the same UPS: a second `*_power_source` with the options `mains` and `battery`, including `_2` copies, and status or charge sensors of the NUT integration.

## 8. Optional notifications

[`home-assistant/powercom_ups_notifications.yaml`](../home-assistant/powercom_ups_notifications.yaml) is a package with three example automations. They create persistent notifications. Replace the action with your notify service after testing. The automations use the `triggers:`, `conditions:` and `actions:` syntax, which requires Home Assistant 2024.10 or later. The feed alert also needs the status package and therefore 2025.9 or later. They were tested on 2026.11 and 2026.12.

- **UPS on battery** fires on a change from `mains` to `battery`.
- **UPS back on mains** fires on a change from `battery` to `mains` and gives the time on battery.
- **UPS readings unavailable** fires after the feed problem has been on for 15 minutes, longer than the publisher's longest retry delay of 10 minutes. It needs the status package and says that it tells nothing about mains power.

The power alerts need a previous reading at most 120 s old, the same limit as the default `stale_after`. A silent publisher, an unreadable UPS (`unavailable`), a restart of Home Assistant or a publisher that returns after a gap never counts as an outage or a restoration. A change of power source during such a gap therefore produces no power alert. Keep the threshold in line with `stale_after`. To test an alert, set the power source state in **Developer Tools → States** while the publisher is stopped, then remove the test notifications.

## 9. Remove the publisher

If you registered the metrics task, stop and remove it with `.\Set-WatchTask.ps1 -Metrics -Remove`. Stop any foreground loop as well. Remove the card and any packages you added. To delete only the nine states for the configured prefix, verify the destination and prefix again and run the following command **before** changing the configuration or revoking the token.

```powershell
.\Get-UpsMetrics.ps1 -HomeAssistant -RemoveStates
```

Finally, revoke the token in Home Assistant and delete the local token file if no longer needed.
