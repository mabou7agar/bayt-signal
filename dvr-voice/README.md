# AD-1A08 (Dahua XVR1A08 OEM) — 8-Channel DVR Voice Alert Service

Lightweight, low-RAM Python background daemon for **Raspberry Pi 2 (32-bit ARMv7, 1 GB RAM)** that listens to an **AD-1A08 / Dahua XVR1A08** DVR's HTTP motion stream and speaks custom per-camera voice alerts (`.mp3` / `.wav`, or automatic `espeak-ng` TTS fallback) out of the Pi's **3.5mm AUX audio jack**.

---

## Features

- **Dahua HTTP Digest Event Stream (`dvr_listener.py`)**: Subscribes to `http://<DVR_IP>/cgi-bin/eventManager.cgi?action=attach&codes=[VideoMotion]` using `HTTPDigestAuth` and parses `Code=VideoMotion;action=Start;index=<0-7>`.
- **Self-Healing Reconnect**: Automatically reconnects with exponential backoff (`2s → 60s`) if the DVR reboots, drops Wi-Fi/LAN, or resets the HTTP stream.
- **Per-Channel Cooldown**: Suppresses repeated motion spam per channel (default `5.0s`) without blocking alerts from other cameras.
- **Non-Blocking Sequential Audio Queue (`audio_player.py`)**: Plays `.mp3` via `mpg123` and `.wav` via `aplay` sequentially so simultaneous motion on Camera 1 and Camera 4 never talks over itself. Falls back to `espeak-ng` if a channel's audio file is missing.
- **Optional Father System Home Bridge**: Can optionally trigger `POST http://127.0.0.1:8000/api/alarm/trigger` for high-priority cameras so your **Flutter app receives an FCM alarm notification** and **Relay 4** activates.
- **Local Verification (`--test` & `mock_dvr_server.py`)**: Test all 8 camera voice alerts or simulate a live Dahua HTTP Digest stream without walking in front of cameras.

---

## Folder Structure

```
dvr-voice/
├── main.py              # CLI entry point (daemon mode + --test mode)
├── dvr_listener.py      # Dahua EventManager Digest stream parser, cooldown & backoff
├── audio_player.py      # Non-blocking sequential mpg123 / aplay / espeak-ng queue
├── mock_dvr_server.py   # Mock AD-1A08 HTTP Digest multipart stream for local testing
├── config.example.yaml  # Copy to config.yaml for local DVR credentials and options
├── requirements.txt     # requests, PyYAML
├── setup.sh             # Raspberry Pi 2 automated installer + placeholder voice generator
├── dvr-voice.service    # systemd unit (auto-start on boot, 128 MB MemoryMax)
└── tests/
    └── test_dvr_voice.py
```

---

## Step-by-Step Deployment via SSH to Raspberry Pi 2

### 1. Copy `dvr-voice/` to your Raspberry Pi 2
From your Mac/PC:
```bash
scp -r "dvr-voice" pi@<PI_IP>:~/
```

### 2. SSH into the Raspberry Pi 2 and run `setup.sh`
```bash
ssh pi@<PI_IP>
cd ~/dvr-voice
chmod +x setup.sh
./setup.sh
```
This installs `mpg123`, `alsa-utils`, `espeak-ng`, Python dependencies, forces audio to the **3.5mm AUX jack** (`amixer cset numid=3 1`), generates sample placeholder `.wav` voice files for all 8 channels (`0–7`), and enables `dvr-voice.service` on boot.

### 3. Configure Your AD-1A08 DVR IP & Credentials
```bash
sudo nano /opt/father-home/dvr-voice/config.yaml
```
Update `dvr.ip`, `dvr.username`, `dvr.password`, and (optionally) replace the `.wav` files in `/opt/father-home/dvr-voice/sounds/` with your own custom `.mp3` or `.wav` recordings (e.g. Arabic or English custom voice clips).

Restart the service:
```bash
sudo systemctl restart dvr-voice.service
```

### 4. Verify & Monitor
Test all 8 camera voice alerts immediately out of the 3.5mm AUX speaker:
```bash
/opt/father-home/dvr-voice/.venv/bin/python /opt/father-home/dvr-voice/main.py --test
```
Test just one channel (e.g. Camera 1 = index `0`):
```bash
/opt/father-home/dvr-voice/.venv/bin/python /opt/father-home/dvr-voice/main.py --test --channel 0
```
Watch live motion events and service logs:
```bash
sudo journalctl -u dvr-voice.service -f
```

### 5. Local Mock DVR Stream Test (No Physical DVR Required)
Terminal 1 — start mock Dahua AD-1A08 stream:
```bash
python3 mock_dvr_server.py --port 8088 --interval 2.5
```
Terminal 2 — point listener at the mock DVR (set `port: 8088` in a copy of `config.yaml` or run `pytest`):
```bash
cp -n config.example.yaml config.yaml
# Set dvr.port to 8088 in config.yaml, then run the listener.
DVR_IP=127.0.0.1 python3 main.py --config config.yaml --dry-run
```

---

## Sharing the 3.5mm AUX Jack with Father System Home
Both `father-home.service` and `dvr-voice.service` default to ALSA `default` (which uses ALSA `dmix` on Raspberry Pi OS), allowing both services to share the Pi 2's 3.5mm audio jack cleanly without locking each other out.
