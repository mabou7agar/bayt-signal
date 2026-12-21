from __future__ import annotations

import base64
import sqlite3
import ssl
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import httpx
import pytest
import yaml
from fastapi import WebSocketDisconnect
from fastapi.testclient import TestClient
from qrcode import QRCode
from websockets.exceptions import ConnectionClosed
from websockets.sync.client import connect

from app.main import create_app
from app.database import Database
from test_system import HEADERS, make_test_settings


@pytest.mark.parametrize("fresh_schema", [False, True])
def test_legacy_pairing_keeps_full_access_after_migration(tmp_path, fresh_schema):
    path = tmp_path / "legacy.db"
    if fresh_schema:
        Database(str(path)).close()
    with sqlite3.connect(path) as legacy:
        if not fresh_schema:
            legacy.execute("CREATE TABLE paired_devices (token_digest TEXT PRIMARY KEY, created_at TEXT NOT NULL)")
        legacy.execute(
            "INSERT INTO paired_devices (token_digest, created_at) VALUES (?, ?)", ("legacy-digest", "2026-12-20"),
        )

    db = Database(str(path))
    try:
        migrated = db.paired_device_for_token("legacy-digest")
        assert migrated is not None and migrated.access.role == "full"
        assert len(migrated.id) == 32
        assert db.upsert_device_token("fixture-fcm", "ios", "Paired iPhone", "legacy-digest")
        assert db.list_paired_devices()[0].registered_name == "Paired iPhone"
    finally:
        db.close()


