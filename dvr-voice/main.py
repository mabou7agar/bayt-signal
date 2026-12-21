#!/usr/bin/env python3
from __future__ import annotations

import argparse
import logging
import os
import signal
import sys
import threading
from typing import Optional

import yaml

from audio_player import AudioPlayerQueue, VoiceAlert
from dvr_listener import DahuaDVRListener


def load_config(config_path: str) -> dict:
    with open(config_path, "r", encoding="utf-8") as f:
        data = yaml.safe_load(f) or {}

    # Allow environment variable overrides for secrets (optional)
    dvr = data.setdefault("dvr", {})
    if os.environ.get("DVR_IP"):
        dvr["ip"] = os.environ["DVR_IP"]
    if os.environ.get("DVR_USERNAME"):
        dvr["username"] = os.environ["DVR_USERNAME"]
    if os.environ.get("DVR_PASSWORD"):
        dvr["password"] = os.environ["DVR_PASSWORD"]
    return data


def run_test_mode(config: dict, audio_queue: AudioPlayerQueue, channel_filter: Optional[int]) -> None:
    """Queue and play voice alerts sequentially for all 8 channels (or a single channel)."""
    raw_channels = config.get("channels", {})
    channels = {int(k): v for k, v in raw_channels.items()}
    targets = [channel_filter] if channel_filter is not None else list(range(8))

    logging.info("Running --test mode for channel(s): %s", targets)
    audio_queue.start()
    try:
        for ch in targets:
            ch_cfg = channels.get(ch, {})
            alert = VoiceAlert(
                channel=ch,
                camera_name=ch_cfg.get("name", f"Camera {ch + 1}"),
                audio_file=ch_cfg.get("audio_file"),
                tts_text=ch_cfg.get("tts_fallback", f"Motion detected on Camera {ch + 1}"),
            )
            audio_queue.enqueue(alert)
        audio_queue.wait_until_empty()
    finally:
        audio_queue.stop(drain=True)
    logging.info("Test playback complete.")


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="AD-1A08 (Dahua XVR1A08) 8-Channel DVR Motion Voice Alert Service"
    )
    parser.add_argument(
        "-c",
        "--config",
        default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "config.yaml"),
        help="Path to config.yaml",
    )
    parser.add_argument(
        "--test",
        action="store_true",
        help="Play all 8 camera voice alerts sequentially to verify 3.5mm AUX speaker & TTS fallback",
    )
    parser.add_argument(
        "--channel",
        type=int,
        choices=range(8),
        default=None,
        help="With --test, only test a single channel index (0-7)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Log playback actions without invoking mpg123/aplay/espeak-ng",
    )
    parser.add_argument(
        "--log-level",
        default="INFO",
        choices=["DEBUG", "INFO", "WARNING", "ERROR"],
        help="Logging verbosity",
    )
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=getattr(logging, args.log_level),
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )

    config_abs = os.path.abspath(args.config)
    config = load_config(config_abs)
    base_dir = os.path.dirname(config_abs)

    audio_cfg = config.get("audio", {})
    alerts_cfg = config.get("alerts", {})

    audio_queue = AudioPlayerQueue(
        output_device=audio_cfg.get("output_device", "default"),
        volume_percent=int(audio_cfg.get("volume_percent", 90)),
        tts_voice=audio_cfg.get("tts_voice", "en"),
        tts_speed_wpm=int(audio_cfg.get("tts_speed_wpm", 155)),
        max_queue_size=int(alerts_cfg.get("max_queue_size", 16)),
        dedupe_queued_channels=bool(alerts_cfg.get("dedupe_queued_channels", True)),
        dry_run=bool(args.dry_run or audio_cfg.get("dry_run", False)),
        base_dir=base_dir,
    )

    if args.test:
        run_test_mode(config, audio_queue, args.channel)
        return 0

    stop_event = threading.Event()

    def _handle_signal(signum: int, _frame: object) -> None:
        logging.info("Received signal %d; shutting down cleanly...", signum)
        stop_event.set()

    signal.signal(signal.SIGINT, _handle_signal)
    signal.signal(signal.SIGTERM, _handle_signal)

    audio_queue.start()
    listener = DahuaDVRListener(config=config, audio_queue=audio_queue, stop_event=stop_event)
    try:
        listener.run_forever()
    finally:
        audio_queue.stop(drain=False)

    return 0


if __name__ == "__main__":
    sys.exit(main())
