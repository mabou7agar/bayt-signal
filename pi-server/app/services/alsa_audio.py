from __future__ import annotations

import logging
import platform
import shutil
import subprocess
from pathlib import Path

logger = logging.getLogger(__name__)
PI_HEADPHONES_DEVICE = "sysdefault:CARD=Headphones"


def resolve_audio_device(device: str) -> str:
    device = device.strip() or "auto"
    if device not in {"auto", "default"}:
        return device
    if platform.system() == "Linux" and Path("/proc/asound/Headphones").exists():
        return PI_HEADPHONES_DEVICE
    return "default"


def set_playback_volume(device: str, volume_percent: int) -> bool:
    if platform.system() != "Linux" or not (amixer := shutil.which("amixer")):
        return False

    pcm_type, _, address = device.partition(":")
    card = next((part[5:] for part in address.split(",") if part.startswith("CARD=")), "")
    if not card and pcm_type in {"hw", "plughw", "sysdefault", "dmix", "front"}:
        positional_card = address.split(",", 1)[0]
        if "=" not in positional_card:
            card = positional_card
    mixer = ["-D", f"hw:CARD={card}"] if card else []

    # Mapped percentages follow ALSA's perceptual volume scale.
    for control in ("Headphone", "PCM", "Master", "Speaker", "Digital"):
        try:
            result = subprocess.run(
                [amixer, *mixer, "-M", "sset", control, "playback", f"{volume_percent}%"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=1,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            break
        if result.returncode == 0:
            return True
    logger.warning("Could not set playback volume for ALSA device %s", device)
    return False
