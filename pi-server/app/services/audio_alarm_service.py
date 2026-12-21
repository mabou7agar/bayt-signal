from __future__ import annotations

import asyncio
import logging
import math
import os
import platform
import shutil
import struct
import subprocess
import wave
from typing import Optional

from ..database import Database
from .alsa_audio import PI_HEADPHONES_DEVICE, resolve_audio_device, set_playback_volume

logger = logging.getLogger(__name__)
_VOLUME_SETTING = "aux_alarm_volume"


def generate_siren_wav(output_path: str, duration_seconds: float = 2.4, sample_rate: int = 22050) -> str:
    """
    Generate a loud, crisp dual-tone alarm siren WAV file using pure Python stdlib.
    Ensures the Raspberry Pi 2 3.5mm AUX jack works out of the box without needing external audio files.
    """
    parent = os.path.dirname(os.path.abspath(output_path))
    os.makedirs(parent, exist_ok=True)

    num_samples = int(duration_seconds * sample_rate)
    amplitude = 28000  # ~85% of 16-bit signed max to avoid clipping

    with wave.open(output_path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)  # 16-bit PCM
        wf.setframerate(sample_rate)

        frames = bytearray()
        phase = 0.0
        for i in range(num_samples):
            t = i / sample_rate
            # Alternating urgent alarm sweep between 780 Hz and 1380 Hz every 0.4s
            cycle = t % 0.8
            if cycle < 0.4:
                freq = 780.0 + (600.0 * (cycle / 0.4))
            else:
                freq = 1380.0 - (600.0 * ((cycle - 0.4) / 0.4))

            # Short silence gap at the very end of the cycle for crisp cadence
            env = 1.0 if (t % 0.8) < 0.74 else 0.0
            phase += 2.0 * math.pi * freq / sample_rate
            # Blend sine + slight 3rd harmonic for audible punch on small AUX speakers
            sample = (0.82 * math.sin(phase) + 0.18 * math.sin(3.0 * phase)) * env
            val = int(max(-32767, min(32767, sample * amplitude)))
            frames.extend(struct.pack("<h", val))

        wf.writeframes(bytes(frames))

    return output_path


