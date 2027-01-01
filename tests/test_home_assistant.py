"""Check the Home Assistant package, card and notification examples in isolated HA Core.

The UPS states are the exact payloads Get-UpsMetrics.ps1 v0.3.0 sends
(tests/fixtures/home-assistant-states.json). They go through the real REST API,
as the publisher does. Run with: python -B tests/test_home_assistant.py
"""

import asyncio
import json
import os
import re
import socket
import sys
import time
import traceback
from datetime import timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
from zoneinfo import ZoneInfo

from aiohttp import ClientSession
from homeassistant import bootstrap, config, loader
from homeassistant.auth.const import GROUP_ID_ADMIN
from homeassistant.const import EVENT_CALL_SERVICE
from homeassistant.core import HomeAssistant, callback
from homeassistant.helpers.template import Template
from homeassistant.util import dt as dt_util
from homeassistant.util.yaml import load_yaml

ROOT = Path(__file__).resolve().parents[1]
HA = ROOT / "home-assistant"
FIXTURE = json.loads((ROOT / "tests/fixtures/home-assistant-states.json").read_text())
READING, UNREADABLE = FIXTURE["reading"], FIXTURE["unreadable"]
SUFFIXES = [
    "battery_charge", "battery_runtime", "battery_voltage", "input_voltage",
    "input_frequency", "output_voltage", "load", "power_source", "beeper",
]
NINE = ["sensor.powercom_ups_" + s for s in SUFFIXES]
SOURCE = "sensor.powercom_ups_power_source"
STATUS = "sensor.powercom_feed_status"
PROBLEM = "binary_sensor.powercom_feed_problem"
STALE_AFTER = 120
# Home Assistant's time zone differs from the process zone, so a template that
# uses the process zone shows the wrong time in a notification.
HA_TIME_ZONE = "Europe/Kyiv"
os.environ["TZ"] = "America/New_York"
time.tzset()


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def files():
    """Static checks: the files only use what v0.3.0 publishes and never copy a reading."""
    check(sorted(READING) == sorted(NINE) == sorted(UNREADABLE), "fixture has the nine v0.3.0 states")
    check(all(v["state"] == "unavailable" for v in UNREADABLE.values()), "unreadable fixture")
    package = load_yaml(str(HA / "powercom_ups.yaml"))
    (section,) = package["template"]
    check(section["variables"] == {"prefix": "powercom_ups", "stale_after": STALE_AFTER}, "package defaults")
    ids = [e["default_entity_id"] for kind in ("sensor", "binary_sensor") for e in section[kind]]
    check(ids == [STATUS, PROBLEM], ids)
    for entity in section["sensor"] + section["binary_sensor"]:
        check(entity["unique_id"] == entity["default_entity_id"].split(".")[1], "unique_id matches the entity ID")
        check("unit_of_measurement" not in entity and "state_class" not in entity, "no measurement copies")
    for entity_id in ids:
        check(not entity_id.startswith("sensor.powercom_ups_"), "helpers stay outside the publisher's prefix")
    card = load_yaml(str(HA / "card.yaml"))
    rows, markdown = card["cards"]
    used = [row["entity"] for row in rows["entities"]]
    check(set(used) <= set(READING), "card rows use published entity IDs")
    check(len(set(used)) == len(used) == 8, "eight rows, no duplicates")
    check(markdown["type"] == "markdown" and "stale_after = %d" % STALE_AFTER in markdown["content"], "card threshold")
    names = {k: v["attributes"]["unit_of_measurement"] for k, v in READING.items() if "unit_of_measurement" in v["attributes"]}
    check(names["sensor.powercom_ups_battery_runtime"] == "s", "runtime is in seconds")
    for kind, text in (("power", "trigger.from_state.last_reported"), ("feed", "binary_sensor.powercom_feed_problem")):
        check(text in (HA / "powercom_ups_notifications.yaml").read_text(), kind)
    # The power alerts treat a reading as live exactly when the status does: up to stale_after seconds old.
    check("total_seconds() > stale_after" in section["sensor"][0]["state"], "status threshold")
    check("{%- elif age > stale_after -%}" in markdown["content"], "card threshold")
    automations = load_yaml(str(HA / "powercom_ups_notifications.yaml"))["automation"]
    for automation in automations[:2]:
        (condition,) = automation["conditions"]
        match = re.fullmatch(r"\{\{ \(now\(\) - trigger\.from_state\.last_reported\)\.total_seconds\(\) <= (\d+) \}\}",
                             condition["value_template"])
        check(match and int(match.group(1)) == section["variables"]["stale_after"], automation["id"])
    # Longer than the publisher's 600 s maximum backoff, so one retry delay alone never alerts.
    check(automations[2]["triggers"][0]["for"] == {"minutes": 15}, "feed alert waits 15 minutes")
    print("PASS static checks of package, card and notification examples")


