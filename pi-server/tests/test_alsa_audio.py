import asyncio
from types import SimpleNamespace

import pytest

from app.services import alsa_audio
from app.services import audio_alarm_service


@pytest.mark.parametrize(
    ("device", "mixer"),
    [
        ("sysdefault:CARD=Headphones", ["-D", "hw:CARD=Headphones"]),
        ("plughw:1,0", ["-D", "hw:CARD=1"]),
        ("default", []),
    ],
)
def test_alsa_volume_uses_playback_card_and_mapped_percentage(monkeypatch, device, mixer):
    commands = []

    def run(command, **kwargs):
        commands.append(command)
        return SimpleNamespace(returncode=0 if "PCM" in command else 1)

    monkeypatch.setattr(alsa_audio.platform, "system", lambda: "Linux")
    monkeypatch.setattr(alsa_audio.shutil, "which", lambda _: "/usr/bin/amixer")
    monkeypatch.setattr(alsa_audio.subprocess, "run", run)

    assert alsa_audio.set_playback_volume(device, 35)
    assert commands == [
        ["/usr/bin/amixer", *mixer, "-M", "sset", "Headphone", "playback", "35%"],
        ["/usr/bin/amixer", *mixer, "-M", "sset", "PCM", "playback", "35%"],
    ]


def test_changing_device_and_volume_applies_gain_to_new_device(monkeypatch, tmp_path):
    calls = []
    def set_volume(device, volume):
        calls.append((device, volume))
        return True

    monkeypatch.setattr(alsa_audio.platform, "system", lambda: "Linux")
    monkeypatch.setattr(audio_alarm_service, "set_playback_volume", set_volume)
    alarm = audio_alarm_service.AuxAudioAlarmService(audio_device="default", data_dir=str(tmp_path))

    async def configure():
        await alarm.configure(audio_device="sysdefault:CARD=Headphones", volume_percent=65)
        await alarm.configure(audio_device="plughw:1,0")

    asyncio.run(configure())
    assert calls == [("sysdefault:CARD=Headphones", 65), ("plughw:1,0", 65)]


@pytest.mark.parametrize("configured", ["auto", "default"])
def test_pi_default_selects_the_analog_card(monkeypatch, configured):
    monkeypatch.setattr(alsa_audio.platform, "system", lambda: "Linux")
    monkeypatch.setattr(alsa_audio, "Path", lambda _: SimpleNamespace(exists=lambda: True))
    assert alsa_audio.resolve_audio_device(configured) == "sysdefault:CARD=Headphones"


def test_unavailable_volume_keeps_the_previous_setting(monkeypatch, tmp_path):
    monkeypatch.setattr(alsa_audio.platform, "system", lambda: "Linux")
    monkeypatch.setattr(audio_alarm_service, "set_playback_volume", lambda *_: False)
    alarm = audio_alarm_service.AuxAudioAlarmService(
        audio_device="sysdefault:CARD=Headphones", volume_percent=90, data_dir=str(tmp_path),
    )
    assert not asyncio.run(alarm.configure(volume_percent=35, enabled=False))
    assert alarm.volume_percent == 90
    assert alarm.enabled is False


def test_legacy_default_without_the_pi_headphones_card(monkeypatch):
    monkeypatch.setattr(alsa_audio.platform, "system", lambda: "Linux")
    monkeypatch.setattr(alsa_audio, "Path", lambda _: SimpleNamespace(exists=lambda: False))
    assert alsa_audio.resolve_audio_device("default") == "default"


def test_mp3_player_uses_the_selected_alsa_device(monkeypatch, tmp_path):
    monkeypatch.setattr(alsa_audio.platform, "system", lambda: "Linux")
    monkeypatch.setattr(alsa_audio.shutil, "which", lambda binary: binary if binary == "mpg123" else None)
    alarm = audio_alarm_service.AuxAudioAlarmService(
        audio_device="sysdefault:CARD=Headphones", data_dir=str(tmp_path),
    )
    assert alarm._resolve_player_command("test.mp3") == [
        "mpg123", "-q", "-o", "alsa", "-a", "sysdefault:CARD=Headphones", "test.mp3",
    ]
