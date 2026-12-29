"""Render the Home Assistant card in an isolated HA Core with sample readings.

Starts Home Assistant on a loopback port in a temporary directory, posts the
sample states from tests/fixtures/home-assistant-states.json through the REST API
and captures the real frontend with Playwright. Nothing else is contacted.

    python -m pip install homeassistant==2026.12.3 playwright
    python -B tools/screenshots.py --requirements > /tmp/frontend.txt
    python -m pip install -r /tmp/frontend.txt
    python -m playwright install --only-shell chromium
    python -B tools/screenshots.py docs/images

--requirements prints the pinned packages of the integrations the frontend loads.
Without them the page stays on "Loading".
"""

import asyncio
import json
import os
import socket
import sys
import time
import traceback
from pathlib import Path
from tempfile import TemporaryDirectory

from aiohttp import ClientSession
from homeassistant import bootstrap, config, loader
from homeassistant.auth.const import GROUP_ID_ADMIN
from homeassistant.core import HomeAssistant
from homeassistant.util.yaml import load_yaml
from playwright.async_api import async_playwright

ROOT = Path(__file__).resolve().parents[1]
STATES = json.loads((ROOT / "tests/fixtures/home-assistant-states.json").read_text())["reading"]
CARD = load_yaml(str(ROOT / "home-assistant/card.yaml"))


async def render(root, out):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    origin = f"http://127.0.0.1:{port}"
    storage = root / ".storage"
    storage.mkdir()
    (storage / "onboarding").write_text(json.dumps({
        "version": 4, "minor_version": 1, "key": "onboarding",
        "data": {"done": ["user", "core_config", "analytics", "integration"]},
    }))
    (root / "configuration.yaml").write_text(json.dumps({
        "homeassistant": {
            "name": "Home", "time_zone": "UTC", "unit_system": "metric", "latitude": 0,
            "longitude": 0, "elevation": 0, "currency": "EUR", "country": "GB",
            "packages": {"powercom_ups": load_yaml(str(ROOT / "home-assistant/powercom_ups.yaml"))},
        },
        "http": {"server_host": "127.0.0.1", "server_port": port},
        "frontend": {},
    }))
    hass = HomeAssistant(str(root))
    loader.async_setup(hass)
    hass.config.skip_pip = True
    cfg = await config.async_hass_config_yaml(hass)
    assert await bootstrap.async_from_config_dict(cfg, hass)
    await hass.async_start()
    await hass.async_block_till_done()
    try:
        user = await hass.auth.async_create_user("Demo", group_ids=[GROUP_ID_ADMIN])
        refresh = await hass.auth.async_create_refresh_token(user, client_id=origin + "/")
        token = hass.auth.async_create_access_token(refresh)
        headers = {"Authorization": "Bearer " + token}
        async with ClientSession(headers=headers) as session:
            async with session.ws_connect(origin + "/api/websocket") as ws:
                await ws.receive_json()
                await ws.send_json({"type": "auth", "access_token": token})
                assert (await ws.receive_json())["type"] == "auth_ok"
                await ws.send_json({"id": 1, "type": "lovelace/dashboards/create", "url_path": "power-ups",
                                    "title": "UPS", "mode": "storage"})
                assert (await ws.receive_json())["success"]
                await ws.send_json({"id": 2, "type": "lovelace/config/save", "url_path": "power-ups", "config": {
                    "views": [{"title": "UPS", "path": "ups", "type": "panel", "cards": [
                        {"type": "grid", "columns": 1, "square": False, "cards": [CARD]}]}]}})
                assert (await ws.receive_json())["success"]
            for entity_id, body in STATES.items():
                async with session.post(f"{origin}/api/states/{entity_id}", json=body) as res:
                    assert res.status in (200, 201), res.status
        await hass.async_block_till_done()
        tokens = {
            "hassUrl": origin, "clientId": origin + "/", "access_token": token, "token_type": "Bearer",
            "expires_in": 1800, "expires": int(time.time() * 1000) + 1_800_000,
            "refresh_token": refresh.token,
        }
        async with async_playwright() as pw:
            browser = await pw.chromium.launch()
            try:
                for name, mode, frozen in (("home-assistant", "light", 0), ("home-assistant-dark", "dark", 0),
                                           ("home-assistant-stale", "light", 7 * 60 + 20)):
                    if frozen:
                        stamp = time.time() - frozen
                        for entity_id, body in STATES.items():
                            hass.states.async_set(entity_id, body["state"], body["attributes"], timestamp=stamp)
                        await hass.async_block_till_done()
                    page = await browser.new_page(viewport={"width": 460, "height": 900}, color_scheme=mode,
                                                  device_scale_factor=2, locale="en-GB", timezone_id="UTC")
                    settings = json.dumps({"tokens": tokens, "dark": mode == "dark"})
                    await page.add_init_script(
                        "(s => { localStorage.setItem('hassTokens', JSON.stringify(s.tokens));"
                        " localStorage.setItem('selectedTheme', JSON.stringify({theme: 'default', dark: s.dark}));"
                        " localStorage.setItem('dockedSidebar', JSON.stringify('always_hidden')); })(%s)" % settings)
                    await page.goto(origin + "/power-ups/ups")
                    stack = page.locator("hui-vertical-stack-card")
                    try:
                        await stack.wait_for(timeout=20000)
                    except Exception:
                        await page.screenshot(path=str(out / "failed.png"))
                        raise
                    # A fresh instance asks to keep its loopback HTTP settings. Keep them.
                    confirm = page.get_by_role("button", name="Confirm")
                    try:
                        await confirm.click(timeout=4000)
                    except Exception:
                        pass
                    await page.get_by_text("Firmware runtime estimate" if not frozen else "Readings frozen").wait_for()
                    await page.wait_for_timeout(1500)
                    boxes = [await page.locator(card).bounding_box() for card in ("hui-entities-card", "hui-markdown-card")]
                    left, top = min(b["x"] for b in boxes), min(b["y"] for b in boxes)
                    clip = {"x": left, "y": top, "width": max(b["x"] + b["width"] for b in boxes) - left,
                            "height": max(b["y"] + b["height"] for b in boxes) - top}
                    await page.screenshot(path=str(out / f"{name}.png"), clip=clip)
                    print("wrote", out / f"{name}.png")
                    await page.close()
            finally:
                await browser.close()
    finally:
        await hass.async_stop(force=True)


async def main(out):
    code = 0
    with TemporaryDirectory() as directory:
        try:
            await render(Path(directory), out)
        except BaseException:
            traceback.print_exc()
            code = 1
    sys.stdout.flush()
    sys.stderr.flush()
    os._exit(code)  # see tests/test_home_assistant.py


# Integrations whose packages the frontend needs on a fresh configuration.
FRONTEND = ["frontend", "network", "map_tiles", "file_upload", "repairs", "system_log", "config", "http", "auth",
            "onboarding", "conversation", "tts", "ffmpeg", "assist_pipeline", "assist_satellite", "hassio",
            "infrared", "radio_frequency", "camera", "stream"]


def requirements():
    import homeassistant

    components = Path(homeassistant.__file__).parent / "components"
    found = set()
    for name in FRONTEND:
        manifest = components / name / "manifest.json"
        if manifest.is_file():
            found.update(json.loads(manifest.read_text()).get("requirements", []))
    print("\n".join(sorted(found)))


if __name__ == "__main__" and sys.argv[1:] == ["--requirements"]:
    requirements()
elif __name__ == "__main__":
    asyncio.run(main(Path(sys.argv[1]).resolve()))
