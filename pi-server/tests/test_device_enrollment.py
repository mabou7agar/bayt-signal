import base64
import ssl
from urllib.parse import parse_qs, urlsplit

import httpx
from fastapi.testclient import TestClient
from qrcode import QRCode

from app.main import create_app
from test_system import HEADERS, make_test_settings


def test_full_phone_invites_guest_without_replacing_console_code(tmp_path, monkeypatch):
    settings = make_test_settings(tmp_path, require_cf=True)
    settings.pairing_host = "127.0.0.1"
    settings.pairing_port = 0
    settings.pairing_remote_origin = "https://controller.example.test"
    settings.pairing_remote_client_id = "fixture-client-id"
    settings.pairing_remote_client_secret = "fixture-client-secret"
    settings.relay_output_pins = (12,)
    app = create_app(settings)
    links = []
    add_data = QRCode.add_data

    def capture(qr, value, *args, **kwargs):
        links.append(value)
        return add_data(qr, value, *args, **kwargs)

    monkeypatch.setattr(QRCode, "add_data", capture)
    pairing = "/api/v1/pairing"
    invitations = f"{pairing}/invitations"
    with TestClient(app, client=("127.0.0.1", 4321)) as console:
        def console_qr(label, role):
            assert console.post(f"{pairing}/session", headers=HEADERS, json={
                "label": label, "access": {"role": role},
            }).status_code == 200
            return links[-1]

        owner_link = console_qr("Full phone", "full")
        cert = parse_qs(urlsplit(owner_link).query)["cert"][0]
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cadata=ssl.DER_cert_to_PEM_cert(base64.urlsafe_b64decode(cert + "===")))
        port = app.state.runtime.pairing_listener.address.port
        with httpx.Client(base_url=f"https://127.0.0.1:{port}", verify=context, trust_env=False) as phone:
            def redeem(link):
                code = parse_qs(urlsplit(link).query)["code"][0]
                return phone.post(f"{pairing}/redeem", json={"code": code})

            owner_token = redeem(owner_link).json()["token"]
            remote = {
                "X-API-Key": owner_token, "Host": "controller.example.test",
                "CF-Ray": "fixture-edge", "CF-Access-Jwt-Assertion": "fixture-injected-assertion",
            }
            console_link = console_qr("Console guest", "view_only")
            invitation = console.post(invitations, headers=remote, json={"label": "Invited guest"})
            assert invitation.status_code == 200
            assert invitation.headers["cache-control"] == "no-store"
            contents = invitation.json()
            assert contents["valid_for_seconds"] == 120
            assert all(len(row) == len(contents["modules"]) for row in contents["modules"])
            assert set("".join(contents["modules"])) == {"0", "1"}
            assert redeem(console_link).status_code == 200
            cancelled_console_link = console_qr("Cancelled console guest", "view_only")
            assert console.delete(f"{pairing}/session", headers=HEADERS).status_code == 204
            assert redeem(cancelled_console_link).status_code == 410
            guest = redeem(contents["setup_link"])
            guest_headers = {"X-API-Key": guest.json()["token"]}
            assert phone.get("/api/state", headers=guest_headers).json()["paired_access"]["role"] == "view_only"
            assert redeem(contents["setup_link"]).status_code == 410
            assert phone.post(invitations, headers=guest_headers, json={"label": "Blocked"}).status_code == 403
            assert console.post(invitations, headers=HEADERS, json={"label": "Owner key"}).status_code == 403
            new_relay = {"name": "Workshop relay", "pin": 12, "active_low": True}
            assert phone.get("/api/v1/relays/options", headers=guest_headers).status_code == 403
            assert phone.post("/api/v1/relays", headers=guest_headers, json=new_relay).status_code == 403
            assert console.post("/api/v1/relays", headers=remote, json=new_relay).status_code == 201

            cancel_link = console.post(invitations, headers=remote, json={"label": "Cancelled"}).json()["setup_link"]
            assert console.delete(invitations, headers=remote).status_code == 204
            assert redeem(cancel_link).status_code == 410
            demote_link = console.post(invitations, headers=remote, json={"label": "Demoted"}).json()["setup_link"]
            devices = console.get(f"{pairing}/devices", headers=HEADERS).json()
            owner_id = next(device["id"] for device in devices if device["label"] == "Full phone")
            guest_id = next(device["id"] for device in devices if device["label"] == "Invited guest")
            assert console.put(f"{pairing}/devices/{guest_id}", headers=remote, json={
                "label": "Invited guest", "access": {"role": "selected", "relay_ids": [5]},
            }).status_code == 200
            assert phone.post("/api/relays/5", headers=guest_headers, json={"is_on": True}).status_code == 200
            assert phone.post("/api/relays/4", headers=guest_headers, json={"is_on": True}).status_code == 403
            assert console.put(f"{pairing}/devices/{owner_id}", headers=HEADERS, json={
                "label": "Full phone", "access": {"role": "view_only"},
            }).status_code == 200
            assert redeem(demote_link).status_code == 410


