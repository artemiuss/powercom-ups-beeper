# Roadmap

- [ ] Collect anonymized reports from additional models.
- [ ] Confirm alarm state transitions on physical hardware before adding another writable PID.
- [ ] Test USB reconnect while the watcher is running.
- [ ] Validate battery runtime, power transitions and recovery on a supervised test unit.
- [ ] Test the publisher against a disposable Home Assistant instance, including restart, token revocation and cleanup.
- [ ] Check the firmware family before alarm writes. Some 0D9F:0004 units report `2` while muted.
- [ ] Offer MQTT discovery so Home Assistant keeps the sensors and their device across restarts.
