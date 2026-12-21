# Bayt Signal

A complete home relay & alarm control system built for a **Raspberry Pi 2**, secured over **Cloudflare Zero Trust** (works with dynamic ISP IPs without port forwarding), and controlled from **Bayt Signal**, a Flutter mobile app with **FCM + local alarm notifications**, **Snooze**, and **Close / Dismiss** controls.

---

## Architecture

```
┌────────────────────────┐      HTTPS + WSS (CF Service Token + API Key)      ┌────────────────────────────┐
│  Flutter Mobile App    │ ◄────────────────────────────────────────────────► │  Cloudflare Zero Trust     │
│  • 4-Relay Dashboard   │                                                    │  • Access (Service Auth)   │
│  • Alarm Overlay       │      FCM High-Priority Push (Wake/Lock Screen)     │  • Tunnel (Dynamic IP OK)  │
│  • Snooze / Close      │ ◄──────────────────────┐                           └─────────────┬──────────────┘
│  • Sensor Arm/Disarm   │                        │                                         │ Outbound
└────────────────────────┘                        │                                         │ cloudflared
                                                  │                                         ▼
                                         ┌────────┴──────────────────────────────────────────────┐
                                         │  Raspberry Pi 2 (127.0.0.1:8000, Python FastAPI)      │
                                         │  • Relay 1–3: General 4-Relay Module Outputs          │
                                         │  • Relay 4:   Dedicated Alarm Siren / Buzzer          │
                                         │  • Alarm Engine: IDLE ⇄ TRIGGERED ⇄ SNOOZED           │
                                         │  • Extensible GPIO Sensor Inputs (BCM 5, 6, 13, 19)   │
                                         │  • SQLite Persistence + Live WebSocket Broadcast      │
                                         └───────────────────────────────────────────────────────┘
```

---

## Project Structure

- [pi-server/](pi-server) — Raspberry Pi 2 Python FastAPI server (GPIO/Mock drivers, 4-relay control, alarm/snooze state machine, 3.5mm AUX siren, HDMI Kiosk + First-Time Setup Wizard, sensor inputs, FCM push, WebSockets, SQLite, systemd & `cloudflared` installer).
- [dvr-voice/](dvr-voice) — Lightweight Raspberry Pi 2 AD-1A08 (Dahua XVR1A08 OEM) 8-channel DVR motion voice alert daemon with HTTP Digest streaming, per-channel cooldowns, sequential `mpg123`/`aplay`/`espeak-ng` audio queue, mock DVR server, and optional alarm bridge to `pi-server`.
- [mobile_app/](mobile_app) — Flutter mobile app (Android & iOS) with 4-relay controls, full-screen Alarm Overlay, lock-screen Snooze/Close notification actions, Sensor arm/disarm, Activity Log, and Cloudflare Zero Trust settings.
- [docs/WIRING_PI2.md](docs/WIRING_PI2.md) — Raspberry Pi 2 40-pin GPIO wiring guide for the 4-relay module and future sensors.
- [GPIO board reference](docs/gpio-board.mdx) — Find the pinout diagram and configured GPIO assignments in the HDMI console.
- [docs/CLOUDFLARE_ZERO_TRUST.md](docs/CLOUDFLARE_ZERO_TRUST.md) — Step-by-step Cloudflare Tunnel + Access Service Token guide for dynamic IP networks.

---

## Quick Start

### 1. Run & Test the Pi Backend Locally (Mock GPIO Mode)
You can test everything on macOS/Linux/Windows before deploying to the Pi 2:
```bash
cd pi-server
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt pytest httpx
cp .env.example .env
# Start server in Mock GPIO mode (auto-detected off Raspberry Pi)
uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```
Run the automated test suite:
```bash
pytest -v
```

### 2. Deploy on Raspberry Pi 2 (Backend + HDMI Control Console)

On Raspberry Pi OS Lite, copy this project to the Pi and run the all-in-one installer as the user who will run the kiosk.

```bash
./deploy_all_pi2.sh --tunnel-token "<YOUR_CLOUDFLARE_TUNNEL_TOKEN>"
```

The installer sets up the backend, DVR voice alerts, Cloudflare Tunnel, and the fullscreen Cog kiosk at `http://127.0.0.1:8000/kiosk`. Console autologin starts Cog with WPE WebKit directly on HDMI through DRM/KMS. Cog enables its cursor so a mouse can operate the dashboard. On an existing Lite kiosk, the installer updates the console startup and removes the previous Chromium packages and `unclutter`. Use `--no-reboot` to keep the Pi running when the installer finishes. The new kiosk starts at the next console login or reboot.

For a backend-only installation on Lite or the HDMI kiosk on Raspberry Pi OS Desktop, copy `pi-server/` to the Pi and run the standalone installer.

```bash
bash pi-server/deploy/install_pi2.sh
```

On Desktop, the installer configures Surf to start the HDMI Control Console when the user logs in. For the standalone install, connect the Cloudflare Tunnel with `sudo cloudflared service install <YOUR_CLOUDFLARE_TUNNEL_TOKEN>`.

### 3. Enable Firebase Cloud Messaging (FCM) for Background Alarms
1. Create a Firebase project and add your Android & iOS apps.
2. Place `google-services.json` into `mobile_app/android/app/` and `GoogleService-Info.plist` into `mobile_app/ios/Runner/`.
3. Download a Firebase **Service Account JSON** (`Project Settings → Service Accounts → Generate new private key`) and copy it to `/opt/father-home/pi-server/firebase-service-account.json`.
4. Set `FIREBASE_CREDENTIALS_PATH=/opt/father-home/pi-server/firebase-service-account.json` in `/opt/father-home/pi-server/.env` and restart `father-home.service`.

### 4. Run the Flutter Mobile App
```bash
cd mobile_app
flutter pub get
# If platform wrapper files (Gradle/Xcode project) are not generated yet, run:
# flutter create . --org com.fathersystem --project-name father_system_home
flutter run
```
> Note: `AndroidManifest.xml` and `Info.plist` are already configured for alarm permissions and background remote notifications; if you run `flutter create .`, review any diff to preserve those permissions in `AndroidManifest.xml` and `Info.plist`.

## Maintenance

- [Controller updates](docs/controller-updates.mdx)
- [Remote SSH through Cloudflare Access](docs/remote-ssh.mdx)
- [Alarm notifications with the app closed](docs/alarm-notifications.mdx)
- [AUX alarm volume](docs/aux-alarm.mdx)

## License

All rights reserved.

---

## How Alarm Snooze & Close Works with Relay 4

1. **Triggered** (by an armed GPIO sensor or manual trigger):
   - Pi turns **Relay 4 ON** (Active-LOW safe).
   - Pi broadcasts via WebSocket and sends a high-priority **FCM push** to all registered phones.
   - Flutter shows a full-screen Alarm Overlay and an insistent alarm notification with **Snooze** and **Close Alarm** buttons.
2. **Snooze** (from the app OR directly from the phone notification bar):
   - Pi immediately turns **Relay 4 OFF** and schedules an automatic re-trigger timer (default 5 minutes).
   - All phones silence the ringing and show a live snooze countdown.
   - When snooze expires, **Relay 4 turns back ON** and alerts all phones again unless closed.
3. **Close / Dismiss** (from the app, notification bar, or turning Relay 4 OFF):
   - Pi cancels any active snooze timer, turns **Relay 4 OFF**, resets alarm state to `IDLE`, and clears the alarm notification on all connected phones.