def test_add_relay_starts_off_reserves_pin_and_survives_restart(tmp_path):
    settings = make_test_settings(tmp_path)
    settings.relay_output_pins = (5, 12, 17)
    prefix = "/api/v1/relays"
    with TestClient(create_app(settings), client=("127.0.0.1", 4321)) as owner:
        available = owner.get(f"{prefix}/options", headers=HEADERS).json()["available_pins"]
        assert 12 in available and 17 not in available and 5 not in available
        assert owner.post(prefix, headers=HEADERS, json={
            "name": "Occupied", "pin": 5, "active_low": True,
        }).status_code == 409
        assert owner.post(prefix, headers=HEADERS, json={
            "name": "Reserved", "pin": 2, "active_low": True,
        }).status_code == 409
        result = owner.post(prefix, headers=HEADERS, json={"name": "Workshop", "pin": 12, "active_low": False})
        assert result.status_code == 201
        relay = result.json()
        assert relay["id"] == 5 and relay["active_low"] is False and relay["is_on"] is False
        assert 12 not in owner.get("/api/v1/sensors/options", headers=HEADERS).json()["available_pins"]
        assert owner.post("/api/v1/sensors", headers=HEADERS, json={
            "name": "Duplicate sensor pin", "pin": 12,
        }).status_code == 409
        assert owner.post("/api/relays/5", headers=HEADERS, json={"is_on": True}).json()["is_on"] is True
        dvr = owner.get("/api/v1/dvr/config", headers=HEADERS).json()
        camera = dvr["channels"][0]
        camera.pop("index")
        assert owner.patch("/api/v1/dvr/channels/0", headers=HEADERS, json={
            **camera, "alarm_relay_id": 6,
        }).status_code == 422
        assert owner.put("/api/dvr/config", headers=HEADERS, json={
            "channels": [{**camera, "index": 0, "alarm_relay_id": 6}],
        }).status_code == 422
        saved = owner.patch("/api/v1/dvr/channels/0", headers=HEADERS, json={
            **camera, "alarm_relay_id": 5,
        })
        assert saved.status_code == 200 and saved.json()["channels"][0]["alarm_relay_id"] == 5

    with TestClient(create_app(settings), client=("127.0.0.1", 4321)) as owner:
        relays = owner.get("/api/state", headers=HEADERS).json()["relays"]
        assert [relay["id"] for relay in relays] == [1, 2, 3, 4, 5]
        assert relays[-1]["name"] == "Workshop" and relays[-1]["is_on"] is False
        assert 12 not in owner.get(f"{prefix}/options", headers=HEADERS).json()["available_pins"]
        assert owner.post("/api/relays/5", headers=HEADERS, json={"is_on": True}).json()["is_on"] is True


def test_default_controller_does_not_drive_unapproved_new_outputs(tmp_path):
    settings = make_test_settings(tmp_path)
    with TestClient(create_app(settings)) as owner:
        assert owner.get("/api/v1/relays/options", headers=HEADERS).json() == {
            "enabled": False, "available_pins": [],
        }
        assert owner.post("/api/v1/relays", headers=HEADERS, json={
            "name": "Unapproved", "pin": 12, "active_low": True,
        }).status_code == 409