class AuxAudioAlarmService:
    """
    Plays an audible looping alarm through the Raspberry Pi 2's 3.5mm AUX headphone jack
    (or system audio player in dev/mock mode) synchronized with AlarmService.

    - Starts looping automatically when the alarm is TRIGGERED (if enabled)
    - Stops immediately when the alarm is SNOOZED or DISMISSED/CLOSED
    - Supports ALSA `aplay` on Raspberry Pi 2 (3.5mm jack), `paplay`, `mpg123`/`ffplay` for MP3,
      or `afplay` on macOS.
    """

    def __init__(
        self,
        enabled: bool = True,
        audio_device: str = "auto",
        sound_path: str = "",
        volume_percent: int = 90,
        data_dir: str = "./data",
        dry_run: bool = False,
        db: Database | None = None,
    ) -> None:
        self._enabled = enabled
        self._audio_device = resolve_audio_device(audio_device)
        self._custom_sound_path = sound_path.strip()
        self._db = db
        saved_volume = db.get_setting(_VOLUME_SETTING) if db is not None else None
        self._volume_percent = max(0, min(100, volume_percent))
        if saved_volume is not None:
            try:
                self._volume_percent = max(0, min(100, int(saved_volume)))
            except ValueError:
                logger.warning("Ignoring invalid saved AUX volume")
        self._data_dir = data_dir
        self._dry_run = dry_run

        self._is_playing = False
        self._loop_task: Optional[asyncio.Task[None]] = None
        self._current_proc: Optional[subprocess.Popen[bytes]] = None
        self._lock = asyncio.Lock()

        self._default_wav_path = os.path.join(self._data_dir, "alarm_siren.wav")
        if not self._custom_sound_path and not os.path.exists(self._default_wav_path):
            try:
                generate_siren_wav(self._default_wav_path)
            except Exception:
                logger.exception("Failed to generate default AUX siren WAV")

    @property
    def enabled(self) -> bool:
        return self._enabled

    @property
    def is_playing(self) -> bool:
        return self._is_playing

    @property
    def volume_percent(self) -> int:
        return self._volume_percent

    @property
    def audio_device(self) -> str:
        return self._audio_device

    @property
    def active_sound_path(self) -> str:
        if self._custom_sound_path and os.path.exists(self._custom_sound_path):
            return self._custom_sound_path
        if not os.path.exists(self._default_wav_path):
            generate_siren_wav(self._default_wav_path)
        return self._default_wav_path

    def get_status(self) -> dict:
        return {
            "enabled": self._enabled,
            "is_playing": self._is_playing,
            "volume_percent": self._volume_percent,
            "audio_device": self._audio_device,
            "sound_file": os.path.basename(self.active_sound_path),
            "player_available": self._resolve_player_command(self.active_sound_path) is not None,
        }

    async def configure(
        self,
        enabled: Optional[bool] = None,
        volume_percent: Optional[int] = None,
        audio_device: Optional[str] = None,
    ) -> bool:
        async with self._lock:
            device_override = audio_device.strip() if audio_device else ""
            device = resolve_audio_device(device_override) if device_override else self._audio_device
            volume = self._volume_percent if volume_percent is None else max(0, min(100, volume_percent))
            if enabled is not None:
                self._enabled = bool(enabled)
            if volume_percent is not None or device_override:
                applied = await self._apply_volume(device, volume)
                if volume_percent is not None and device == PI_HEADPHONES_DEVICE and not applied:
                    return False
            if volume_percent is not None and self._db is not None:
                self._db.set_setting(_VOLUME_SETTING, str(volume))
            self._audio_device = device
            self._volume_percent = volume
            return True

    async def _apply_volume(self, device: str, volume: int) -> bool:
        if self._dry_run or platform.system() != "Linux":
            return True
        return await asyncio.to_thread(set_playback_volume, device, volume)

    def _resolve_player_command(self, filepath: str) -> Optional[list[str]]:
        ext = os.path.splitext(filepath)[1].lower()
        sys_name = platform.system().lower()

        if sys_name == "linux":
            if ext == ".wav" and shutil.which("aplay"):
                cmd = ["aplay", "-q"]
                if self._audio_device and self._audio_device != "default":
                    cmd.extend(["-D", self._audio_device])
                cmd.append(filepath)
                return cmd
            if ext == ".mp3" and shutil.which("mpg123"):
                cmd = ["mpg123", "-q"]
                if self._audio_device != "default":
                    cmd.extend(["-o", "alsa", "-a", self._audio_device])
                return [*cmd, filepath]
            if self._audio_device == "default" and ext == ".wav" and shutil.which("paplay"):
                return ["paplay", filepath]
            if self._audio_device == "default" and shutil.which("ffplay"):
                return ["ffplay", "-nodisp", "-autoexit", "-loglevel", "quiet", filepath]
        elif sys_name == "darwin":
            if shutil.which("afplay"):
                vol = self._volume_percent / 100.0
                return ["afplay", "-v", f"{vol:.2f}", filepath]

        return None

    async def start_alarm_loop(self) -> None:
        async with self._lock:
            if not self._enabled:
                logger.info("AUX audio alarm is disabled; skipping playback")
                return
            if self._is_playing and self._loop_task and not self._loop_task.done():
                return

            await self._apply_volume(self._audio_device, self._volume_percent)
            self._is_playing = True
            self._loop_task = asyncio.create_task(self._playback_loop())
            logger.info("AUX audio alarm loop started (device=%s, dry_run=%s)", self._audio_device, self._dry_run)

    async def stop(self) -> None:
        async with self._lock:
            self._is_playing = False
            task = self._loop_task
            self._loop_task = None
            self._terminate_process()

        if task is not None and not task.done():
            task.cancel()
            try:
                await task
            except asyncio.CancelledError:
                pass
        logger.info("AUX audio alarm stopped")

    async def play_test_tone(self) -> dict:
        """Plays the configured alarm sound once on the AUX output."""
        sound_file = self.active_sound_path
        if self._dry_run:
            logger.info("[AUX DRY-RUN] Played test tone from %s", sound_file)
            return {"played": True, "dry_run": True, "sound_file": os.path.basename(sound_file)}

        async with self._lock:
            if self._is_playing:
                return {"played": False, "dry_run": False, "error": "The AUX siren is already playing"}
            cmd = self._resolve_player_command(sound_file)
            if not cmd:
                return {"played": False, "dry_run": False, "error": "No player for the configured AUX output"}
            await self._apply_volume(self._audio_device, self._volume_percent)
        try:
            result = await asyncio.to_thread(
                subprocess.run,
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=30,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return {"played": False, "dry_run": False, "error": "AUX test playback failed"}
        if result.returncode != 0:
            return {"played": False, "dry_run": False, "error": "The audio player could not play the AUX tone"}
        return {"played": True, "dry_run": False, "sound_file": os.path.basename(sound_file)}

    def _terminate_process(self) -> None:
        proc = self._current_proc
        self._current_proc = None
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=1.5)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass

    def _run_single_blocking(self, cmd: list[str]) -> None:
        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            self._current_proc = proc
            proc.wait()
        except Exception as exc:
            logger.warning("AUX audio playback command failed (%s): %s", cmd[0], exc)
        finally:
            self._current_proc = None

    async def _playback_loop(self) -> None:
        try:
            while self._is_playing and self._enabled:
                if self._dry_run:
                    await asyncio.sleep(0.5)
                    continue

                cmd = self._resolve_player_command(self.active_sound_path)
                if not cmd:
                    logger.warning("No audio player available for AUX alarm; idling loop")
                    await asyncio.sleep(2.0)
                    continue

                await asyncio.to_thread(self._run_single_blocking, cmd)
                if self._is_playing:
                    await asyncio.sleep(0.15)
        except asyncio.CancelledError:
            self._terminate_process()
            raise