def prepare(root, port):
    package = load_yaml(str(HA / "powercom_ups.yaml"))
    test = json.loads(json.dumps(package))
    test["template"][0]["variables"]["prefix"] = "powercom_ups_test"
    for entity in test["template"][0]["sensor"] + test["template"][0]["binary_sensor"]:
        entity["unique_id"] += "_test"
        entity["default_entity_id"] += "_test"
        entity["name"] += " test"
    test["template"][0]["binary_sensor"][0]["state"] = test["template"][0]["binary_sensor"][0]["state"].replace(STATUS, STATUS + "_test")
    (root / "configuration.yaml").write_text(json.dumps({
        "homeassistant": {
            "name": "Test", "time_zone": HA_TIME_ZONE, "unit_system": "metric",
            "latitude": 0, "longitude": 0, "elevation": 0, "currency": "EUR",
            "packages": {
                "powercom_ups": package,
                "powercom_ups_test": test,
                "powercom_ups_notifications": load_yaml(str(HA / "powercom_ups_notifications.yaml")),
            },
        },
        "http": {"server_host": "127.0.0.1", "server_port": port},
        "api": {},
    }))


class Instance:
    """One HA Core run on a loopback port with an admin token and a service call recorder."""

    def __init__(self, root, port):
        self.root, self.port, self.calls = root, port, []
        self.origin = f"http://127.0.0.1:{port}"

    async def __aenter__(self):
        hass = self.hass = HomeAssistant(str(self.root))
        loader.async_setup(hass)
        hass.config.skip_pip = True
        cfg = await config.async_hass_config_yaml(hass)
        assert await bootstrap.async_from_config_dict(cfg, hass)
        await hass.async_start()
        await hass.async_block_till_done()
        for domain in ("http", "api", "template", "automation"):
            check(domain in hass.config.components, domain)
        user = await hass.auth.async_create_system_user("Publisher", group_ids=[GROUP_ID_ADMIN])
        token = hass.auth.async_create_access_token(await hass.auth.async_create_refresh_token(user))
        self.session = ClientSession(headers={"Authorization": "Bearer " + token})

        @callback
        def record(event):
            data = event.data
            if data["domain"] == "persistent_notification":
                self.calls.append((data["service"], dict(data.get("service_data", {}))))

        hass.bus.async_listen(EVENT_CALL_SERVICE, record)
        return self

    async def __aexit__(self, *exc):
        await self.session.close()
        await self.hass.async_stop(force=True)

    async def publish(self, states, prefix="powercom_ups"):
        """POST /api/states/<entity_id> with the publisher's JSON, one request per state."""
        codes = []
        for entity_id, body in states.items():
            entity_id = entity_id.replace("sensor.powercom_ups_", f"sensor.{prefix}_")
            async with self.session.post(f"{self.origin}/api/states/{entity_id}", json=body) as res:
                codes.append(res.status)
        await self.hass.async_block_till_done()
        return codes

    async def remove(self, prefix="powercom_ups"):
        """DELETE /api/states/<entity_id>, as -RemoveStates does."""
        for suffix in SUFFIXES:
            async with self.session.delete(f"{self.origin}/api/states/sensor.{prefix}_{suffix}") as res:
                check(res.status in (200, 404), res.status)
        await self.hass.async_block_till_done()

    async def status(self, entity_id=STATUS, at=None):
        """Re-evaluate the status sensor, optionally at a later wall-clock time."""
        with patch.object(dt_util, "now", return_value=at or dt_util.now()):
            await self.hass.services.async_call(
                "homeassistant", "update_entity", {"entity_id": entity_id}, blocking=True)
            await self.hass.async_block_till_done()
        return self.hass.states.get(entity_id).state

    def card(self, at=None):
        markdown = load_yaml(str(HA / "card.yaml"))["cards"][1]["content"]
        with patch.object(dt_util, "now", return_value=at or dt_util.now()):
            return Template(markdown, self.hass).async_render(parse_result=False)

    def prefixed(self, prefix="powercom_ups"):
        return sorted(s.entity_id for s in self.hass.states.async_all("sensor") if s.entity_id.startswith(f"sensor.{prefix}_"))


