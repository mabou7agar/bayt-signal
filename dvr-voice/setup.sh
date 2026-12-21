#!/usr/bin/env bash
set -euo pipefail

# Automated Raspberry Pi 2 (32-bit ARMv7) installer for AD-1A08 / Dahua XVR1A08 DVR Voice Alerts
APP_DIR="/opt/father-home/dvr-voice"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
SERVICE_USER="${SUDO_USER:-$(whoami)}"

echo "==> Installing audio players (mpg123, alsa-utils, espeak-ng) and Python tools..."
sudo apt-get update
sudo apt-get install -y python3 python3-venv python3-pip mpg123 alsa-utils espeak-ng

echo "==> Adding ${SERVICE_USER} to audio group..."
sudo usermod -aG audio "${SERVICE_USER}" || true

# The legacy route control is unnecessary on boards with a distinct analog card.
if [[ ! -e /proc/asound/Headphones ]]; then
  sudo amixer cset numid=3 1 >/dev/null 2>&1 || true
  if command -v raspi-config >/dev/null 2>&1; then
    sudo raspi-config nonint do_audio 1 >/dev/null 2>&1 || true
  fi
  amixer sset Headphone 90% >/dev/null 2>&1 || amixer sset PCM 90% >/dev/null 2>&1 || true
fi

echo "==> Copying dvr-voice application to ${APP_DIR}..."
sudo mkdir -p "${APP_DIR}/sounds"
sudo cp "${SRC_DIR}/main.py" "${SRC_DIR}/dvr_listener.py" "${SRC_DIR}/audio_player.py" "${SRC_DIR}/mock_dvr_server.py" "${SRC_DIR}/requirements.txt" "${SRC_DIR}/dvr-voice.service" "${APP_DIR}/"
if [ ! -f "${APP_DIR}/config.yaml" ]; then
  CONFIG_SOURCE="${SRC_DIR}/config.yaml"
  if [ ! -f "${CONFIG_SOURCE}" ]; then
    CONFIG_SOURCE="${SRC_DIR}/config.example.yaml"
  fi
  sudo install -o "${SERVICE_USER}" -g audio -m 0600 "${CONFIG_SOURCE}" "${APP_DIR}/config.yaml"
else
  echo "Keeping existing ${APP_DIR}/config.yaml"
fi
sudo chown -R "${SERVICE_USER}:audio" "${APP_DIR}"

echo "==> Creating Python virtual environment and installing dependencies..."
sudo -u "${SERVICE_USER}" python3 -m venv "${APP_DIR}/.venv"
sudo -u "${SERVICE_USER}" "${APP_DIR}/.venv/bin/pip" install --upgrade pip
sudo -u "${SERVICE_USER}" "${APP_DIR}/.venv/bin/pip" install -r "${APP_DIR}/requirements.txt"

echo "==> Generating sample placeholder voice alert WAV files for channels 0..7..."
declare -a LABELS=(
  "ch0_front_gate:Motion detected at camera 1, front gate"
  "ch1_main_entrance:Motion detected at camera 2, main entrance"
  "ch2_driveway:Motion detected at camera 3, driveway"
  "ch3_backyard:Motion detected at camera 4, backyard"
  "ch4_side_passage:Motion detected at camera 5, side passage"
  "ch5_garage:Motion detected at camera 6, garage"
  "ch6_staircase:Motion detected at camera 7, staircase"
  "ch7_roof_terrace:Motion detected at camera 8, roof terrace"
)
for entry in "${LABELS[@]}"; do
  fname="${entry%%:*}"
  phrase="${entry#*:}"
  target="${APP_DIR}/sounds/${fname}.wav"
  if [ ! -f "${target}" ]; then
    sudo -u "${SERVICE_USER}" espeak-ng -v en -s 155 -w "${target}" "${phrase}"
    echo "   Generated ${target}"
  fi
done

echo "==> Installing and enabling dvr-voice.service..."
sudo sed "s|User=pi|User=${SERVICE_USER}|g" "${APP_DIR}/dvr-voice.service" | sudo tee /etc/systemd/system/dvr-voice.service > /dev/null
sudo systemctl daemon-reload
sudo systemctl enable --now dvr-voice.service

echo ""
echo "=================================================================="
echo "AD-1A08 DVR Voice Alert Service installed and running!"
echo "1. Edit your DVR IP, username, and password:"
echo "     sudo nano ${APP_DIR}/config.yaml"
echo "2. Restart after editing config:"
echo "     sudo systemctl restart dvr-voice.service"
echo "3. Test all 8 camera voice alerts on the 3.5mm AUX speaker:"
echo "     ${APP_DIR}/.venv/bin/python ${APP_DIR}/main.py --test"
echo "4. Watch live DVR motion logs:"
echo "     sudo journalctl -u dvr-voice.service -f"
echo "=================================================================="
