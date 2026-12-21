#!/usr/bin/env bash
set -euo pipefail

# Automated Raspberry Pi 2 (ARMv7 / 32-bit Raspberry Pi OS) installer for Father System Home
APP_DIR="/opt/father-home/pi-server"
SERVICE_USER="${SUDO_USER:-$(whoami)}"
CONSOLE_KIOSK=false
if [[ "${1:-}" == --console-kiosk ]]; then
  CONSOLE_KIOSK=true
  shift
fi
if (($#)); then
  echo "Usage: $0 [--console-kiosk]" >&2
  exit 1
fi

echo "==> Installing system dependencies..."
sudo apt-get update
sudo apt-get install -y python3 python3-venv python3-pip python3-gpiozero python3-rpi.gpio alsa-utils mpg123 git curl ca-certificates

echo "==> Ensuring ${SERVICE_USER} is in gpio and audio groups (for Relay GPIO & 3.5mm AUX jack)..."
sudo usermod -aG gpio,audio "${SERVICE_USER}" || true
# Modern Raspberry Pi OS uses a separate Headphones card. Older images use a route control.
if [[ ! -e /proc/asound/Headphones ]]; then
  sudo amixer cset numid=3 1 >/dev/null 2>&1 || true
fi

echo "==> Copying backend to ${APP_DIR}..."
SRC_DIR="$(cd "$(dirname "$0")/.." && pwd)"
sudo mkdir -p "${APP_DIR}"
if [[ "${SRC_DIR}" != "${APP_DIR}" ]]; then
  # Copy application files without overwriting deployment data or credentials.
  sudo cp -r "${SRC_DIR}/app" "${SRC_DIR}/deploy" "${SRC_DIR}/requirements.txt" \
    "${SRC_DIR}/pyproject.toml" "${SRC_DIR}/.env.example" "${APP_DIR}/"
  for file in .env firebase-service-account.json; do
    if [[ -f "${SRC_DIR}/${file}" && ! -e "${APP_DIR}/${file}" ]]; then
      sudo install -m 0600 "${SRC_DIR}/${file}" "${APP_DIR}/${file}"
    fi
  done
  if [[ -f "${SRC_DIR}/../VERSION" ]]; then
    sudo install -o "${SERVICE_USER}" -g gpio -m 0644 "${SRC_DIR}/../VERSION" /opt/father-home/VERSION
  fi
fi
sudo chown "${SERVICE_USER}:gpio" /opt/father-home
sudo chown -R "${SERVICE_USER}:gpio" "${APP_DIR}"

echo "==> Creating Python virtualenv (inheriting system GPIO bindings)..."
sudo -u "${SERVICE_USER}" python3 -m venv --system-site-packages "${APP_DIR}/.venv"
sudo -u "${SERVICE_USER}" "${APP_DIR}/.venv/bin/pip" install --upgrade pip
sudo -u "${SERVICE_USER}" "${APP_DIR}/.venv/bin/pip" install -r "${APP_DIR}/requirements.txt"

if [ ! -f "${APP_DIR}/.env" ]; then
  echo "==> Creating .env with freshly generated API_KEY..."
  API_KEY=$(python3 -c "import secrets; print(secrets.token_urlsafe(32))")
  sudo -u "${SERVICE_USER}" install -m 0600 "${APP_DIR}/.env.example" "${APP_DIR}/.env"
  sudo -u "${SERVICE_USER}" sed -i "s|API_KEY=.*|API_KEY=${API_KEY}|g" "${APP_DIR}/.env"
  echo "Read the API_KEY from ${APP_DIR}/.env when configuring the Flutter app."
fi
sudo chmod 0600 "${APP_DIR}/.env"
if [[ -f "${APP_DIR}/firebase-service-account.json" ]]; then
  sudo chmod 0600 "${APP_DIR}/firebase-service-account.json"
fi

echo "==> Installing father-home systemd service..."
sudo chmod +x "${APP_DIR}/deploy/start_kiosk.sh"
# Grant narrow passwordless sudo ONLY for nmcli & restarting father-home / dvr-voice from HDMI Setup Wizard & Remote OTA Update
cat <<EOF | sudo tee /etc/sudoers.d/father-home-network > /dev/null
${SERVICE_USER} ALL=(root) NOPASSWD: /usr/bin/nmcli
${SERVICE_USER} ALL=(root) NOPASSWD: /usr/bin/systemctl restart dvr-voice.service
${SERVICE_USER} ALL=(root) NOPASSWD: /usr/bin/systemctl restart father-home.service
EOF
sudo chmod 0440 /etc/sudoers.d/father-home-network
sudo sed "s|User=pi|User=${SERVICE_USER}|g" "${APP_DIR}/deploy/father-home.service" | sudo tee /etc/systemd/system/father-home.service > /dev/null
sudo systemctl daemon-reload
sudo systemctl enable father-home.service
sudo systemctl restart father-home.service

if [[ "${CONSOLE_KIOSK}" == false ]] && { [[ -d /etc/xdg/autostart ]] || command -v labwc >/dev/null; }; then
  echo "==> Configuring Raspberry Pi OS Desktop kiosk autostart..."
  desktop_packages=(surf)
  if command -v labwc >/dev/null; then
    desktop_packages+=(xwayland)
  fi
  sudo apt-get install -y --no-install-recommends "${desktop_packages[@]}"

  if [[ -d /etc/xdg/autostart ]]; then
    sudo cp "${APP_DIR}/deploy/father-home-kiosk.desktop" /etc/xdg/autostart/father-home-kiosk.desktop
  fi

  if command -v labwc >/dev/null; then
    USER_HOME="$(getent passwd "${SERVICE_USER}" | cut -d: -f6)"
    : "${USER_HOME:?Could not determine the kiosk user home directory}"
    LABWC_DIR="${USER_HOME}/.config/labwc"
    sudo -u "${SERVICE_USER}" mkdir -p "${LABWC_DIR}"
    LABWC_AUTOSTART="${LABWC_DIR}/autostart"
    if ! grep -Fqs 'start_kiosk.sh' "${LABWC_AUTOSTART}"; then
      echo "${APP_DIR}/deploy/start_kiosk.sh &" | sudo -u "${SERVICE_USER}" tee -a "${LABWC_AUTOSTART}" >/dev/null
    fi
  fi

  if command -v raspi-config >/dev/null && [[ -e /etc/init.d/lightdm ]]; then
    sudo env "SUDO_USER=${SERVICE_USER}" raspi-config nonint do_boot_behaviour B4
  fi
fi

echo "==> Installing cloudflared for Raspberry Pi 2 (linux-armhf)..."
if ! command -v cloudflared >/dev/null 2>&1; then
  cloudflared_package="$(mktemp --suffix=.deb)"
  trap 'rm -f "${cloudflared_package}"' EXIT
  curl -fL --output "${cloudflared_package}" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-armhf.deb
  sudo dpkg -i "${cloudflared_package}"
fi

echo ""
echo "============================================================"
echo "Father System Home backend is running on http://127.0.0.1:8000"
echo "Next step: connect Cloudflare Tunnel (no port forwarding needed):"
echo "  sudo cloudflared service install <YOUR_CLOUDFLARE_TUNNEL_TOKEN>"
echo "Check service logs:"
echo "  sudo journalctl -u father-home -f"
echo "============================================================"
