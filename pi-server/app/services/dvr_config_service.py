from __future__ import annotations

import asyncio
import copy
import logging
import os
import platform
import shutil
import subprocess
import threading
from typing import Dict, Optional

import yaml

from ..database import Database
from ..mobile_dvr_models import MobileDvrChannelSettings, MobileDvrSettings
from ..pairing_models import DeviceRole

logger = logging.getLogger(__name__)


DEFAULT_DVR_CONFIG: dict = {
    "dvr": {
        "ip": "192.168.1.108",
        "port": 80,
        "username": "admin",
        "password": "",
        "codes": ["VideoMotion"],
        "reconnect_min_seconds": 2.0,
        "reconnect_max_seconds": 60.0,
        "connect_timeout_seconds": 10.0,
        "read_timeout_seconds": 90.0,
    },
    "alerts": {
        "cooldown_seconds": 5.0,
        "max_queue_size": 16,
        "dedupe_queued_channels": True,
    },
    "audio": {
        "output_device": "default",
        "volume_percent": 90,
        "tts_voice": "en",
        "tts_speed_wpm": 155,
        "dry_run": False,
    },
    "channels": {
        0: {"name": "Front Gate", "enabled": True, "audio_file": "./sounds/ch0_front_gate.wav", "tts_fallback": "Motion detected at Camera 1, Front Gate"},
        1: {"name": "Main Entrance", "enabled": True, "audio_file": "./sounds/ch1_main_entrance.wav", "tts_fallback": "Motion detected at Camera 2, Main Entrance"},
        2: {"name": "Driveway", "enabled": True, "audio_file": "./sounds/ch2_driveway.wav", "tts_fallback": "Motion detected at Camera 3, Driveway"},
        3: {"name": "Backyard", "enabled": True, "audio_file": "./sounds/ch3_backyard.wav", "tts_fallback": "Motion detected at Camera 4, Backyard"},
        4: {"name": "Side Passage", "enabled": True, "audio_file": "./sounds/ch4_side_passage.wav", "tts_fallback": "Motion detected at Camera 5, Side Passage"},
        5: {"name": "Garage", "enabled": True, "audio_file": "./sounds/ch5_garage.wav", "tts_fallback": "Motion detected at Camera 6, Garage"},
        6: {"name": "Staircase", "enabled": True, "audio_file": "./sounds/ch6_staircase.wav", "tts_fallback": "Motion detected at Camera 7, Staircase"},
        7: {"name": "Roof Terrace", "enabled": True, "audio_file": "./sounds/ch7_roof_terrace.wav", "tts_fallback": "Motion detected at Camera 8, Roof Terrace"},
    },
    "father_home_bridge": {
        "enabled": False,
        "base_url": "http://127.0.0.1:8000",
        "api_key": "",
        "trigger_alarm_channels": [],
    },
}


class DvrPasswordRequired(ValueError):
    pass


class DvrRelayUnavailable(ValueError):
    pass


