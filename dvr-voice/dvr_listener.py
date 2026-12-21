from __future__ import annotations

import logging
import re
import threading
import time
from typing import Callable, Dict, List, Optional, Tuple

import requests
from requests.auth import HTTPDigestAuth

from audio_player import AudioPlayerQueue, VoiceAlert

logger = logging.getLogger(__name__)

# Matches Dahua EventManager stream lines such as:
#   Code=VideoMotion;action=Start;index=2
#   Code=VideoMotion;action=Start;index=0;data={...}
EVENT_LINE_RE = re.compile(
    r"Code=(?P<code>[^;\r\n]+);action=(?P<action>[^;\r\n]+);index=(?P<index>\d+)",
    re.IGNORECASE,
)


def parse_dahua_event_line(line: str) -> Optional[Tuple[str, str, int]]:
    """
    Parse a single Dahua EventManager line.
    Returns (code, action, channel_index) or None if the line is a boundary/header/heartbeat.
    """
    match = EVENT_LINE_RE.search(line)
    if not match:
        return None
    return (
        match.group("code").strip(),
        match.group("action").strip(),
        int(match.group("index")),
    )


class CooldownTracker:
    """Thread-safe per-channel cooldown tracker to suppress continuous-motion spam."""

    def __init__(
        self,
        cooldown_seconds: float = 5.0,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._cooldown = max(0.0, float(cooldown_seconds))
        self._clock = clock
        self._last_fired: Dict[int, float] = {}
        self._lock = threading.Lock()

    def allow(self, channel: int) -> bool:
        now = self._clock()
        with self._lock:
            prev = self._last_fired.get(channel)
            if prev is not None and (now - prev) < self._cooldown:
                return False
            self._last_fired[channel] = now
            return True


class DahuaDVRListener:
    """
    Connects to a Dahua / OEM (AD-1A08 / XVR1A08) DVR HTTP EventManager stream with
    HTTP Digest Authentication, parses VideoMotion Start events (channels 0-7),
    enforces per-channel cooldowns, queues sequential voice alerts, and reconnects
    automatically with exponential backoff if the DVR reboots or drops the stream.
    """

    def __init__(
        self,
        config: dict,
        audio_queue: AudioPlayerQueue,
        stop_event: Optional[threading.Event] = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._config = config
        self._audio_queue = audio_queue
        self._stop_event = stop_event or threading.Event()

        dvr_cfg = config.get("dvr", {})
        self._ip: str = str(dvr_cfg.get("ip", "192.168.1.108")).strip()
        self._port: int = int(dvr_cfg.get("port", 80))
        self._username: str = str(dvr_cfg.get("username", "admin"))
        self._password: str = str(dvr_cfg.get("password", ""))
        self._codes: List[str] = list(dvr_cfg.get("codes", ["VideoMotion"]))
        self._reconnect_min: float = float(dvr_cfg.get("reconnect_min_seconds", 2.0))
        self._reconnect_max: float = float(dvr_cfg.get("reconnect_max_seconds", 60.0))
        self._connect_timeout: float = float(dvr_cfg.get("connect_timeout_seconds", 10.0))
        self._read_timeout: float = float(dvr_cfg.get("read_timeout_seconds", 90.0))

        alerts_cfg = config.get("alerts", {})
        self._cooldown = CooldownTracker(
            cooldown_seconds=float(alerts_cfg.get("cooldown_seconds", 5.0)),
            clock=clock,
        )

        # Normalize channel keys to int (0..7)
        raw_channels = config.get("channels", {})
        self._channels: Dict[int, dict] = {
            int(k): v for k, v in raw_channels.items()
        }

        bridge_cfg = config.get("father_home_bridge", {})
        self._bridge_enabled: bool = bool(bridge_cfg.get("enabled", False))
        self._bridge_base_url: str = str(bridge_cfg.get("base_url", "http://127.0.0.1:8000")).rstrip("/")
        self._bridge_api_key: str = str(bridge_cfg.get("api_key", ""))
        self._bridge_channels: set[int] = {
            int(ch) for ch in bridge_cfg.get("trigger_alarm_channels", [])
        }

    @property
    def event_stream_url(self) -> str:
        codes_str = ",".join(self._codes)
        host = f"{self._ip}:{self._port}" if self._port != 80 else self._ip
        return f"http://{host}/cgi-bin/eventManager.cgi?action=attach&codes=[{codes_str}]"

    def handle_line(self, line: str | bytes) -> bool:
        """
        Process one raw line from the DVR multipart event stream.
        Returns True if a voice alert was enqueued, False otherwise.
        """
        text = line.decode("utf-8", errors="ignore") if isinstance(line, (bytes, bytearray)) else str(line)
        parsed = parse_dahua_event_line(text)
        if parsed is None:
            return False

        code, action, channel = parsed
        if code.lower() not in {c.lower() for c in self._codes}:
            return False
        if action.lower() != "start":
            return False
        if not (0 <= channel <= 7):
            logger.debug("Ignoring out-of-range channel index %d", channel)
            return False

        ch_cfg = self._channels.get(channel) or {}
        voice_enabled = ch_cfg.get("enabled", True)
        relay_enabled = self._bridge_enabled and channel in self._bridge_channels
        if not voice_enabled and not relay_enabled:
            logger.debug("Channel %d has no motion actions enabled", channel)
            return False

        if not self._cooldown.allow(channel):
            logger.debug("Channel %d within cooldown window; skipping duplicate alert", channel)
            return False

        camera_name = ch_cfg.get("name", f"Camera {channel + 1}")
        enqueued = False
        if voice_enabled:
            enqueued = self._audio_queue.enqueue(VoiceAlert(
                channel=channel,
                camera_name=camera_name,
                audio_file=ch_cfg.get("audio_file"),
                tts_text=ch_cfg.get("tts_fallback", f"Motion detected on Camera {channel + 1}, {camera_name}"),
            ))

        if relay_enabled:
            threading.Thread(
                target=self._notify_father_home_bridge,
                args=(channel, camera_name),
                daemon=True,
            ).start()

        return enqueued

    def _notify_father_home_bridge(self, channel: int, camera_name: str) -> None:
        if not self._bridge_api_key:
            logger.warning("father_home_bridge enabled, but api_key is empty")
            return
        ch_cfg = self._channels.get(channel, {})
        rule = ch_cfg.get("alarm_rule", {}) if isinstance(ch_cfg, dict) else {}
        payload = {
            "source": f"dvr_ch{channel}",
            "message": f"DVR Motion on Camera {channel + 1} ({camera_name})",
            "relay_id": int(rule.get("relay_id", 4)),
            "mode": str(rule.get("mode", "continuous")),
            "delay_seconds": float(rule.get("delay_seconds", 0.0)),
            "on_seconds": float(rule.get("on_seconds", 5.0)),
            "off_seconds": float(rule.get("off_seconds", 3.0)),
            "repeat_count": int(rule.get("repeat_count", 0)),
            "stop_after_seconds": float(rule.get("stop_after_seconds", 0.0)),
        }
        try:
            response = requests.post(
                f"{self._bridge_base_url}/api/alarm/trigger",
                headers={"X-API-Key": self._bridge_api_key},
                json=payload,
                timeout=5,
            )
            response.raise_for_status()
        except requests.RequestException as exc:
            logger.warning("Failed notifying Father System Home bridge: %s", exc)

    def run_forever(self) -> None:
        """Main blocking loop with exponential backoff reconnection."""
        backoff = self._reconnect_min
        session = requests.Session()
        auth = HTTPDigestAuth(self._username, self._password)

        while not self._stop_event.is_set():
            url = self.event_stream_url
            logger.info("Connecting to Dahua DVR stream: %s", url)
            try:
                with session.get(
                    url,
                    auth=auth,
                    stream=True,
                    timeout=(self._connect_timeout, self._read_timeout),
                ) as response:
                    response.raise_for_status()
                    logger.info("Connected to DVR event stream (HTTP %d)", response.status_code)
                    # Reset backoff once connected cleanly
                    backoff = self._reconnect_min

                    for raw_line in response.iter_lines(chunk_size=1, decode_unicode=False):
                        if self._stop_event.is_set():
                            break
                        if not raw_line:
                            continue
                        self.handle_line(raw_line)

                if not self._stop_event.is_set():
                    logger.warning("DVR event stream closed by remote host; reconnecting...")
            except requests.RequestException as exc:
                logger.warning("DVR connection error (%s); retrying in %.1fs", exc, backoff)
            except Exception:
                logger.exception("Unexpected error in DVR listener; retrying in %.1fs", backoff)

            if self._stop_event.is_set():
                break

            # Interruptible sleep for exponential backoff
            self._stop_event.wait(timeout=backoff)
            backoff = min(self._reconnect_max, backoff * 2.0)

        session.close()
        logger.info("DahuaDVRListener stopped cleanly")
