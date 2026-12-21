from __future__ import annotations

import asyncio
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace
import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.hardware.gpio_pi import RaspberryPiHardwareDriver
from app.main import create_app
from app.services import audio_alarm_service


def make_test_settings(tmp_path, require_cf: bool = False) -> Settings:
    return Settings(
        hardware_mode="mock",
        database_path=str(tmp_path / "test_home.db"),
        api_key="test-secret-key",
        require_cf_access=require_cf,
        cf_expected_client_id="cf-client-123" if require_cf else "",
        alarm_relay_id=4,
        alarm_default_snooze_minutes=5,
        aux_alarm_enabled=True,
        aux_alarm_dry_run=True,
        dvr_config_path=str(tmp_path / "dvr_config.yaml"),
        version_file_path=str(tmp_path / "VERSION"),
        update_dry_run=True,
        firebase_credentials_path="",
    )


HEADERS = {"X-API-Key": "test-secret-key"}


def test_health_and_auth_enforcement(tmp_path):
    app = create_app(make_test_settings(tmp_path, require_cf=True))
    with TestClient(app) as client:
        # Health is public for Cloudflare Tunnel probe
        res = client.get("/health")
        assert res.status_code == 200
        assert res.json()["hardware_driver"] == "mock_gpio"

        # Missing API key -> 401
        assert client.get("/api/state").status_code == 401

        # API key without Cloudflare Access header when required -> 403
        assert client.get("/api/state", headers=HEADERS).status_code == 403

        # Wrong CF Client ID -> 403
        res_bad_cf = client.get(
            "/api/state",
            headers={**HEADERS, "CF-Access-Client-Id": "wrong-id"},
        )
        assert res_bad_cf.status_code == 403

        # Valid API key + CF Access header -> 200
        res_ok = client.get(
            "/api/state",
            headers={**HEADERS, "CF-Access-Client-Id": "cf-client-123"},
        )
        assert res_ok.status_code == 200
        data = res_ok.json()
        assert len(data["relays"]) == 4
        assert data["relays"][3]["is_alarm_relay"] is True


def test_kiosk_gpio_diagram_is_served_with_original_bytes(tmp_path, monkeypatch):
    url = "/kiosk/gpio-pinout.png"
    diagram = Path(__file__).resolve().parents[1] / "app/static/kiosk/gpio-pinout.png"
    with TestClient(create_app(make_test_settings(tmp_path))) as client:
        response = client.get(url)
        assert response.status_code == 200
        assert response.headers["content-type"] == "image/png"
        assert response.content == diagram.read_bytes()

    monkeypatch.setattr("app.main.__file__", str(tmp_path / "main.py"))
    with TestClient(create_app(make_test_settings(tmp_path))) as client:
        assert client.get(url).status_code == 404