async def scenarios(ha):
    hass = ha.hass
    check(await ha.status() == "missing" and hass.states.is_state(PROBLEM, "on"), "nothing published yet")
    check("**No UPS readings** · 0 of 9" in ha.card(), ha.card())

    # First publish creates the nine states (201). They match the payload exactly.
    check(await ha.publish(READING) == [201] * 9, "states created")
    for entity_id, body in READING.items():
        state = hass.states.get(entity_id)
        check(state.state == body["state"] and dict(state.attributes) == body["attributes"], entity_id)
    check(await ha.status() == "ok" and hass.states.is_state(PROBLEM, "off"), "fresh readings")
    text = ha.card()
    check(text.startswith("**Live** · Updated ") and "| Firmware runtime estimate | 13 min |" in text, text)
    check("8 s per 1% charge and ignores the load" in text and "duplicate" not in text, text)
    print("PASS v0.3.0 payloads through the REST API, status ok, card runtime 13 min")

    # A repeated identical cycle updates the same nine entities: last_reported moves, last_updated stays.
    before = {e: (hass.states.get(e).last_updated, hass.states.get(e).last_reported) for e in NINE}
    await asyncio.sleep(0.05)
    check(await ha.publish(READING) == [200] * 9, "states updated in place")
    for e in NINE:
        after = hass.states.get(e)
        check(after.last_updated == before[e][0], "identical cycle keeps last_updated")
        check(after.last_reported > before[e][1], "identical cycle advances last_reported")
    check(ha.prefixed() == sorted(NINE), ha.prefixed())
    print("PASS repeated cycles keep exactly nine entities and refresh last_reported")

    # Silence: the publisher, PC or network stopped. Values stay but the status turns stale.
    now = dt_util.now()
    check(await ha.status(at=now + timedelta(seconds=STALE_AFTER - 10)) == "ok", "within the threshold")
    later = now + timedelta(seconds=STALE_AFTER + 30)
    check(await ha.status(at=later) == "stale" and hass.states.is_state(PROBLEM, "on"), "silence")
    check(hass.states.get(PROBLEM).attributes["reason"] == "stale", "problem reason")
    check(ha.card(at=later).startswith("**Readings frozen for 2 min** · The publisher, PC or network stopped."), ha.card(at=later))
    check(ha.card(at=now + timedelta(hours=3, minutes=5)).startswith("**Readings frozen for 3 h 05 min**"), "long silence")
    check(hass.states.is_state("sensor.powercom_ups_battery_charge", "100"), "the last values remain")
    # A partial cycle (one request failed) leaves the later states old: the oldest one counts.
    hass.states.async_set("sensor.powercom_ups_beeper", "muted", READING["sensor.powercom_ups_beeper"]["attributes"],
                          timestamp=(now - timedelta(seconds=STALE_AFTER + 30)).timestamp())
    check(await ha.status() == "stale", "the oldest state decides")
    await ha.publish(READING)
    check(await ha.status() == "ok", "publisher resumed")
    print("PASS silence and partial cycles are stale, resumed cycles are ok")

    # UPS not readable: the publisher still runs and sends unavailable after two failed reads.
    await ha.publish(UNREADABLE)
    check(await ha.status() == "ups_unreadable" and hass.states.get(PROBLEM).attributes["reason"] == "ups_unreadable", "unreadable")
    check(ha.card().startswith("**UPS not readable** · The publisher is running"), ha.card())
    check(await ha.status(at=dt_util.now() + timedelta(seconds=STALE_AFTER + 30)) == "stale", "unreadable then silent")
    await ha.publish(READING)
    check(await ha.status() == "ok", "readable again")
    # A UPS that opens but fails every report: tests/metrics.ps1 checks that the loop sends exactly this.
    for cycle, name in enumerate(FIXTURE["failed_reads"]):
        if name:
            await ha.publish(FIXTURE[name])
        expected = ("ok", "off") if cycle == 0 else ("ups_unreadable", "on")
        got = (await ha.status(), hass.states.get(PROBLEM).state)
        check(got == expected, f"failed read {cycle + 1}: {got}, card {ha.card()[:40]!r}")
    check(ha.card().startswith("**UPS not readable**"), ha.card())
    await ha.publish(READING)
    check(await ha.status() == "ok", "readable after failed reads")
    # v0.3.0 sends unknown when the power source cannot be decoded. That is a reading, not a fault.
    unknown = {SOURCE: {"state": "unknown", "attributes": READING[SOURCE]["attributes"] | {"ups_status": "", "flags": "?"}}}
    await ha.publish(unknown)
    check(await ha.status() == "ok" and ha.card().startswith("**Live**"), "unknown power source")
    await ha.publish(READING)
    print("PASS unreadable UPS is told apart from a silent publisher")

    # Duplicates: a second prefix (here the test prefix) or another integration for the same UPS.
    await ha.publish(READING, prefix="powercom_ups_test")
    check(await ha.status(STATUS + "_test") == "ok", "test prefix has its own status")
    text = ha.card()
    check("**Possible duplicate UPS sensors** · sensor.powercom_ups_test_power_source." in text, text)
    check(len(ha.prefixed()) == 18, "the default prefix also matches the test prefix")
    await ha.remove(prefix="powercom_ups_test")
    check(await ha.status(STATUS + "_test") == "missing" and "duplicate" not in ha.card(), "test states removed")
    check(ha.prefixed() == sorted(NINE), "removal leaves the default set")
    hass.states.async_set("sensor.powercom_ups_power_source_2", "mains", READING[SOURCE]["attributes"])
    check("sensor.powercom_ups_power_source_2" in ha.card(), "an _2 entity is reported")
    hass.states.async_remove("sensor.powercom_ups_power_source_2")
    print("PASS a second publisher set is flagged and -RemoveStates clears it")

    # Partial removal and full removal.
    async with ha.session.delete(f"{ha.origin}/api/states/sensor.powercom_ups_load") as res:
        check(res.status == 200, res.status)
    await hass.async_block_till_done()
    check(await ha.status() == "missing" and "8 of 9 states present" in ha.card(), "one state missing")
    await ha.remove()
    check(await ha.status() == "missing" and ha.prefixed() == [], "all removed")
    print("PASS removed states report missing")


