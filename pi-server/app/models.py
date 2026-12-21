from __future__ import annotations

from datetime import datetime
from enum import Enum
from typing import Annotated, List, Literal, Optional

from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from .pairing_models import DeviceAccess, MAX_RELAY_ID

class AlarmPhase(str, Enum):
    IDLE = "idle"
    TRIGGERED = "triggered"
    SNOOZED = "snoozed"


class RelayState(BaseModel):
    id: int = Field(..., ge=1, le=MAX_RELAY_ID)
    name: str
    pin: int
    active_low: bool = True
    is_alarm_relay: bool = False
    is_on: bool = False
    updated_at: datetime


class RelayUpdateRequest(BaseModel):
    is_on: bool


class RelayRenameRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=48)


class RelayCreateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=48)]
    pin: int = Field(strict=True, ge=2, le=27)
    active_low: bool = Field(strict=True)


class RelayManagementOptions(BaseModel):
    enabled: bool
    available_pins: list[int]


class SensorState(BaseModel):
    id: str
    name: str
    sensor_type: str  # door, motion, smoke_gas, water, generic
    pin: int
    pull_up: bool = True
    active_high: bool = True
    armed: bool = False
    triggers_alarm: bool = True
    debounce_ms: int = 300
    triggered: bool = False
    last_triggered_at: Optional[datetime] = None


class SensorConfigUpdate(BaseModel):
    name: Optional[str] = Field(default=None, min_length=1, max_length=48)
    armed: Optional[bool] = None
    triggers_alarm: Optional[bool] = None


class SensorCreateRequest(BaseModel):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=48)]
    pin: int = Field(strict=True, ge=2, le=27)
    sensor_type: Literal["door", "motion", "smoke_gas", "water", "generic"] = "generic"
    pull_up: bool = True
    active_high: bool = False


class SensorManagementOptions(BaseModel):
    enabled: bool
    available_pins: List[int]


class SensorSimulateRequest(BaseModel):
    triggered: bool = True


class AlarmMode(str, Enum):
    CONTINUOUS = "continuous"
    PULSE = "pulse"


class AlarmState(BaseModel):
    phase: AlarmPhase = AlarmPhase.IDLE
    alarm_relay_id: int = 4
    source: Optional[str] = None
    message: Optional[str] = None
    mode: AlarmMode = AlarmMode.CONTINUOUS
    delay_seconds: float = 0.0
    on_seconds: float = 5.0
    off_seconds: float = 3.0
    repeat_count: int = 0  # 0 = infinite repeats until snoozed/stopped/auto-stop
    stop_after_seconds: float = 0.0  # 0 = stay active until snoozed/stopped
    triggered_at: Optional[datetime] = None
    snoozed_until: Optional[datetime] = None
    snooze_count: int = 0
    default_snooze_minutes: int = 5


class AlarmTriggerRequest(BaseModel):
    source: str = Field(default="manual", max_length=64)
    message: str = Field(default="Manual alarm triggered", max_length=200)
    relay_id: Optional[int] = Field(default=None, ge=1, le=MAX_RELAY_ID)
    mode: AlarmMode = AlarmMode.CONTINUOUS
    delay_seconds: float = Field(default=0.0, ge=0.0, le=300.0)
    on_seconds: float = Field(default=5.0, ge=0.05, le=3600.0)
    off_seconds: float = Field(default=3.0, ge=0.05, le=3600.0)
    repeat_count: int = Field(default=0, ge=0, le=1000)
    stop_after_seconds: float = Field(default=0.0, ge=0.0, le=86400.0)


class AlarmSnoozeRequest(BaseModel):
    minutes: Optional[int] = Field(default=None, ge=1, le=120)
    actor: str = Field(default="mobile_app", max_length=64)


class AlarmDismissRequest(BaseModel):
    actor: str = Field(default="mobile_app", max_length=64)


class DeviceTokenRequest(BaseModel):
    token: str = Field(..., min_length=10, max_length=512)
    platform: str = Field(default="android", pattern="^(android|ios|web)$")
    device_name: str = Field(default="Mobile Device", max_length=80)


class EventLogEntry(BaseModel):
    id: int
    category: str  # alarm, relay, sensor, system
    action: str
    details: str
    created_at: datetime


class AuxAlarmStatus(BaseModel):
    enabled: bool = True
    is_playing: bool = False
    volume_percent: int = 90
    audio_device: str = "default"
    sound_file: str = "alarm_siren.wav"
    player_available: bool = False


