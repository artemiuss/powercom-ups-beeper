# Roadmap

- [ ] Collect anonymized reports from additional models.
- [ ] Confirm alarm state transitions on physical hardware before adding another writable PID.
- [ ] Test USB reconnect while the watcher is running.
- [ ] Validate battery runtime, power transitions and recovery on a supervised test unit.
- [ ] Test the publisher against a disposable Home Assistant instance, including token revocation. Restart, repeated cycles and cleanup of the REST states are covered by `tests/test_home_assistant.py` with the v0.3.0 payloads. One live publish with a test prefix was reported to work on 2026-12-29.
- [ ] Run the publisher as a scheduled task for a week and confirm the feed status during sleep, resume and network loss.
- [ ] Check the firmware family before alarm writes. Some 0D9F:0004 units report `2` while muted.
- [ ] Offer MQTT discovery so Home Assistant keeps the sensors and their device across restarts. Remove the REST states before the first discovery message so the entity IDs stay the same, and never publish both ways at once.
