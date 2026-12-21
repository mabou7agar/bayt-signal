from __future__ import annotations

import os
import sys
import threading
import time
from typing import List, Tuple
from unittest.mock import Mock

import pytest

# Ensure dvr-voice root is importable
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from audio_player import AudioPlayerQueue, VoiceAlert
from dvr_listener import CooldownTracker, DahuaDVRListener, parse_dahua_event_line
from main import run_test_mode
from mock_dvr_server import start_mock_dvr_server


def make_config(tmp_path, port: int = 8088, cooldown: float = 5.0) -> dict:
    sounds_dir = tmp_path / "sounds"
    sounds_dir.mkdir(exist_ok=True)
    # Create an existing placeholder file for ch0 only; ch1..ch7 will test TTS fallback
    ch0_wav = sounds_dir / "ch0.wav"
    ch0_wav.write_bytes(b"RIFF....WAVE")

    channels = {}
    for idx in range(8):
        channels[idx] = {
            "name": f"Cam {idx + 1}",
            "enabled": True,
            "audio_file": str(ch0_wav) if idx == 0 else str(sounds_dir / f"missing_{idx}.wav"),
            "tts_fallback": f"Motion on camera {idx + 1}",
        }

    return {
        "dvr": {
            "ip": "127.0.0.1",
            "port": port,
            "username": "admin",
            "password": "secret",
            "codes": ["VideoMotion"],
            "reconnect_min_seconds": 0.1,
            "reconnect_max_seconds": 0.5,
            "connect_timeout_seconds": 3.0,
            "read_timeout_seconds": 5.0,
        },
        "alerts": {
            "cooldown_seconds": cooldown,
            "max_queue_size": 16,
            "dedupe_queued_channels": True,
        },
        "audio": {
            "output_device": "default",
            "volume_percent": 90,
            "tts_voice": "en",
            "tts_speed_wpm": 155,
            "dry_run": True,
        },
        "channels": channels,
    }


def test_parse_dahua_event_lines():
    assert parse_dahua_event_line("Code=VideoMotion;action=Start;index=3") == ("VideoMotion", "Start", 3)
    assert parse_dahua_event_line("Code=VideoMotion;action=Stop;index=0;data={}") == ("VideoMotion", "Stop", 0)
    assert parse_dahua_event_line("--myboundary") is None
    assert parse_dahua_event_line("Content-Type: text/plain") is None


def test_per_channel_cooldown_suppresses_duplicates_but_allows_other_channels():
    now = [100.0]
    tracker = CooldownTracker(cooldown_seconds=5.0, clock=lambda: now[0])

    assert tracker.allow(0) is True
    assert tracker.allow(0) is False  # within 5s cooldown
    assert tracker.allow(1) is True   # different channel allowed immediately

    now[0] += 5.1
    assert tracker.allow(0) is True   # cooldown expired


@pytest.mark.parametrize("voice_enabled", [False, True])
def test_camera_motion_routes_relay_without_an_enqueued_voice_alert(tmp_path, monkeypatch, voice_enabled):
    config = make_config(tmp_path)
    config["channels"][2].update(enabled=voice_enabled, alarm_rule={"relay_id": 2, "mode": "pulse"})
    config["father_home_bridge"] = {"enabled": True, "api_key": "mock-key", "trigger_alarm_channels": [2]}
    queue = Mock(spec=AudioPlayerQueue)
    queue.enqueue.return_value = False
    posted = threading.Event()
    requests_sent = []

    def post(url, **options):
        requests_sent.append((url, options["json"]))
        posted.set()
        return Mock()

    monkeypatch.setattr("dvr_listener.requests.post", post)
    listener = DahuaDVRListener(config=config, audio_queue=queue, stop_event=threading.Event())
    motion = "Code=VideoMotion;action=Start;index=2"
    assert listener.handle_line(motion) is False
    assert posted.wait(timeout=2)
    assert listener.handle_line(motion) is False
    assert queue.enqueue.call_count == int(voice_enabled)
    assert len(requests_sent) == 1
    url, payload = requests_sent[0]
    assert url.endswith("/api/alarm/trigger")
    assert (payload["relay_id"], payload["mode"]) == (2, "pulse")


def test_audio_queue_plays_sequentially_with_file_and_tts_fallback(tmp_path):
    played: List[Tuple[int, str]] = []
    cfg = make_config(tmp_path)

    audio_q = AudioPlayerQueue(
        dry_run=True,
        base_dir=str(tmp_path),
        on_played=lambda alert, method: played.append((alert.channel, method)),
    )
    run_test_mode(cfg, audio_q, channel_filter=None)

    assert [ch for ch, _ in played] == [0, 1, 2, 3, 4, 5, 6, 7]
    assert played[0][1].startswith("dry_run:file:")
    assert played[1][1].startswith("dry_run:tts:")


def test_end_to_end_mock_dvr_digest_stream(tmp_path):
    """Spins up the real HTTP Digest mock AD-1A08 DVR stream and verifies live parsing + playback."""
    server = start_mock_dvr_server(
        host="127.0.0.1",
        port=0,  # OS-assigned ephemeral free port
        username="admin",
        password="secret",
        interval=0.04,
        channels=[0, 2, 2, 5],  # ch2 repeated back-to-back -> second must be suppressed by cooldown!
        repeat_cycles=1,
    )
    port = server.server_address[1]
    srv_thread = threading.Thread(target=server.serve_forever, daemon=True)
    srv_thread.start()

    played: List[int] = []
    done_event = threading.Event()

    def _on_played(alert: VoiceAlert, _method: str) -> None:
        played.append(alert.channel)
        if len(played) >= 3:
            done_event.set()

    stop_event = threading.Event()
    cfg = make_config(tmp_path, port=port, cooldown=5.0)
    audio_q = AudioPlayerQueue(dry_run=True, base_dir=str(tmp_path), on_played=_on_played)
    audio_q.start()
    listener = DahuaDVRListener(config=cfg, audio_queue=audio_q, stop_event=stop_event)

    listener_thread = threading.Thread(target=listener.run_forever, daemon=True)
    listener_thread.start()

    try:
        assert done_event.wait(timeout=5.0), f"Timed out waiting for mock DVR alerts; got {played}"
        # Allow a brief moment to verify duplicate ch2 wasn't replayed
        time.sleep(0.15)
        assert played == [0, 2, 5]
    finally:
        stop_event.set()
        server.shutdown()
        server.server_close()
        listener_thread.join(timeout=3.0)
        audio_q.stop(drain=False)