class DvrConfigService:
    """Reads, updates, restarts, and tests the AD-1A08 (Dahua XVR1A08) dvr-voice service."""

    def __init__(
        self,
        config_path: str,
        db: Database,
        app_api_key: str,
        dry_run: bool = False,
    ) -> None:
        self._config_path = os.path.abspath(config_path)
        self._dvr_dir = os.path.dirname(self._config_path)
        self._db = db
        self._app_api_key = app_api_key
        self._dry_run = dry_run
        self._is_linux = platform.system().lower() == "linux"
        self._config_lock = threading.Lock()

    def _load_raw(self) -> dict:
        data = copy.deepcopy(DEFAULT_DVR_CONFIG)
        if os.path.exists(self._config_path):
            try:
                with open(self._config_path, "r", encoding="utf-8") as f:
                    loaded = yaml.safe_load(f) or {}
                for section in ("dvr", "alerts", "audio", "father_home_bridge"):
                    if isinstance(loaded.get(section), dict):
                        data[section].update(loaded[section])
                if isinstance(loaded.get("channels"), dict):
                    merged_channels: Dict[int, dict] = {}
                    for idx in range(8):
                        base = dict(data["channels"][idx])
                        override = loaded["channels"].get(idx) or loaded["channels"].get(str(idx))
                        if isinstance(override, dict):
                            base.update(override)
                        merged_channels[idx] = base
                    data["channels"] = merged_channels
            except Exception:
                logger.exception("Failed reading DVR config at %s; falling back to defaults", self._config_path)
        return data

    def _save_raw(self, data: dict) -> None:
        os.makedirs(self._dvr_dir, exist_ok=True)
        tmp_path = f"{self._config_path}.tmp"
        with open(tmp_path, "w", encoding="utf-8") as f:
            yaml.safe_dump(data, f, sort_keys=False, allow_unicode=True)
        os.replace(tmp_path, self._config_path)

    def _service_status(self) -> str:
        if self._dry_run or not self._is_linux:
            return "mock_ready"
        if not shutil.which("systemctl"):
            return "unknown"
        res = subprocess.run(
            ["systemctl", "is-active", "dvr-voice.service"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        out = (res.stdout or "").strip()
        return out or "inactive"

    def _restart_service(self) -> str:
        if self._dry_run or not self._is_linux:
            return "mock_restarted"
        if not shutil.which("systemctl"):
            return "not_available"
        cmd = ["sudo", "-n", "systemctl", "restart", "dvr-voice.service"] if shutil.which("sudo") else ["systemctl", "restart", "dvr-voice.service"]
        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=12, check=False)
        except (OSError, subprocess.TimeoutExpired):
            logger.warning("DVR configuration saved, but dvr-voice.service did not restart")
            return "saved_restart_manual"
        if res.returncode == 0:
            return "restarted"
        logger.warning("Could not restart dvr-voice.service automatically: %s", (res.stderr or "").strip())
        return "saved_restart_manual"

    @staticmethod
    def _public_channels(raw: dict) -> list[dict]:
        trigger_set = {int(c) for c in raw["father_home_bridge"].get("trigger_alarm_channels", [])}
        channels = []
        for idx in range(8):
            ch = raw["channels"].get(idx, {})
            rule = ch.get("alarm_rule", {}) if isinstance(ch.get("alarm_rule"), dict) else {}
            channels.append(
                {
                    "index": idx,
                    "name": str(ch.get("name", f"Camera {idx + 1}")),
                    "enabled": bool(ch.get("enabled", True)),
                    "audio_file": str(ch.get("audio_file", "")),
                    "tts_fallback": str(ch.get("tts_fallback", f"Motion detected on Camera {idx + 1}")),
                    "triggers_alarm": idx in trigger_set,
                    "alarm_relay_id": int(rule.get("relay_id", 4)),
                    "alarm_mode": str(rule.get("mode", "continuous")),
                    "alarm_delay_seconds": float(rule.get("delay_seconds", 0.0)),
                    "alarm_on_seconds": float(rule.get("on_seconds", 5.0)),
                    "alarm_off_seconds": float(rule.get("off_seconds", 3.0)),
                    "alarm_repeat_count": int(rule.get("repeat_count", 0)),
                    "alarm_stop_after_seconds": float(rule.get("stop_after_seconds", 0.0)),
                }
            )

        return channels

    def get_public_config(self) -> dict:
        raw = self._load_raw()
        dvr = raw["dvr"]
        alerts = raw["alerts"]
        audio = raw["audio"]
        bridge = raw["father_home_bridge"]
        return {
            "config_path": self._config_path,
            "service_status": self._service_status(),
            "ip": str(dvr.get("ip", "192.168.1.108")),
            "port": int(dvr.get("port", 80)),
            "username": str(dvr.get("username", "admin")),
            "has_password": bool(dvr.get("password")),
            "cooldown_seconds": float(alerts.get("cooldown_seconds", 5.0)),
            "audio_output_device": str(audio.get("output_device", "default")),
            "audio_volume_percent": int(audio.get("volume_percent", 90)),
            "tts_voice": str(audio.get("tts_voice", "en")),
            "tts_speed_wpm": int(audio.get("tts_speed_wpm", 155)),
            "bridge_enabled": bool(bridge.get("enabled", False)),
            "channels": self._public_channels(raw),
        }

    async def update_config(self, payload: dict) -> dict:
        return await asyncio.to_thread(self._update_config_sync, payload)

    def _update_config_sync(self, payload: dict) -> dict:
        with self._config_lock:
            return self._write_config(self._load_raw(), payload)

    async def update_mobile_settings(self, settings: MobileDvrSettings, actor_id: str | None = None) -> dict:
        return await asyncio.to_thread(self._update_mobile_settings_sync, settings, actor_id)

    def _update_mobile_settings_sync(self, settings: MobileDvrSettings, actor_id: str | None) -> dict:
        payload = settings.model_dump(exclude_none=True)
        with self._config_lock:
            self.check_mobile_access(actor_id)
            raw = self._load_raw()
            dvr = raw["dvr"]
            changed_destination = any(
                key in payload and str(payload[key]) != str(dvr[key])
                for key in ("ip", "port", "username")
            )
            if changed_destination and dvr.get("password") and not payload.get("password"):
                raise DvrPasswordRequired("Re-enter the DVR password when changing its connection.")
            return self._write_config(raw, payload)

    async def update_mobile_channel(
        self, index: int, settings: MobileDvrChannelSettings, actor_id: str | None = None,
    ) -> dict:
        return await asyncio.to_thread(self._update_mobile_channel_sync, index, settings, actor_id)

    def _update_mobile_channel_sync(
        self, index: int, settings: MobileDvrChannelSettings, actor_id: str | None,
    ) -> dict:
        with self._config_lock:
            self.check_mobile_access(actor_id)
            raw = self._load_raw()
            channel = {"index": index, **settings.model_dump(mode="json")}
            return self._write_config(raw, {"channels": [channel]}, replace_channels=False)

    def _write_config(self, raw: dict, payload: dict, *, replace_channels: bool = True) -> dict:

        if payload.get("ip") is not None:
            raw["dvr"]["ip"] = str(payload["ip"]).strip()
        if payload.get("port") is not None:
            raw["dvr"]["port"] = int(payload["port"])
        if payload.get("username") is not None:
            raw["dvr"]["username"] = str(payload["username"]).strip()
        # Only overwrite DVR password when caller supplies a non-empty value
        if payload.get("password"):
            raw["dvr"]["password"] = str(payload["password"])

        if payload.get("cooldown_seconds") is not None:
            raw["alerts"]["cooldown_seconds"] = float(payload["cooldown_seconds"])
        if payload.get("audio_output_device") is not None:
            raw["audio"]["output_device"] = str(payload["audio_output_device"]).strip() or "default"
        if payload.get("audio_volume_percent") is not None:
            raw["audio"]["volume_percent"] = max(0, min(100, int(payload["audio_volume_percent"])))
        if payload.get("tts_voice") is not None:
            raw["audio"]["tts_voice"] = str(payload["tts_voice"]).strip() or "en"
        if payload.get("tts_speed_wpm") is not None:
            raw["audio"]["tts_speed_wpm"] = max(80, min(300, int(payload["tts_speed_wpm"])))

        if payload.get("bridge_enabled") is not None:
            raw["father_home_bridge"]["enabled"] = bool(payload["bridge_enabled"])
            # Automatically wire local Father Home API key when enabling the alarm bridge
            if raw["father_home_bridge"]["enabled"] and not raw["father_home_bridge"].get("api_key"):
                raw["father_home_bridge"]["api_key"] = self._app_api_key

        if isinstance(payload.get("channels"), list):
            trigger_channels: set[int] = (
                set() if replace_channels else
                {int(channel) for channel in raw["father_home_bridge"].get("trigger_alarm_channels", [])}
            )
            for item in payload["channels"]:
                idx = int(item["index"])
                if not (0 <= idx <= 7):
                    continue
                ch_entry = raw["channels"].setdefault(idx, {})
                ch_entry["name"] = str(item.get("name", f"Camera {idx + 1}")).strip() or f"Camera {idx + 1}"
                ch_entry["enabled"] = bool(item.get("enabled", True))
                if replace_channels:
                    ch_entry["audio_file"] = str(item.get("audio_file", "")).strip()
                ch_entry["tts_fallback"] = str(
                    item.get("tts_fallback", f"Motion detected on Camera {idx + 1}")
                ).strip()
                raw_mode = item.get("alarm_mode", "continuous")
                mode_val = getattr(raw_mode, "value", raw_mode)
                relay_id = int(item.get("alarm_relay_id", 4))
                if not self._db.has_relay(relay_id):
                    raise DvrRelayUnavailable("Select an installed relay")
                ch_entry["alarm_rule"] = {
                    "relay_id": relay_id,
                    "mode": "pulse" if str(mode_val).lower() == "pulse" else "continuous",
                    "delay_seconds": max(0.0, float(item.get("alarm_delay_seconds", 0.0))),
                    "on_seconds": max(0.05, float(item.get("alarm_on_seconds", 5.0))),
                    "off_seconds": max(0.05, float(item.get("alarm_off_seconds", 3.0))),
                    "repeat_count": max(0, int(item.get("alarm_repeat_count", 0))),
                    "stop_after_seconds": max(0.0, float(item.get("alarm_stop_after_seconds", 0.0))),
                }
                if item.get("triggers_alarm"):
                    trigger_channels.add(idx)
                else:
                    trigger_channels.discard(idx)
            raw["father_home_bridge"]["trigger_alarm_channels"] = sorted(trigger_channels)

        self._save_raw(raw)
        restart_result = self._restart_service()
        self._db.add_event(
            category="system",
            action="dvr_config_updated",
            details=f"DVR config saved (IP={raw['dvr']['ip']}:{raw['dvr']['port']}, bridge={raw['father_home_bridge']['enabled']}, service={restart_result})",
        )
        pub = self.get_public_config()
        pub["restart_result"] = restart_result
        return pub

    def check_mobile_access(self, actor_id: str | None) -> bool:
        if actor_id is not None:
            self._db.require_paired_role(actor_id, DeviceRole.FULL)
        return True

    async def test_voice(self, channel: Optional[int] = None, *, actor_id: str | None = None) -> dict:
        return await asyncio.to_thread(self._test_voice_sync, channel, actor_id)

    def _test_voice_sync(self, channel: Optional[int], actor_id: str | None) -> dict:
        self.check_mobile_access(actor_id)
        raw = self._load_raw()
        target_desc = f"Camera {channel + 1} (ch{channel})" if channel is not None else "all 8 cameras"
        if self._dry_run:
            self._db.add_event(
                category="system",
                action="dvr_voice_test",
                details=f"[DRY-RUN] Tested DVR voice alert for {target_desc}",
            )
            return {"played": True, "dry_run": True, "channel": channel, "message": f"Tested {target_desc}"}

        main_py = os.path.join(self._dvr_dir, "main.py")
        venv_py = os.path.join(self._dvr_dir, ".venv", "bin", "python")
        py_bin = venv_py if os.path.exists(venv_py) else shutil.which("python3")
        if not py_bin or not os.path.exists(main_py):
            return {"played": False, "dry_run": False, "channel": channel, "message": "dvr-voice/main.py not found"}

        cmd = [py_bin, main_py, "--config", self._config_path, "--test"]
        if channel is not None:
            cmd.extend(["--channel", str(channel)])

        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=30, check=False)
        except (OSError, subprocess.TimeoutExpired):
            return {"played": False, "dry_run": False, "channel": channel, "message": "Playback did not complete"}
        ok = res.returncode == 0
        self._db.add_event(
            category="system",
            action="dvr_voice_test",
            details=f"Tested DVR voice alert for {target_desc} (ok={ok})",
        )
        return {
            "played": ok,
            "dry_run": False,
            "channel": channel,
            "message": f"Played voice test for {target_desc}" if ok else (res.stderr or "Playback failed").strip(),
        }