def test_four_relay_control_and_rename(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Turn Relay 1 ON
        res = client.post("/api/relays/1", json={"is_on": True}, headers=HEADERS)
        assert res.status_code == 200
        assert res.json()["is_on"] is True

        # Rename Relay 2
        res_name = client.patch("/api/relays/2/name", json={"name": "Porch Lamp"}, headers=HEADERS)
        assert res_name.status_code == 200
        assert res_name.json()["name"] == "Porch Lamp"

        # Turn Relay 1 OFF
        res_off = client.post("/api/relays/1", json={"is_on": False}, headers=HEADERS)
        assert res_off.status_code == 200
        assert res_off.json()["is_on"] is False


def test_alarm_trigger_snooze_and_dismiss_linked_with_relay_4(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Trigger alarm -> Relay 4 turns ON
        res_trig = client.post(
            "/api/alarm/trigger",
            json={"source": "manual", "message": "Emergency check"},
            headers=HEADERS,
        )
        assert res_trig.status_code == 200
        assert res_trig.json()["phase"] == "triggered"

        relays = client.get("/api/relays", headers=HEADERS).json()
        assert relays[3]["id"] == 4
        assert relays[3]["is_on"] is True

        # Snooze alarm -> Relay 4 turns OFF and phase becomes SNOOZED
        res_snooze = client.post(
            "/api/alarm/snooze",
            json={"minutes": 5, "actor": "father_phone"},
            headers=HEADERS,
        )
        assert res_snooze.status_code == 200
        assert res_snooze.json()["phase"] == "snoozed"
        assert res_snooze.json()["snooze_count"] == 1
        assert res_snooze.json()["snoozed_until"] is not None

        relays = client.get("/api/relays", headers=HEADERS).json()
        assert relays[3]["is_on"] is False

        # Dismiss/Close alarm -> Relay 4 stays OFF and phase becomes IDLE
        res_dismiss = client.post(
            "/api/alarm/dismiss",
            json={"actor": "father_phone"},
            headers=HEADERS,
        )
        assert res_dismiss.status_code == 200
        assert res_dismiss.json()["phase"] == "idle"
        assert res_dismiss.json()["snoozed_until"] is None

        # Trigger again, then turn Relay 4 OFF manually -> should dismiss alarm cleanly
        client.post("/api/alarm/trigger", json={"source": "manual", "message": "Test 2"}, headers=HEADERS)
        client.post("/api/relays/4", json={"is_on": False}, headers=HEADERS)
        alarm = client.get("/api/alarm", headers=HEADERS).json()
        assert alarm["phase"] == "idle"


def test_alarm_snooze_auto_retriggers(tmp_path):
    """Verify the async snooze timer actually re-energizes Relay 4 when snooze expires."""
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        rt = app.state.runtime

        async def run_fast_snooze():
            await rt.alarm_service.trigger("test", "Door opened")
            assert rt.relay_service.get_relay(4).is_on is True

            await rt.alarm_service.snooze(minutes=1, actor="tester", _override_seconds=0.12)
            assert rt.alarm_service.get_state().phase.value == "snoozed"
            assert rt.relay_service.get_relay(4).is_on is False

            await asyncio.sleep(0.22)
            assert rt.alarm_service.get_state().phase.value == "triggered"
            assert rt.relay_service.get_relay(4).is_on is True

            await rt.alarm_service.dismiss(actor="tester")
            assert rt.alarm_service.get_state().phase.value == "idle"
            assert rt.relay_service.get_relay(4).is_on is False

        asyncio.run(run_fast_snooze())


def test_sensor_input_triggers_alarm_only_when_armed(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Initially sensors are disarmed -> simulating trigger should NOT fire alarm
        res_sim1 = client.post(
            "/api/sensors/sensor_door_main/simulate",
            json={"triggered": True},
            headers=HEADERS,
        )
        assert res_sim1.status_code == 200
        assert res_sim1.json()["triggered"] is True
        assert client.get("/api/alarm", headers=HEADERS).json()["phase"] == "idle"

        # Reset sensor and arm it
        client.post("/api/sensors/sensor_door_main/simulate", json={"triggered": False}, headers=HEADERS)
        res_arm = client.patch(
            "/api/sensors/sensor_door_main",
            json={"armed": True, "triggers_alarm": True},
            headers=HEADERS,
        )
        assert res_arm.status_code == 200
        assert res_arm.json()["armed"] is True

        # Trigger armed sensor -> Alarm fires and Relay 4 turns ON!
        client.post("/api/sensors/sensor_door_main/simulate", json={"triggered": True}, headers=HEADERS)
        alarm = client.get("/api/alarm", headers=HEADERS).json()
        assert alarm["phase"] == "triggered"
        assert "sensor_door_main" in alarm["source"]
        assert client.get("/api/relays", headers=HEADERS).json()[3]["is_on"] is True


def test_websocket_snapshot_and_live_broadcast(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        with client.websocket_connect("/ws", headers=HEADERS) as ws:
            initial = ws.receive_json()
            assert initial["type"] == "snapshot"
            assert len(initial["data"]["relays"]) == 4

            # Trigger alarm via REST and confirm WebSocket receives broadcast
            client.post(
                "/api/alarm/trigger",
                json={"source": "ws_test", "message": "Live test"},
                headers=HEADERS,
            )
            evt = ws.receive_json()
            assert evt["type"] == "alarm_triggered"
            assert evt["data"]["alarm"]["phase"] == "triggered"
            assert evt["data"]["relays"][3]["is_on"] is True


def test_sensor_create_remove_and_restart(tmp_path):
    settings = make_test_settings(tmp_path)
    app = create_app(settings)
    with TestClient(app) as client:
        path = "/api/v1/sensors"
        assert client.get(f"{path}/options").status_code == 401
        options = client.get(f"{path}/options", headers=HEADERS).json()
        assert 24 in options["available_pins"]
        assert 17 not in options["available_pins"]
        assert 5 not in options["available_pins"]
        request = {"name": " Workshop door ", "pin": 24, "sensor_type": "door"}
        assert client.post(path, json=request).status_code == 401
        assert client.post(path, json={**request, "name": "  "}, headers=HEADERS).status_code == 422
        assert client.post(path, json={**request, "pin": 17}, headers=HEADERS).status_code == 409

        with client.websocket_connect("/ws", headers=HEADERS) as ws:
            ws.receive_json()
            result = client.post(path, json=request, headers=HEADERS)
            assert result.status_code == 201
            sensor = result.json()
            assert sensor["name"] == "Workshop door"
            assert sensor["armed"] is False
            assert sensor in ws.receive_json()["data"]["sensors"]

        assert client.post(path, json=request, headers=HEADERS).status_code == 409
        sensor_id = sensor["id"]
        report = client.post(f"/api/sensors/{sensor_id}/simulate", json={"triggered": True}, headers=HEADERS)
        assert report.json()["triggered"] is True
        assert client.get("/api/alarm", headers=HEADERS).json()["phase"] == "idle"
        assert client.delete(f"{path}/sensor_door_main").status_code == 401
        assert client.delete(f"{path}/sensor_door_main", headers=HEADERS).status_code == 204

    with TestClient(create_app(settings)) as client:
        snapshot = client.get("/api/state", headers=HEADERS).json()
        ids = {entry["id"] for entry in snapshot["sensors"]}
        assert sensor_id in ids
        assert "sensor_door_main" not in ids
        assert {event["action"] for event in snapshot["recent_events"]} >= {"added", "removed"}

        with client.websocket_connect("/ws", headers=HEADERS) as ws:
            ws.receive_json()
            removal = client.delete(f"{path}/{sensor_id}", headers=HEADERS)
            assert removal.status_code == 204 and removal.content == b""
            assert all(item["id"] != sensor_id for item in ws.receive_json()["data"]["sensors"])
        assert client.delete(f"{path}/{sensor_id}", headers=HEADERS).status_code == 204
        assert client.post(
            f"/api/sensors/{sensor_id}/simulate", json={"triggered": True}, headers=HEADERS
        ).status_code == 404
        assert client.post(path, json=request, headers=HEADERS).status_code == 201


def test_sensor_hardware_failure_keeps_database_and_monitoring_consistent(tmp_path, monkeypatch):
    app = create_app(make_test_settings(tmp_path))
    path = "/api/v1/sensors"
    payload = {"name": "Workshop door", "pin": 24}
    with TestClient(app) as client:
        driver = app.state.runtime.hardware
        start = driver.setup_sensor

        def cannot_start(*args, **kwargs):
            start(*args, **kwargs)
            raise RuntimeError("GPIO input failed")

        with monkeypatch.context() as patches:
            patches.setattr(driver, "setup_sensor", cannot_start)
            assert client.post(path, json=payload, headers=HEADERS).status_code == 503
        assert 24 in client.get(f"{path}/options", headers=HEADERS).json()["available_pins"]
        assert len(driver._sensors) == 4

        def cannot_save(_sensor):
            raise RuntimeError("Storage unavailable")

        with monkeypatch.context() as patches:
            patches.setattr(app.state.runtime.db, "add_sensor", cannot_save)
            with pytest.raises(RuntimeError, match="Storage unavailable"):
                client.post(path, json=payload, headers=HEADERS)
        assert len(driver._sensors) == 4
        added = client.post(path, json=payload, headers=HEADERS).json()

        with monkeypatch.context() as patches:
            patches.setattr(app.state.runtime.db, "remove_sensor", cannot_save)
            with pytest.raises(RuntimeError, match="Storage unavailable"):
                client.delete(f"{path}/{added['id']}", headers=HEADERS)
        assert driver.read_sensor(added["id"]) is False
        assert client.delete(f"{path}/{added['id']}", headers=HEADERS).status_code == 204


def test_sensor_removal_discards_an_alarm_waiting_for_its_turn(tmp_path, monkeypatch):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        rt = app.state.runtime
        sensor = rt.sensor_manager.get_sensor("sensor_door_main")
        client.patch(f"/api/sensors/{sensor.id}", json={"armed": True}, headers=HEADERS)

        async def remove_while_alert_waits():
            queued = asyncio.Event()
            trigger = rt.alarm_service.trigger

            async def observed_trigger(*args, **kwargs):
                queued.set()
                return await trigger(*args, **kwargs)

            monkeypatch.setattr(rt.alarm_service, "trigger", observed_trigger)
            async with rt.alarm_service._lock:
                pending = asyncio.create_task(rt.sensor_manager.simulate(sensor.id, True))
                await asyncio.wait_for(queued.wait(), timeout=1)
                await asyncio.wait_for(rt.sensor_manager.remove_sensor(sensor.id), timeout=1)
            await pending
            await rt.sensor_manager._process_sensor_change(sensor.id, True)

        client.portal.call(remove_while_alert_waits)
        assert client.get("/api/alarm", headers=HEADERS).json()["phase"] == "idle"


def test_sensor_defaults_migration_keeps_existing_sensor_settings(tmp_path):
    settings = make_test_settings(tmp_path)
    path = "/api/sensors/sensor_door_main"
    with TestClient(create_app(settings)) as client:
        assert client.patch(path, json={"name": "Patio sensor", "armed": True}, headers=HEADERS).status_code == 200
    with sqlite3.connect(settings.database_path) as connection:
        connection.execute("DELETE FROM app_settings WHERE key = 'sensor_defaults_seeded'")

    settings.sensors_enabled = False
    with TestClient(create_app(settings)) as client:
        sensors = client.get("/api/sensors", headers=HEADERS).json()
        door = next(sensor for sensor in sensors if sensor["id"] == "sensor_door_main")
        assert door["name"] == "Patio sensor" and door["armed"] is True
        options = client.get("/api/v1/sensors/options", headers=HEADERS).json()
        assert options == {"enabled": False, "available_pins": []}
        assert client.post("/api/v1/sensors", json={"name": "Spare", "pin": 24}, headers=HEADERS).status_code == 503


def test_pi_driver_releases_gpio_input_and_ignores_repeated_removal(monkeypatch):
    class InputDevice:
        def __init__(self, pin, pull_up, bounce_time):
            self.pull_up = pull_up
            self.is_active = False
            self.closed = False

        def close(self):
            self.closed = True
            self.when_activated = None
            self.when_deactivated = None

    monkeypatch.setitem(sys.modules, "gpiozero", SimpleNamespace(
        DigitalInputDevice=InputDevice, OutputDevice=object,
    ))
    driver = RaspberryPiHardwareDriver()
    changes = []
    driver.setup_sensor("door", 24, True, False, 300, lambda key, active: changes.append((key, active)))
    device = driver._sensors["door"]
    assert driver.read_sensor("door") is False
    device.is_active = True
    device.when_activated()
    assert changes == [("door", True)]

    driver.remove_sensor("door")
    driver.remove_sensor("door")
    assert device.closed is True
    assert device.when_activated is None
    with pytest.raises(KeyError):
        driver.read_sensor("door")


def test_device_fcm_registration(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        res = client.post(
            "/api/devices/register",
            json={
                "token": "fcm-sample-device-token-1234567890",
                "platform": "android",
                "device_name": "Father Pixel",
            },
            headers=HEADERS,
        )
        assert res.status_code == 200
        assert res.json()["status"] == "registered"


def test_aux_audio_alarm_synced_with_trigger_snooze_and_dismiss(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Initially idle & not playing
        aux = client.get("/api/aux-alarm", headers=HEADERS).json()
        assert aux["enabled"] is True
        assert aux["is_playing"] is False

        # Trigger alarm -> AUX audio starts playing alongside Relay 4
        client.post(
            "/api/alarm/trigger",
            json={"source": "manual", "message": "AUX siren check"},
            headers=HEADERS,
        )
        aux = client.get("/api/aux-alarm", headers=HEADERS).json()
        assert aux["is_playing"] is True

        # Snooze -> AUX audio stops immediately
        client.post("/api/alarm/snooze", json={"minutes": 5}, headers=HEADERS)
        aux = client.get("/api/aux-alarm", headers=HEADERS).json()
        assert aux["is_playing"] is False

        # Re-trigger, then disable AUX via PATCH -> AUX stops while alarm stays active
        client.post("/api/alarm/trigger", json={"source": "manual", "message": "Again"}, headers=HEADERS)
        assert client.get("/api/aux-alarm", headers=HEADERS).json()["is_playing"] is True

        updated = client.patch(
            "/api/aux-alarm",
            json={"enabled": False, "volume_percent": 75},
            headers=HEADERS,
        ).json()
        assert updated["enabled"] is False
        assert updated["volume_percent"] == 75
        assert updated["is_playing"] is False

        # Test AUX tone endpoint works
        test_res = client.post("/api/aux-alarm/test", headers=HEADERS)
        assert test_res.status_code == 200
        assert test_res.json()["played"] is True

        # Dismiss cleanly
        client.post("/api/alarm/dismiss", json={"actor": "test"}, headers=HEADERS)


def test_aux_volume_survives_controller_restart(tmp_path):
    settings = make_test_settings(tmp_path)
    with TestClient(create_app(settings)) as client:
        response = client.patch("/api/aux-alarm", json={"volume_percent": 35}, headers=HEADERS)
        assert response.status_code == 200
        assert response.json()["volume_percent"] == 35
        assert client.patch("/api/aux-alarm", json={"volume_percent": 101}, headers=HEADERS).status_code == 422

    with TestClient(create_app(settings)) as client:
        assert client.get("/api/aux-alarm", headers=HEADERS).json()["volume_percent"] == 35


@pytest.mark.parametrize(("device", "expected_code", "saved_volume"), [
    ("sysdefault:CARD=Headphones", 503, 90),
    ("plughw:CARD=USB", 200, 35),
])
def test_unavailable_aux_mixer_preserves_device_behavior(
    tmp_path, monkeypatch, device, expected_code, saved_volume
):
    monkeypatch.setattr(audio_alarm_service.platform, "system", lambda: "Linux")
    monkeypatch.setattr(audio_alarm_service, "set_playback_volume", lambda *_: False)
    settings = make_test_settings(tmp_path).model_copy(
        update={"aux_audio_device": device, "aux_alarm_dry_run": False}
    )
    with TestClient(create_app(settings)) as client:
        response = client.patch(
            "/api/aux-alarm", json={"volume_percent": 35, "enabled": False}, headers=HEADERS,
        )
        assert response.status_code == expected_code
        result = client.get("/api/aux-alarm", headers=HEADERS).json()
        assert result["volume_percent"] == saved_volume
        assert result["enabled"] is False


def test_hdmi_kiosk_ui_and_local_security_boundary(tmp_path):
    app = create_app(make_test_settings(tmp_path, require_cf=True))
    with TestClient(app) as client:
        # HDMI Kiosk UI HTML is served cleanly at /kiosk
        res_ui = client.get("/kiosk")
        assert res_ui.status_code == 200
        assert 'id="brand-title">إشارة البيت</h1>' in res_ui.text
        assert '<html lang="ar" dir="rtl">' in res_ui.text
        assert 'id="relay-grid"' in res_ui.text
        assert 'id="monitor-heading">Sensors</h2>' in res_ui.text
        assert 'id="activity-heading">Recent activity</h2>' in res_ui.text

    # Verify direct loopback without Cloudflare proxy headers is allowed as local HDMI kiosk,
    # while loopback WITH CF-Ray (arriving via cloudflared tunnel) still requires CF Access headers.
    from app.security import _verify_headers
    from fastapi import HTTPException

    settings = make_test_settings(tmp_path, require_cf=True)

    # Local HDMI kiosk browser (127.0.0.1, valid API key, NO cf-ray) -> allowed
    _verify_headers({"x-api-key": "test-secret-key"}, settings, client_host="127.0.0.1")

    # Internet request via local cloudflared tunnel (127.0.0.1, valid API key, HAS cf-ray, NO CF-Access header) -> MUST BE BLOCKED (403)
    with pytest.raises(HTTPException) as exc_info:
        _verify_headers(
            {"x-api-key": "test-secret-key", "cf-ray": "abc123-MRS", "cf-connecting-ip": "1.2.3.4"},
            settings,
            client_host="127.0.0.1",
        )
    assert exc_info.value.status_code == 403


def test_first_time_setup_wizard_wifi_and_ip_config(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Initially setup_completed is False
        net = client.get("/api/system/network", headers=HEADERS).json()
        assert net["setup_completed"] is False
        assert len(net["interfaces"]) == 2

        # Scan Wi-Fi networks
        wifis = client.get("/api/system/wifi/scan", headers=HEADERS).json()
        assert len(wifis) >= 1
        target_ssid = wifis[0]["ssid"]

        # Connect Wi-Fi
        conn = client.post(
            "/api/system/wifi/connect",
            json={"ssid": target_ssid, "password": "super-secret-wifi"},
            headers=HEADERS,
        )
        assert conn.status_code == 200
        assert conn.json()["ssid"] == target_ssid

        # Invalid static IP rejected with 400
        bad_ip = client.post(
            "/api/system/ip-config",
            json={"interface": "eth0", "mode": "static", "ip_cidr": "not-an-ip", "gateway": "192.168.1.1"},
            headers=HEADERS,
        )
        assert bad_ip.status_code == 400

        # Valid static IP applied to eth0
        ok_ip = client.post(
            "/api/system/ip-config",
            json={
                "interface": "eth0",
                "mode": "static",
                "ip_cidr": "192.168.1.55/24",
                "gateway": "192.168.1.1",
                "dns": "1.1.1.1,8.8.8.8",
            },
            headers=HEADERS,
        )
        assert ok_ip.status_code == 200
        net_after = client.get("/api/system/network", headers=HEADERS).json()
        eth0 = next(i for i in net_after["interfaces"] if i["interface"] == "eth0")
        assert eth0["mode"] == "static"
        assert eth0["ip_cidr"] == "192.168.1.55/24"

        # Mark setup completed -> persists in SQLite
        done = client.post("/api/system/setup/complete", json={"completed": True}, headers=HEADERS)
        assert done.status_code == 200
        assert done.json()["setup_completed"] is True
        assert client.get("/api/system/network", headers=HEADERS).json()["setup_completed"] is True

        # Reset wizard -> setup_completed flips back to False
        reset = client.post("/api/system/setup/complete", json={"completed": False}, headers=HEADERS)
        assert reset.status_code == 200
        assert reset.json()["setup_completed"] is False
        assert client.get("/api/system/network", headers=HEADERS).json()["setup_completed"] is False


def test_dvr_http_config_update_and_voice_test(tmp_path):
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Read initial DVR config
        cfg = client.get("/api/dvr/config", headers=HEADERS).json()
        assert len(cfg["channels"]) == 8
        assert cfg["ip"] == "192.168.1.108"

        # Update DVR IP, password, bridge, and channel 0
        channels = cfg["channels"]
        channels[0]["name"] = "Street Gate"
        channels[0]["triggers_alarm"] = True
        channels[2]["enabled"] = False

        updated = client.put(
            "/api/dvr/config",
            json={
                "ip": "192.168.1.200",
                "port": 8080,
                "username": "dvradmin",
                "password": "my-dvr-password",
                "cooldown_seconds": 7.5,
                "bridge_enabled": True,
                "channels": channels,
            },
            headers=HEADERS,
        )
        assert updated.status_code == 200
        u = updated.json()
        assert u["ip"] == "192.168.1.200"
        assert u["port"] == 8080
        assert u["has_password"] is True
        assert u["bridge_enabled"] is True
        assert u["channels"][0]["name"] == "Street Gate"
        assert u["channels"][0]["triggers_alarm"] is True
        assert u["channels"][2]["enabled"] is False

        # Subsequent PUT without password preserves saved password
        updated2 = client.put(
            "/api/dvr/config",
            json={"cooldown_seconds": 4.0},
            headers=HEADERS,
        ).json()
        assert updated2["has_password"] is True
        assert updated2["cooldown_seconds"] == 4.0

        # Test single channel voice & all 8 channels voice
        t0 = client.post("/api/dvr/test", json={"channel": 0}, headers=HEADERS)
        assert t0.status_code == 200
        assert t0.json()["played"] is True

        tall = client.post("/api/dvr/test", json={"channel": None}, headers=HEADERS)
        assert tall.status_code == 200
        assert tall.json()["played"] is True


def test_per_camera_alarm_rules_delay_pulse_repeat_and_auto_stop(tmp_path):
    """Verify per-camera relay selection, start delay, pulse ON/OFF repeats, auto-stop, and snooze/dismiss."""
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Configure Camera 2 (index 1) to fire Relay 2 (BCM 27) in pulse mode with 2 repeats
        cfg = client.get("/api/dvr/config", headers=HEADERS).json()
        ch1 = cfg["channels"][1]
        ch1["triggers_alarm"] = True
        ch1["alarm_relay_id"] = 2
        ch1["alarm_mode"] = "pulse"
        ch1["alarm_delay_seconds"] = 0.0
        ch1["alarm_on_seconds"] = 0.08
        ch1["alarm_off_seconds"] = 0.05
        ch1["alarm_repeat_count"] = 2
        ch1["alarm_stop_after_seconds"] = 0.0

        res_save = client.put(
            "/api/dvr/config",
            json={"bridge_enabled": True, "channels": cfg["channels"]},
            headers=HEADERS,
        )
        assert res_save.status_code == 200
        saved_ch1 = res_save.json()["channels"][1]
        assert saved_ch1["alarm_relay_id"] == 2
        assert saved_ch1["alarm_mode"] == "pulse"
        assert saved_ch1["alarm_repeat_count"] == 2

        # Trigger via /api/dvr/channels/1/trigger-alarm -> Relay 2 turns ON, Relay 4 stays OFF
        trig = client.post("/api/dvr/channels/1/trigger-alarm", headers=HEADERS)
        assert trig.status_code == 200
        alarm = trig.json()
        assert alarm["phase"] == "triggered"
        assert alarm["alarm_relay_id"] == 2
        assert alarm["mode"] == "pulse"

        relays = client.get("/api/relays", headers=HEADERS).json()
        assert relays[1]["id"] == 2 and relays[1]["is_on"] is True
        assert relays[3]["id"] == 4 and relays[3]["is_on"] is False

        # All supported durations preserve the relay link and replace the snooze timer.
        for minutes in (0, 121):
            assert client.post("/api/alarm/snooze", json={"minutes": minutes}, headers=HEADERS).status_code == 422
        for minutes in (1, 37, 60, 120):
            snooze = client.post("/api/alarm/snooze", json={"minutes": minutes}, headers=HEADERS)
            assert snooze.status_code == 200
            state = snooze.json()
            assert state["phase"] == "snoozed"
            assert state["alarm_relay_id"] == 2
            deadline = datetime.fromisoformat(state["snoozed_until"].replace("Z", "+00:00"))
            assert (minutes - 1) * 60 < (deadline - datetime.now(timezone.utc)).total_seconds() <= minutes * 60
        assert client.get("/api/relays", headers=HEADERS).json()[1]["is_on"] is False

        # Dismiss cleanly returns to IDLE
        client.post("/api/alarm/dismiss", json={"actor": "test"}, headers=HEADERS)
        assert client.get("/api/alarm", headers=HEADERS).json()["phase"] == "idle"

        # Verify async delay + pulse completion + continuous auto-stop inside event loop
        rt = app.state.runtime
        from app.models import AlarmMode

        async def run_timing_checks():
            # 1) Start delay: relay stays OFF during delay, then turns ON after delay
            await rt.alarm_service.trigger(
                source="dvr_ch0",
                message="Delayed gate alert",
                relay_id=3,
                mode=AlarmMode.CONTINUOUS,
                delay_seconds=0.10,
                stop_after_seconds=0.12,
            )
            assert rt.relay_service.get_relay(3).is_on is False
            await asyncio.sleep(0.14)
            assert rt.relay_service.get_relay(3).is_on is True
            # Auto-stop fires after delay + stop_after_seconds
            await asyncio.sleep(0.16)
            assert rt.alarm_service.get_state().phase.value == "idle"
            assert rt.relay_service.get_relay(3).is_on is False

            # 2) Finite pulse repeat count: 2 pulses (0.06s ON / 0.05s OFF) then auto-complete to IDLE
            await rt.alarm_service.trigger(
                source="dvr_ch5",
                message="Garage pulse alert",
                relay_id=2,
                mode=AlarmMode.PULSE,
                delay_seconds=0.0,
                on_seconds=0.06,
                off_seconds=0.05,
                repeat_count=2,
                stop_after_seconds=0.0,
            )
            assert rt.relay_service.get_relay(2).is_on is True
            await asyncio.sleep(0.25)
            assert rt.alarm_service.get_state().phase.value == "idle"
            assert rt.relay_service.get_relay(2).is_on is False

        asyncio.run(run_timing_checks())


def test_versioning_and_remote_ota_update_upload(tmp_path):
    import io
    import zipfile

    (tmp_path / "VERSION").write_text("1.0.0\n", encoding="utf-8")
    app = create_app(make_test_settings(tmp_path))
    with TestClient(app) as client:
        # Health & state include current version
        assert client.get("/health").json()["version"] == "1.0.0"
        assert client.get("/api/state", headers=HEADERS).json()["version"] == "1.0.0"

        # Configure Git update repo & check updates
        cfg = client.put(
            "/api/system/update/config",
            json={"repo_url": "https://github.com/example/father-home.git", "branch": "main"},
            headers=HEADERS,
        )
        assert cfg.status_code == 200
        assert cfg.json()["repo_url"] == "https://github.com/example/father-home.git"

        chk = client.post("/api/system/update/check", headers=HEADERS)
        assert chk.status_code == 200
        assert chk.json()["current_version"] == "1.0.0"

        # Build a valid .zip OTA update bundle bumping version to 1.2.0
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as zf:
            zf.writestr("VERSION", "1.2.0\n")
            zf.writestr("pi-server/app/__init__.py", '"""updated"""\n')

        up = client.post(
            "/api/system/update/upload",
            content=buf.getvalue(),
            headers={**HEADERS, "X-Update-Filename": "father-home-v1.2.0.zip"},
        )
        assert up.status_code == 200
        assert up.json()["current_version"] == "1.2.0"
        assert client.get("/health").json()["version"] == "1.2.0"

        rollback = io.BytesIO()
        with zipfile.ZipFile(rollback, "w") as zf:
            zf.writestr("VERSION", "1.1.0\n")
            zf.writestr("pi-server/app/__init__.py", "")
        rejected = client.post(
            "/api/system/update/upload",
            content=rollback.getvalue(),
            headers={**HEADERS, "X-Update-Filename": "controller-1.1.0.zip"},
        )
        assert rejected.status_code == 400
        assert client.get("/health").json()["version"] == "1.2.0"

        # Reject path-traversal archive with 400
        bad_buf = io.BytesIO()
        with zipfile.ZipFile(bad_buf, "w") as zf:
            zf.writestr("../evil.txt", "nope")
        bad = client.post(
            "/api/system/update/upload",
            content=bad_buf.getvalue(),
            headers={**HEADERS, "X-Update-Filename": "evil.zip"},
        )
        assert bad.status_code == 400