class AuxAlarmConfigUpdate(BaseModel):
    enabled: Optional[bool] = None
    volume_percent: Optional[int] = Field(default=None, ge=0, le=100)
    audio_device: Optional[str] = Field(default=None, min_length=1, max_length=64)


class NetworkInterfaceStatus(BaseModel):
    interface: str
    type: str  # ethernet | wifi
    connected: bool
    mode: str  # dhcp | static
    ip_cidr: Optional[str] = None
    gateway: Optional[str] = None
    dns: Optional[str] = None
    ssid: Optional[str] = None


class NetworkStatusResponse(BaseModel):
    setup_completed: bool
    mock_mode: bool
    hostname: str
    internet_online: bool
    cloudflared_status: str
    interfaces: List[NetworkInterfaceStatus]


class WifiNetworkItem(BaseModel):
    ssid: str
    signal: int
    security: str
    active: bool = False


class WifiConnectRequest(BaseModel):
    ssid: str = Field(..., min_length=1, max_length=64)
    password: str = Field(default="", max_length=128)


class IpConfigRequest(BaseModel):
    interface: str = Field(..., pattern="^(eth0|wlan0)$")
    mode: str = Field(..., pattern="^(dhcp|static)$")
    ip_cidr: Optional[str] = None
    gateway: Optional[str] = None
    dns: Optional[str] = None


class SetupCompleteRequest(BaseModel):
    completed: bool = True


class DvrChannelConfig(BaseModel):
    index: int = Field(..., ge=0, le=7)
    name: str = Field(..., min_length=1, max_length=64)
    enabled: bool = True
    audio_file: str = ""
    tts_fallback: str = ""
    triggers_alarm: bool = False
    alarm_relay_id: int = Field(default=4, ge=1, le=MAX_RELAY_ID)
    alarm_mode: AlarmMode = AlarmMode.CONTINUOUS
    alarm_delay_seconds: float = Field(default=0.0, ge=0.0, le=300.0)
    alarm_on_seconds: float = Field(default=5.0, ge=0.05, le=3600.0)
    alarm_off_seconds: float = Field(default=3.0, ge=0.05, le=3600.0)
    alarm_repeat_count: int = Field(default=0, ge=0, le=1000)
    alarm_stop_after_seconds: float = Field(default=0.0, ge=0.0, le=86400.0)


class DvrConfigResponse(BaseModel):
    config_path: str
    service_status: str
    ip: str
    port: int
    username: str
    has_password: bool
    cooldown_seconds: float
    audio_output_device: str
    audio_volume_percent: int
    tts_voice: str
    tts_speed_wpm: int
    bridge_enabled: bool
    channels: List[DvrChannelConfig]
    restart_result: Optional[str] = None


class DvrConfigUpdateRequest(BaseModel):
    ip: Optional[str] = Field(default=None, min_length=1, max_length=128)
    port: Optional[int] = Field(default=None, ge=1, le=65535)
    username: Optional[str] = Field(default=None, min_length=1, max_length=64)
    password: Optional[str] = Field(default=None, max_length=128)
    cooldown_seconds: Optional[float] = Field(default=None, ge=0.0, le=300.0)
    audio_output_device: Optional[str] = Field(default=None, max_length=64)
    audio_volume_percent: Optional[int] = Field(default=None, ge=0, le=100)
    tts_voice: Optional[str] = Field(default=None, max_length=32)
    tts_speed_wpm: Optional[int] = Field(default=None, ge=80, le=300)
    bridge_enabled: Optional[bool] = None
    channels: Optional[List[DvrChannelConfig]] = None


class DvrTestRequest(BaseModel):
    channel: Optional[int] = Field(default=None, ge=0, le=7)


class VersionStatusResponse(BaseModel):
    current_version: str
    git_commit: str = "local"
    repo_url: str = ""
    branch: str = "main"
    update_available: bool = False
    latest_version: Optional[str] = None
    last_checked_at: Optional[datetime] = None
    update_in_progress: bool = False
    last_update_status: str = "idle"
    last_update_log: str = ""


class UpdateRepoConfigRequest(BaseModel):
    repo_url: str = Field(default="", max_length=256)
    branch: str = Field(default="main", min_length=1, max_length=64)


class SystemSnapshot(BaseModel):
    version: str = "1.0.0"
    hardware_driver: str
    server_time: datetime
    relays: List[RelayState]
    sensors: List[SensorState]
    alarm: AlarmState
    aux_alarm: AuxAlarmStatus
    recent_events: List[EventLogEntry] = Field(default_factory=list)
    paired_access: DeviceAccess | None = None
