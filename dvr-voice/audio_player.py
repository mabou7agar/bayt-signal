from __future__ import annotations

import logging
import os
import platform
import queue
import shutil
import subprocess
import threading
from dataclasses import dataclass
from typing import Callable, Optional, Set

logger = logging.getLogger(__name__)


@dataclass(frozen=True)
class VoiceAlert:
    channel: int
    camera_name: str
    audio_file: Optional[str]
    tts_text: str


class AudioPlayerQueue:
    """
    Lightweight, non-blocking sequential voice alert queue optimized for Raspberry Pi 2.

    - Plays `.mp3` via `mpg123` or `.wav` via `aplay` (or `afplay` on macOS)
    - Falls back automatically to `espeak-ng` (or `espeak` / macOS `say`) if the channel's
      audio file is missing
    - Guarantees alerts from different camera channels play one-by-one without overlapping
    """

    def __init__(
        self,
        output_device: str = "default",
        volume_percent: int = 90,
        tts_voice: str = "en",
        tts_speed_wpm: int = 155,
        max_queue_size: int = 16,
        dedupe_queued_channels: bool = True,
        dry_run: bool = False,
        base_dir: str = ".",
        on_played: Optional[Callable[[VoiceAlert, str], None]] = None,
    ) -> None:
        self._output_device = (output_device or "default").strip()
        self._volume_percent = max(0, min(100, int(volume_percent)))
        self._tts_voice = tts_voice
        self._tts_speed_wpm = int(tts_speed_wpm)
        self._dedupe_queued = dedupe_queued_channels
        self._dry_run = dry_run
        self._base_dir = os.path.abspath(base_dir)
        self._on_played = on_played

        self._queue: queue.Queue[Optional[VoiceAlert]] = queue.Queue(maxsize=max(1, max_queue_size))
        self._queued_channels: Set[int] = set()
        self._lock = threading.Lock()
        self._stop_event = threading.Event()
        self._worker: Optional[threading.Thread] = None

    def start(self) -> None:
        if self._worker is not None and self._worker.is_alive():
            return
        self._stop_event.clear()
        self._apply_alsa_volume()
        self._worker = threading.Thread(
            target=self._worker_loop,
            name="dvr-audio-queue",
            daemon=True,
        )
        self._worker.start()
        logger.info(
            "AudioPlayerQueue started (device=%s, dry_run=%s)",
            self._output_device,
            self._dry_run,
        )

    def stop(self, drain: bool = False, timeout: float = 5.0) -> None:
        if drain:
            try:
                self._queue.put(None, timeout=1.0)
            except queue.Full:
                pass
        else:
            self._stop_event.set()
            # Clear pending items quickly on immediate shutdown
            while True:
                try:
                    self._queue.get_nowait()
                    self._queue.task_done()
                except queue.Empty:
                    break
            try:
                self._queue.put_nowait(None)
            except queue.Full:
                pass

        if self._worker is not None and self._worker.is_alive():
            self._worker.join(timeout=timeout)
        self._worker = None

    def wait_until_empty(self) -> None:
        self._queue.join()

    def enqueue(self, alert: VoiceAlert) -> bool:
        """Non-blocking enqueue. Returns True if queued, False if deduplicated or full."""
        with self._lock:
            if self._dedupe_queued and alert.channel in self._queued_channels:
                logger.debug("Channel %d already queued for playback; skipping duplicate", alert.channel)
                return False
            try:
                self._queue.put_nowait(alert)
                self._queued_channels.add(alert.channel)
                logger.info(
                    "Queued voice alert for channel %d (%s)",
                    alert.channel,
                    alert.camera_name,
                )
                return True
            except queue.Full:
                logger.warning(
                    "Audio queue full (%d items); dropping alert for channel %d",
                    self._queue.maxsize,
                    alert.channel,
                )
                return False

    def _resolve_path(self, path_str: Optional[str]) -> Optional[str]:
        if not path_str:
            return None
        candidate = path_str if os.path.isabs(path_str) else os.path.join(self._base_dir, path_str)
        return candidate if os.path.isfile(candidate) else None

    def _apply_alsa_volume(self) -> None:
        if self._dry_run or platform.system().lower() != "linux":
            return
        amixer = shutil.which("amixer")
        if not amixer:
            return
        for control in ("Headphone", "PCM", "Master"):
            try:
                res = subprocess.run(
                    [amixer, "sset", control, f"{self._volume_percent}%"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=2,
                    check=False,
                )
                if res.returncode == 0:
                    return
            except Exception:
                continue

    def _build_file_command(self, filepath: str) -> Optional[list[str]]:
        ext = os.path.splitext(filepath)[1].lower()
        sys_name = platform.system().lower()

        if sys_name == "linux":
            if ext == ".mp3" and shutil.which("mpg123"):
                cmd = ["mpg123", "-q"]
                if self._output_device and self._output_device != "default":
                    cmd.extend(["-a", self._output_device])
                cmd.append(filepath)
                return cmd
            if ext == ".wav" and shutil.which("aplay"):
                cmd = ["aplay", "-q"]
                if self._output_device and self._output_device != "default":
                    cmd.extend(["-D", self._output_device])
                cmd.append(filepath)
                return cmd
            if shutil.which("mpg123") and ext == ".mp3":
                return ["mpg123", "-q", filepath]
            if shutil.which("ffplay"):
                return ["ffplay", "-nodisp", "-autoexit", "-loglevel", "quiet", filepath]
        elif sys_name == "darwin":
            if shutil.which("afplay"):
                vol = max(0.1, self._volume_percent / 100.0)
                return ["afplay", "-v", f"{vol:.2f}", filepath]

        return None

    def _build_tts_command(self, text: str) -> Optional[list[str]]:
        for binary in ("espeak-ng", "espeak"):
            if shutil.which(binary):
                return [
                    binary,
                    "-v",
                    self._tts_voice,
                    "-s",
                    str(self._tts_speed_wpm),
                    text,
                ]
        if platform.system().lower() == "darwin" and shutil.which("say"):
            return ["say", text]
        return None

    def _play_alert(self, alert: VoiceAlert) -> str:
        resolved_file = self._resolve_path(alert.audio_file)

        if self._dry_run:
            method = f"dry_run:file:{os.path.basename(resolved_file)}" if resolved_file else f"dry_run:tts:{alert.tts_text}"
            logger.info("[DRY-RUN AUDIO] ch=%d (%s) -> %s", alert.channel, alert.camera_name, method)
            return method

        if resolved_file:
            cmd = self._build_file_command(resolved_file)
            if cmd:
                logger.info("Playing audio file for ch=%d: %s", alert.channel, resolved_file)
                subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
                return f"file:{os.path.basename(resolved_file)}"
            logger.warning("Audio file exists (%s) but no compatible player found; trying TTS fallback", resolved_file)

        tts_cmd = self._build_tts_command(alert.tts_text)
        if tts_cmd:
            logger.info("Playing TTS fallback for ch=%d: %s", alert.channel, alert.tts_text)
            subprocess.run(tts_cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            return f"tts:{tts_cmd[0]}"

        logger.warning(
            "No audio player or TTS engine available for ch=%d (%s)",
            alert.channel,
            alert.camera_name,
        )
        return "noop:no_player"

    def _worker_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                alert = self._queue.get(timeout=0.5)
            except queue.Empty:
                continue

            if alert is None:
                self._queue.task_done()
                break

            try:
                with self._lock:
                    self._queued_channels.discard(alert.channel)
                method = self._play_alert(alert)
                if self._on_played is not None:
                    self._on_played(alert, method)
            except Exception:
                logger.exception("Error playing voice alert for channel %d", alert.channel)
            finally:
                self._queue.task_done()