def test_local_pairing_keeps_console_and_remote_auth_separate(tmp_path, monkeypatch):
    settings = make_test_settings(tmp_path, require_cf=True)
    settings.pairing_host = "127.0.0.1"
    settings.pairing_port = 0  # Let the fixture OS allocate a free port.
    settings.pairing_remote_origin = "https://controller.example.test"
    settings.pairing_remote_client_id = "fixture-client-id"
    settings.pairing_remote_client_secret = "fixture-client-secret"
    config_path = Path(settings.dvr_config_path)
    config_path.write_text("channels:\n  0:\n    audio_file: ./sounds/custom_gate.wav\n")
    app = create_app(settings)
    codes = []
    add_data = QRCode.add_data

    def capture(qr, value, *args, **kwargs):
        codes.append(parse_qs(urlparse(value).query))
        return add_data(qr, value, *args, **kwargs)

    monkeypatch.setattr(QRCode, "add_data", capture)
    prefix = "/api/v1/pairing"
    with TestClient(app, client=("127.0.0.1", 43210)) as console:
        port = app.state.runtime.pairing_listener.address.port
        assert console.post(f"{prefix}/session").status_code == 401
        assert console.post(f"{prefix}/session", headers={
            **HEADERS, "CF-Ray": "edge-connection", "CF-Access-Client-Id": "cf-client-123",
        }).status_code == 403

        response = console.post(
            f"{prefix}/session", headers=HEADERS, json={"label": "Owner phone", "access": {"role": "full"}},
        )
        assert response.status_code == 200
        assert console.post(f"{prefix}/session", headers=HEADERS, json={
            "access": {"role": "view_only", "relay_ids": [1]},
        }).status_code == 422
        assert response.headers["cache-control"] == "no-store"
        assert response.json()["svg_data_url"].startswith("data:image/svg+xml;base64,")
        assert "api_key" not in codes[-1]
        assert HEADERS["X-API-Key"] not in str(codes[-1])
        assert "fixture-client-secret" not in str(codes[-1])

        current = codes[-1]
        cert = base64.urlsafe_b64decode(current["cert"][0] + "===")
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cadata=ssl.DER_cert_to_PEM_cert(cert))
        origin = f"https://127.0.0.1:{port}"
        with pytest.raises(httpx.ConnectError):
            httpx.get(origin + "/health", trust_env=False)

        with httpx.Client(base_url=origin, verify=context, trust_env=False, timeout=3) as phone:
            code = {"code": current["code"][0]}
            assert console.post(f"{prefix}/redeem", json=code).status_code == 404
            assert console.post(f"{prefix}/redeem", json=code, headers={
                "Host": "controller.example.test",
                "CF-Ray": "fixture-edge",
                "CF-Access-Jwt-Assertion": "fixture-injected-assertion",
            }).status_code == 404
            assert phone.get("/api/state", headers=HEADERS).status_code == 401
            assert phone.post(f"{prefix}/session", headers=HEADERS).status_code == 404
            assert phone.post(f"{prefix}/redeem", json={"code": "x" * 32}).status_code == 410
            paired = phone.post(f"{prefix}/redeem", json={**code, "include_remote": True})
            assert paired.status_code == 200
            assert paired.headers["cache-control"] == "no-store"
            paired_headers = {"X-API-Key": paired.json()["token"]}
            assert paired.json()["remote"] == {
                "origin": settings.pairing_remote_origin,
                "cf_access_client_id": settings.pairing_remote_client_id,
                "cf_access_client_secret": settings.pairing_remote_client_secret,
            }
            cloudflare_headers = {
                **paired_headers,
                "Host": "controller.example.test",
                "CF-Ray": "fixture-edge",
                "CF-Access-Jwt-Assertion": "fixture-injected-assertion",
            }
            assert console.get("/api/state", headers=cloudflare_headers).status_code == 200
            assert console.get("/api/state", headers=cloudflare_headers).json()["paired_access"]["role"] == "full"
            devices = console.get(f"{prefix}/devices", headers=HEADERS).json()
            assert len(devices) == 1 and devices[0]["label"] == "Owner phone"
            assert "token_digest" not in devices[0] and paired_headers["X-API-Key"] not in str(devices)
            paired_list = console.get(f"{prefix}/devices", headers=cloudflare_headers)
            assert paired_list.json() == devices
            assert paired_list.headers["x-current-paired-phone"] == devices[0]["id"]
            assert console.post(f"{prefix}/session", headers=HEADERS, json={"label": "Guest phone"}).status_code == 200
            guest_setup = phone.post(f"{prefix}/redeem", json={"code": codes[-1]["code"][0]})
            guest_headers = {"X-API-Key": guest_setup.json()["token"]}
            guest_id = next(item["id"] for item in console.get(f"{prefix}/devices", headers=cloudflare_headers).json()
                            if item["label"] == "Guest phone")
            assert phone.get(f"{prefix}/devices", headers=guest_headers).status_code == 403
            assert phone.put(f"{prefix}/devices/{guest_id}", headers=guest_headers,
                             json={"access": {"role": "full"}}).status_code == 403
            assert console.put(f"{prefix}/devices/{guest_id}", headers=cloudflare_headers, json={
                "label": "Edited guest", "access": {"role": "selected", "relay_ids": [2]},
            }).json()["access"]["relay_ids"] == [2]
            assert phone.delete(f"{prefix}/devices/{guest_id}", headers=paired_headers).status_code == 204
            assert phone.get("/api/state", headers=guest_headers).status_code == 401
            assert console.get("/api/state", headers=cloudflare_headers).status_code == 200

            dvr = "/api/v1/dvr"
            remote_owner_headers = {**cloudflare_headers, **HEADERS}
            assert console.get(f"{prefix}/devices", headers=remote_owner_headers).status_code == 403
            assert console.get(f"{dvr}/config", headers=remote_owner_headers).status_code == 200
            configuration = console.get(f"{dvr}/config", headers=cloudflare_headers)
            assert configuration.status_code == 200
            assert configuration.headers["cache-control"] == "no-store"
            cfg = configuration.json()
            assert "password" not in cfg and "config_path" not in cfg
            assert len(cfg["channels"]) == 8
            configured = console.patch(f"{dvr}/config", headers=cloudflare_headers, json={
                "ip": "192.168.0.18", "password": "fixture-write-only-password",
                "bridge_enabled": True, "audio_volume_percent": 55,
            })
            assert configured.status_code == 200
            assert configured.json()["has_password"] is True
            assert "fixture-write-only-password" not in configured.text
            assert configured.json()["audio_volume_percent"] == 55
            assert phone.patch(f"{dvr}/config", headers=paired_headers, json={"ip": "192.168.0.19"}).status_code == 409
            assert phone.patch(f"{dvr}/config", headers=paired_headers, json={"ip": "127.0.0.1"}).status_code == 422
            assert phone.patch(f"{dvr}/config", headers=paired_headers, json={"audio_output_device": "default"}).status_code == 422
            first, second = cfg["channels"][:2]
            assert "audio_file" not in first
            first.pop("index")
            second.pop("index")
            saved = phone.patch(f"{dvr}/channels/0", headers=paired_headers,
                                json={**first, "triggers_alarm": True, "alarm_relay_id": 2})
            assert saved.status_code == 200
            assert saved.json()["channels"][0]["alarm_relay_id"] == 2
            saved = console.patch(f"{dvr}/channels/1", headers=cloudflare_headers,
                                  json={**second, "name": "Updated camera"})
            assert saved.status_code == 200 and saved.json()["channels"][0]["triggers_alarm"] is True
            assert saved.json()["channels"][1]["name"] == "Updated camera"
            assert yaml.safe_load(config_path.read_text())["channels"][0]["audio_file"] == "./sounds/custom_gate.wav"
            with monkeypatch.context() as restart_patch:
                restart_patch.setattr(app.state.runtime.dvr_config_service, "_restart_service", lambda: "saved_restart_manual")
                pending = phone.patch(f"{dvr}/config", headers=paired_headers, json={"audio_volume_percent": 72}).json()
                assert pending["restart_result"] == "saved_restart_manual"
                assert yaml.safe_load(config_path.read_text())["audio"]["volume_percent"] == 72
            assert phone.post(f"{dvr}/test-voice", headers=paired_headers, json={"channel": 1}).json() == {"played": True}
            assert console.post(f"{dvr}/channels/0/trigger-alarm", headers=cloudflare_headers).status_code == 200
            assert console.get("/api/state", headers={
                **cloudflare_headers, "CF-Access-Jwt-Assertion": "",
            }).status_code == 401
            assert console.get("/api/state", headers={
                **cloudflare_headers, "Host": "wrong.example.test",
            }).status_code == 401
            assert console.get("/api/state", headers={
                **cloudflare_headers, "CF-Ray": "",
            }).status_code == 401
            assert console.get("/api/system/network", headers=cloudflare_headers).status_code == 404
            assert console.delete("/api/devices/register?token=some-token", headers=cloudflare_headers).status_code == 404
            assert console.post(f"{prefix}/session", headers=cloudflare_headers).status_code == 404
            assert phone.post(f"{prefix}/redeem", json=code).status_code == 410
            assert phone.get("/api/state", headers=paired_headers).status_code == 200
            assert phone.get("/api/v1/sensors/options", headers=paired_headers).status_code == 200
            assert phone.patch("/api/aux-alarm", headers=paired_headers, json={"volume_percent": 35}).status_code == 200
            assert phone.patch("/api/sensors/sensor_door_main", headers=paired_headers, json={"armed": False}).status_code == 200
            assert phone.patch("/api/relays/1/name", headers=paired_headers, json={"name": "Test light"}).status_code == 200
            assert console.get("/api/state", headers=paired_headers).status_code == 401
            assert phone.get("/api/system/network", headers=paired_headers).status_code == 404

            registration = {"platform": "ios", "device_name": "fixture phone"}
            assert phone.post("/api/devices/register", headers=paired_headers, json={
                **registration, "token": "test-paired-fcm-token",
            }).status_code == 200
            assert console.post("/api/devices/register", headers=HEADERS, json={
                **registration, "token": "test-manual-fcm-token",
            }).status_code == 200
            with connect(
                f"wss://127.0.0.1:{port}/ws", ssl=context, additional_headers=paired_headers,
                open_timeout=3, close_timeout=3,
            ) as websocket:
                assert "snapshot" in websocket.recv(timeout=3)
                with pytest.raises(WebSocketDisconnect):
                    with console.websocket_connect("/other", headers=cloudflare_headers):
                        pytest.fail("Paired devices can only connect to the mobile WebSocket")
                with console.websocket_connect("/ws", headers=cloudflare_headers) as remote:
                    initial = remote.receive_json()
                    assert initial["type"] == "snapshot"
                    assert initial["data"]["paired_access"]["role"] == "full"
                    device_id = devices[0]["id"]
                    assert console.put(f"{prefix}/devices/{device_id}", headers=cloudflare_headers, json={
                        "label": "Guest", "access": {"role": "selected", "relay_ids": [1],
                                                    "sensor_ids": ["sensor_door_main"]},
                    }).status_code == 200
                    with pytest.raises(WebSocketDisconnect):
                        remote.receive_json()
                with pytest.raises(ConnectionClosed):
                    websocket.recv(timeout=3)
            assert phone.get("/api/state", headers=paired_headers).json()["paired_access"]["role"] == "selected"
            assert console.get(f"{prefix}/devices", headers=cloudflare_headers).status_code == 403
            assert console.get(f"{dvr}/config", headers=cloudflare_headers).status_code == 403
            assert phone.patch(f"{dvr}/channels/0", headers=paired_headers, json=first).status_code == 403
            assert phone.post(f"{dvr}/test-voice", headers=paired_headers, json={"channel": 0}).status_code == 403
            assert console.post(f"{dvr}/channels/0/trigger-alarm", headers=cloudflare_headers).status_code == 403
            assert console.post("/api/relays/2", headers=cloudflare_headers, json={"is_on": True}).status_code == 403
            assert console.post("/api/relays/1", headers=cloudflare_headers, json={"is_on": True}).status_code == 200
            assert phone.patch("/api/sensors/sensor_door_main", headers=paired_headers,
                               json={"armed": False}).status_code == 200
            assert phone.patch("/api/sensors/sensor_door_main", headers=paired_headers,
                               json={"triggers_alarm": False}).status_code == 403
            assert phone.patch("/api/sensors/sensor_pir_hall", headers=paired_headers,
                               json={"armed": False}).status_code == 403
            assert console.put(f"{prefix}/devices/{device_id}", headers=HEADERS, json={
                "access": {"role": "settings"},
            }).status_code == 200
            assert phone.patch("/api/relays/2/name", headers=paired_headers,
                               json={"name": "Configured light"}).status_code == 200
            assert console.post("/api/relays/1", headers=cloudflare_headers, json={"is_on": False}).status_code == 403
            assert phone.post("/api/alarm/dismiss", headers=paired_headers, json={"actor": "settings fixture"}).status_code == 403
            assert phone.patch(f"{dvr}/config", headers=paired_headers, json={"bridge_enabled": False}).status_code == 403
            assert console.delete(f"{prefix}/devices/{device_id}", headers=HEADERS).status_code == 204
            assert phone.get("/api/state", headers=paired_headers).status_code == 401
            assert console.get("/api/state", headers=cloudflare_headers).status_code == 401
            assert [device["token"] for device in app.state.runtime.db.list_device_tokens()] == [
                "test-manual-fcm-token",
            ]

            assert console.post(f"{prefix}/session", headers=HEADERS).status_code == 200
            assert console.delete(f"{prefix}/session", headers=HEADERS).status_code == 204
            assert phone.post(f"{prefix}/redeem", json={"code": codes[-1]["code"][0]}).status_code == 410
            with monkeypatch.context() as expired:
                expired.setattr(app.state.runtime.pairing, "code_lifetime_seconds", 0)
                assert console.post(f"{prefix}/session", headers=HEADERS).status_code == 200
            assert phone.post(f"{prefix}/redeem", json={"code": codes[-1]["code"][0]}).status_code == 410
            assert console.post(f"{prefix}/session", headers=HEADERS).status_code == 200
            local_only = phone.post(f"{prefix}/redeem", json={"code": codes[-1]["code"][0]})
            assert local_only.status_code == 200
            assert set(local_only.json()) == {"token"}
            guest = {"X-API-Key": local_only.json()["token"]}
            assert phone.get("/api/state", headers=guest).json()["paired_access"]["role"] == "view_only"
            assert phone.post("/api/relays/1", headers=guest, json={"is_on": False}).status_code == 403
            assert phone.patch("/api/relays/1/name", headers=guest, json={"name": "Denied"}).status_code == 403
            settings.host = "0.0.0.0"
            assert not settings.remote_pairing_enabled
