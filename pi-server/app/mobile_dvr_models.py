from __future__ import annotations

from ipaddress import IPv4Address, IPv4Network

from pydantic import BaseModel, ConfigDict, Field, field_validator

from .models import AlarmMode
from .pairing_models import MAX_RELAY_ID

_LAN_NETWORKS = tuple(IPv4Network(value) for value in (
    "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16",
))


class MobileDvrSettings(BaseModel):
    model_config = ConfigDict(extra="forbid")

    ip: str | None = None
    port: int | None = Field(default=None, ge=1, le=65535)
    username: str | None = Field(default=None, min_length=1, max_length=64)
    password: str | None = Field(default=None, max_length=128)
    cooldown_seconds: float | None = Field(default=None, ge=0, le=300)
    audio_volume_percent: int | None = Field(default=None, ge=0, le=100)
    tts_voice: str | None = Field(default=None, pattern=r"^[A-Za-z][A-Za-z0-9_+-]{0,31}$")
    tts_speed_wpm: int | None = Field(default=None, ge=80, le=300)
    bridge_enabled: bool | None = None

    @field_validator("ip")
    @classmethod
    def private_dvr_address(cls, value: str | None) -> str | None:
        if value is None:
            return None
        try:
            address = IPv4Address(value.strip())
        except ValueError as exc:
            raise ValueError("Enter the DVR's private IPv4 address") from exc
        if not any(address in network for network in _LAN_NETWORKS):
            raise ValueError("Enter the DVR's private IPv4 address")
        return str(address)

    @field_validator("username")
    @classmethod
    def nonblank_username(cls, value: str | None) -> str | None:
        if value is not None and not value.strip():
            raise ValueError("Enter a DVR username")
        return value.strip() if value is not None else None


class MobileDvrChannelSettings(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    name: str = Field(min_length=1, max_length=64)
    enabled: bool
    tts_fallback: str = Field(max_length=256)
    triggers_alarm: bool
    alarm_relay_id: int = Field(ge=1, le=MAX_RELAY_ID)
    alarm_mode: AlarmMode
    alarm_delay_seconds: float = Field(ge=0, le=300)
    alarm_on_seconds: float = Field(ge=0.05, le=3600)
    alarm_off_seconds: float = Field(ge=0.05, le=3600)
    alarm_repeat_count: int = Field(ge=0, le=1000)
    alarm_stop_after_seconds: float = Field(ge=0, le=86400)

    @field_validator("tts_fallback")
    @classmethod
    def validate_spoken_text(cls, value: str) -> str:
        if value.startswith("-"):
            raise ValueError("Enter a spoken phrase that does not start with a hyphen")
        return value


class MobileDvrChannel(BaseModel):
    index: int
    name: str
    enabled: bool
    tts_fallback: str
    triggers_alarm: bool
    alarm_relay_id: int
    alarm_mode: AlarmMode
    alarm_delay_seconds: float
    alarm_on_seconds: float
    alarm_off_seconds: float
    alarm_repeat_count: int
    alarm_stop_after_seconds: float


class MobileDvrConfig(BaseModel):
    service_status: str
    ip: str
    port: int
    username: str
    has_password: bool
    cooldown_seconds: float
    audio_volume_percent: int
    tts_voice: str
    tts_speed_wpm: int
    bridge_enabled: bool
    channels: list[MobileDvrChannel]
    restart_result: str | None = None
