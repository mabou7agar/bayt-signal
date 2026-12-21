import re

from ..pairing_models import DeviceAccess, DeviceRole

_READ = {
    ("GET", "/api/state"),
    ("GET", "/api/aux-alarm"),
    ("GET", "/api/v1/sensors/options"),
    ("POST", "/api/devices/register"),
}
_SETTINGS = {
    ("POST", "/api/v1/sensors"),
    ("PATCH", "/api/aux-alarm"),
}
_FULL = {
    ("POST", "/api/alarm/trigger"),
    ("POST", "/api/alarm/snooze"),
    ("POST", "/api/alarm/dismiss"),
    ("POST", "/api/aux-alarm/test"),
    ("GET", "/api/v1/pairing/devices"),
    ("POST", "/api/v1/pairing/invitations"),
    ("DELETE", "/api/v1/pairing/invitations"),
    ("GET", "/api/v1/relays/options"),
    ("POST", "/api/v1/relays"),
    ("GET", "/api/v1/dvr/config"),
    ("PATCH", "/api/v1/dvr/config"),
    ("POST", "/api/v1/dvr/test-voice"),
}
_RELAY = re.compile(r"/api/relays/([1-9][0-9]?)")
_SENSOR = re.compile(r"/api/sensors/([a-zA-Z0-9_-]+)")
_RENAME = re.compile(r"/api/relays/[1-9][0-9]?/name")
_REMOVE = re.compile(r"/api/v1/sensors/[a-zA-Z0-9_-]+")
_SIMULATE = re.compile(r"/api/sensors/[a-zA-Z0-9_-]+/simulate")
_PAIRED_PHONE = re.compile(r"/api/v1/pairing/devices/[0-9a-f]{32}")
_DVR_CHANNEL = re.compile(r"/api/v1/dvr/channels/[0-7]")
_DVR_ALARM = re.compile(r"/api/v1/dvr/channels/[0-7]/trigger-alarm")


def paired_operation(method: str, path: str) -> tuple[str, int | str | None] | None:
    target = (method, path)
    if target in _READ:
        return "read", None
    if target in _SETTINGS or (method == "PATCH" and _RENAME.fullmatch(path)) or (
        method == "DELETE" and _REMOVE.fullmatch(path)
    ):
        return "settings", None
    if (
        target in _FULL
        or (method in ("PUT", "DELETE") and _PAIRED_PHONE.fullmatch(path))
        or (method == "PATCH" and _DVR_CHANNEL.fullmatch(path))
        or (method == "POST" and (_SIMULATE.fullmatch(path) or _DVR_ALARM.fullmatch(path)))
    ):
        return "full", None
    if method == "POST" and (relay := _RELAY.fullmatch(path)):
        return "relay", int(relay[1])
    if method == "PATCH" and (sensor := _SENSOR.fullmatch(path)):
        return "sensor", sensor[1]
    return None


def allows_paired_operation(access: DeviceAccess, method: str, path: str) -> bool:
    operation = paired_operation(method, path)
    if operation is None:
        return False
    kind, device_id = operation
    if kind == "read" or access.role == DeviceRole.FULL:
        return True
    if access.role == DeviceRole.SETTINGS:
        return kind in ("settings", "sensor")
    if access.role == DeviceRole.SELECTED:
        return (kind == "relay" and device_id in access.relay_ids) or (
            kind == "sensor" and device_id in access.sensor_ids
        )
    return False


def allows_sensor_fields(access: DeviceAccess | None, fields: set[str]) -> bool:
    return access is None or access.role != DeviceRole.SELECTED or fields <= {"armed"}
