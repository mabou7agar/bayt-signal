from __future__ import annotations

import logging
from functools import lru_cache
from typing import Annotated, List
from urllib.parse import urlsplit

from pydantic import Field, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )

    host: str = "127.0.0.1"
    port: int = 8000
    log_level: str = "INFO"

    # Hardware mode: "auto", "gpio", "mock"
    hardware_mode: str = "auto"

    # 4-Relay module defaults (BCM pin numbering for Raspberry Pi 2 40-pin header)
    relay_1_pin: int = 17
    relay_1_name: str = "Living Room Light"
    relay_2_pin: int = 27
    relay_2_name: str = "Entrance Light"
    relay_3_pin: int = 22
    relay_3_name: str = "Auxiliary Relay"
    relay_4_pin: int = 23
    relay_4_name: str = "Alarm Siren"

    relay_active_low: bool = True
    alarm_relay_id: int = Field(default=4, ge=1, le=4)
    alarm_default_snooze_minutes: int = Field(default=5, ge=1, le=120)
    alarm_max_siren_seconds: int = Field(default=0, ge=0, le=86400)

    # Raspberry Pi 2 3.5mm AUX Audio Alarm Output
    aux_alarm_enabled: bool = True
    aux_audio_device: str = "default"  # e.g., "default" or "plughw:0,0" for Pi 2 3.5mm jack
    aux_alarm_sound_path: str = ""  # Optional custom .wav or .mp3 path; auto-generates siren WAV if blank
    aux_alarm_volume: int = Field(default=90, ge=0, le=100)
    aux_alarm_dry_run: bool = False

    sensors_enabled: bool = True
    # General-purpose inputs on the Pi 2 header. Leave ID, I2C, SPI and
    # serial pins out of the default set. Relay assignments take precedence.
    sensor_input_pins: tuple[Annotated[int, Field(ge=2, le=27)], ...] = (
        4, 5, 6, 12, 13, 16, 17, 19, 22, 23, 24, 25, 26, 27,
    )
    # Only permit expansion on BCM pins explicitly approved for wired relay outputs.
    relay_output_pins: tuple[Annotated[int, Field(ge=2, le=27)], ...] = ()

    database_path: str = "./data/father_home.db"

    # Security
    api_key: str = "dev-local-api-key"
    require_cf_access: bool = False
    cf_expected_client_id: str = ""
    pairing_enabled: bool = True
    pairing_host: str = ""  # Auto-select the controller's private LAN IPv4 address.
    pairing_port: int = Field(default=8443, ge=1024, le=65535)
    pairing_remote_origin: str = ""
    pairing_remote_client_id: str = ""
    pairing_remote_client_secret: str = ""

    @field_validator("pairing_remote_origin")
    @classmethod
    def validate_pairing_remote_origin(cls, value: str) -> str:
        origin = value.strip().rstrip("/")
        if not origin:
            return ""
        url = urlsplit(origin)
        if (
            url.scheme != "https" or not url.hostname or "." not in url.hostname
            or url.netloc != url.hostname or url.path or url.query or url.fragment
            or origin != f"https://{url.hostname}"
        ):
            raise ValueError("Pairing remote origin must be a public HTTPS hostname")
        return origin

    @property
    def remote_pairing_enabled(self) -> bool:
        return bool(
            self.pairing_enabled and self.require_cf_access
            and self.host in ("127.0.0.1", "::1")
            and self.pairing_remote_origin and self.pairing_remote_client_id
            and self.pairing_remote_client_secret
        )

    @model_validator(mode="after")
    def report_incomplete_remote_pairing(self) -> Settings:
        if self.pairing_remote_origin and not self.remote_pairing_enabled:
            logging.getLogger(__name__).warning(
                "Remote pairing requires a loopback origin, Cloudflare Access, "
                "enabled pairing and both service token credentials"
            )
        return self

    # Firebase Cloud Messaging
    firebase_credentials_path: str = ""

    # AD-1A08 / Dahua DVR Voice Alert Config (shared with ../dvr-voice)
    dvr_config_path: str = "../dvr-voice/config.yaml"

    # Versioning & Remote OTA Updates
    version_file_path: str = "../VERSION"
    update_repo_url: str = ""
    update_branch: str = "main"
    update_dry_run: bool = False

    def default_relays(self) -> List[dict]:
        return [
            {
                "id": 1,
                "name": self.relay_1_name,
                "pin": self.relay_1_pin,
                "active_low": self.relay_active_low,
                "is_alarm_relay": self.alarm_relay_id == 1,
            },
            {
                "id": 2,
                "name": self.relay_2_name,
                "pin": self.relay_2_pin,
                "active_low": self.relay_active_low,
                "is_alarm_relay": self.alarm_relay_id == 2,
            },
            {
                "id": 3,
                "name": self.relay_3_name,
                "pin": self.relay_3_pin,
                "active_low": self.relay_active_low,
                "is_alarm_relay": self.alarm_relay_id == 3,
            },
            {
                "id": 4,
                "name": self.relay_4_name,
                "pin": self.relay_4_pin,
                "active_low": self.relay_active_low,
                "is_alarm_relay": self.alarm_relay_id == 4,
            },
        ]

    def default_sensors(self) -> List[dict]:
        return [
            {
                "id": "sensor_door_main",
                "name": "Front Door Contact",
                "sensor_type": "door",
                "pin": 5,
                "pull_up": True,
                "active_high": True,  # Open circuit (HIGH with pull-up) means door opened
                "armed": False,
                "triggers_alarm": True,
                "debounce_ms": 250,
            },
            {
                "id": "sensor_pir_hall",
                "name": "Hallway Motion (PIR)",
                "sensor_type": "motion",
                "pin": 6,
                "pull_up": False,
                "active_high": True,  # HC-SR501 outputs HIGH on motion
                "armed": False,
                "triggers_alarm": True,
                "debounce_ms": 500,
            },
            {
                "id": "sensor_gas_kitchen",
                "name": "Gas / Smoke Detector",
                "sensor_type": "smoke_gas",
                "pin": 13,
                "pull_up": True,
                "active_high": False,  # MQ-2/MQ-5 DO pin typically pulls LOW on alert
                "armed": False,
                "triggers_alarm": True,
                "debounce_ms": 300,
            },
            {
                "id": "sensor_aux",
                "name": "Auxiliary Input",
                "sensor_type": "generic",
                "pin": 19,
                "pull_up": True,
                "active_high": False,
                "armed": False,
                "triggers_alarm": True,
                "debounce_ms": 300,
            },
        ]


@lru_cache
def get_settings() -> Settings:
    return Settings()