async def unforced(ha):
    """Without a state change, HA's own minute tick must turn the status stale."""
    hass = ha.hass
    await ha.publish(READING)
    check(hass.states.is_state(STATUS, "ok") and hass.states.is_state(PROBLEM, "off"), "status follows a publish")
    now = dt_util.utcnow()
    to_tick = 60 - now.second - now.microsecond / 1e6
    if to_tick < 10:  # too close to a tick: start after it
        await asyncio.sleep(to_tick + 1)
        await hass.async_block_till_done()
        now = dt_util.utcnow()
        to_tick = 60 - now.second - now.microsecond / 1e6
    # Readings that turn older than stale_after just after the next minute starts.
    age = STALE_AFTER + 1 - to_tick
    for entity_id, body in READING.items():
        hass.states.async_remove(entity_id)
        hass.states.async_set(entity_id, body["state"], body["attributes"], timestamp=now.timestamp() - age)
    await hass.async_block_till_done()
    check(hass.states.is_state(STATUS, "ok"), "still within the threshold")
    await asyncio.sleep(to_tick + 3)
    await hass.async_block_till_done()
    check(hass.states.is_state(STATUS, "stale") and hass.states.is_state(PROBLEM, "on"), hass.states.get(STATUS))
    # An identical cycle changes no state, only last_reported. The next minute tick
    # (forced here) clears the status.
    await ha.publish(READING)
    check(await ha.status() == "ok", "a new cycle recovers by the next check")
    print("PASS the status turns stale on its own at the next minute")


async def notifications(ha):
    hass, calls = ha.hass, ha.calls
    check(all(hass.states.is_state(a, "on") for a in (
        "automation.powercom_ups_on_battery", "automation.powercom_ups_mains_restored",
        "automation.powercom_ups_readings_unavailable")), "notification examples loaded")
    battery = {SOURCE: {"state": "battery", "attributes": READING[SOURCE]["attributes"] | {"ups_status": "OB DISCHRG", "flags": "10001000"}}}
    mains = {SOURCE: READING[SOURCE]}

    async def step(states, expect, label):
        calls.clear()
        await ha.publish(states)
        got = [c[1]["title"] for c in calls if c[0] == "create"]
        check(got == expect, f"{label}: {got}")
        return calls[0][1]["message"] if calls else ""

    def local_time():
        """HH:MM of the change in Home Assistant's time zone, checked to differ from the process zone."""
        changed = hass.states.get(SOURCE).last_changed
        check(changed.astimezone().utcoffset() != changed.astimezone(ZoneInfo(HA_TIME_ZONE)).utcoffset(), "zones differ")
        return changed.astimezone(ZoneInfo(HA_TIME_ZONE)).strftime("%H:%M")

    await ha.publish(READING)
    message = await step(battery, ["UPS on battery"], "live outage")
    check(f"failed at {local_time()}. Battery 100%, load 11%." in message, message)
    message = await step(mains, ["UPS back on mains"], "live return")
    check(f"returned at {local_time()} after 1 min on battery. Battery 100%." in message, message)
    # Not readable is not an outage, and the return from it is not a restoration.
    await step(UNREADABLE, [], "unreadable")
    await step(battery, [], "unavailable to battery")
    await step(UNREADABLE, [], "battery to unavailable")
    await step(mains, [], "unavailable to mains")
    # A publisher returning after silence reports a change it did not see live.
    old = (dt_util.now() - timedelta(minutes=10)).timestamp()
    hass.states.async_set(SOURCE, "mains", READING[SOURCE]["attributes"], timestamp=old)
    await step(battery, [], "change after silence")
    hass.states.async_set(SOURCE, "battery", battery[SOURCE]["attributes"], timestamp=old)
    await step(mains, [], "return after silence")
    # After a Home Assistant restart the first state has no previous state.
    hass.states.async_remove(SOURCE)
    await step(battery, [], "first state after restart")
    await step(mains, ["UPS back on mains"], "a live return after that")
    # At the boundary the alerts agree with the status: a reading exactly stale_after seconds old is live.
    base = dt_util.now().replace(microsecond=0) - timedelta(minutes=5)
    for age, expect in ((STALE_AFTER, ["UPS on battery"]), (STALE_AFTER + 1, [])):
        hass.states.async_set(SOURCE, "mains", READING[SOURCE]["attributes"], timestamp=base.timestamp())
        await hass.async_block_till_done()
        calls.clear()
        with patch.object(dt_util, "now", return_value=base + timedelta(seconds=age)):
            hass.states.async_set(SOURCE, "battery", battery[SOURCE]["attributes"])
            await hass.async_block_till_done()
        got = [c[1]["title"] for c in calls if c[0] == "create"]
        check(got == expect, f"previous reading {age} s old: {got}")
    # The feed alert explains each reason and never mentions an outage as fact.
    automation = load_yaml(str(HA / "powercom_ups_notifications.yaml"))["automation"][2]
    source = automation["actions"][0]["data"]["message"]
    for reason, text in (("ups_unreadable", "cannot read the UPS"), ("stale", "No update from the publisher"),
                         ("missing", "states are missing")):
        hass.states.async_set(PROBLEM, "on", {"reason": reason})
        rendered = Template(source, hass).async_render(parse_result=False)
        check(text in rendered and rendered.endswith("This says nothing about mains power."), rendered)
    await ha.status()
    print("PASS power alerts fire only on live mains and battery changes")


async def main():
    # Exit directly: on Python 3.14.4, asyncio.run can crash while cancelling the
    # tasks that two stopped HA instances leave behind, after every check has run.
    code = 0
    with TemporaryDirectory() as directory:
        try:
            await run(Path(directory))
            print("Home Assistant checks passed")
        except BaseException:
            traceback.print_exc()
            code = 1
    sys.stdout.flush()
    sys.stderr.flush()
    os._exit(code)


async def run(root):
    files()
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    prepare(root, port)
    async with Instance(root, port) as ha:
        await scenarios(ha)
        await unforced(ha)
        await notifications(ha)
        await ha.publish(READING)
        check(ha.prefixed() == sorted(NINE), "before restart")
    # REST states are not restored after a restart. The publisher's next cycle creates them again.
    async with Instance(root, port) as ha:
        check(ha.prefixed() == [] and await ha.status() == "missing", "states are gone after a restart")
        check(await ha.publish(READING) == [201] * 9 and await ha.status() == "ok", "next cycle")
        check(ha.prefixed() == sorted(NINE), "no _2 entities after a restart")
        from homeassistant.helpers import entity_registry as er
        entries = er.async_get(ha.hass).entities
        check(not [e for e in entries if e.startswith("sensor.powercom_ups_")], "published states have no registry entries")
        check(entries.get(STATUS) and entries.get(PROBLEM), "helpers are registered once")
    print("PASS restart: the next cycle recreates the same nine entities")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Enable assertions")
    asyncio.run(main())
