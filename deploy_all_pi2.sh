#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Father System Home — Single All-in-One Raspberry Pi 2 (Lite OS) Installer
# Installs:
#   1. Father System Home FastAPI backend + 4-Relay GPIO + 3.5mm AUX Alarm + HDMI UI
#   2. AD-1A08 (Dahua XVR1A08) 8-Channel DVR Voice Alert service (dvr-voice)
#   3. Cloudflare Zero Trust Tunnel (cloudflared linux-armhf)
#   4. Minimal Raspberry Pi OS Lite HDMI kiosk (Cog DRM + console autologin)
#
# Usage on Raspberry Pi 2:
#   ./deploy_all_pi2.sh --tunnel-token "<YOUR_CLOUDFLARE_TUNNEL_TOKEN>"
# ==============================================================================

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
SERVICE_USER="${SUDO_USER:-$(whoami)}"
TUNNEL_TOKEN="${CLOUDFLARE_TUNNEL_TOKEN:-}"
SKIP_REBOOT=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --tunnel-token)
      if [[ -z "${2:-}" || "$2" == --* ]]; then
        echo "--tunnel-token requires a token" >&2
        exit 1
      fi
      TUNNEL_TOKEN="$2"
      shift 2
      ;;
    --no-reboot)
      SKIP_REBOOT=true
      shift
      ;;
    *)
      echo "Unknown option: $1"
      exit 1
      ;;
  esac
done

USER_HOME="$(getent passwd "${SERVICE_USER}" | cut -d: -f6)"
if [[ -z "${USER_HOME}" || "${SERVICE_USER}" == root ]] || ! command -v raspi-config >/dev/null; then
  echo "Run this installer as a regular user with sudo access on Raspberry Pi OS." >&2
  exit 1
fi
if [[ -e /etc/init.d/lightdm ]] || command -v labwc >/dev/null || command -v lightdm >/dev/null; then
  echo "This installer is for Raspberry Pi OS Lite. On Desktop, run pi-server/deploy/install_pi2.sh." >&2
  exit 1
fi

echo "=================================================================="
echo " Father System Home — All-in-One Raspberry Pi 2 Setup"
echo " User: ${SERVICE_USER} | Dir: ${ROOT_DIR}"
echo "=================================================================="

echo ""
echo "==> [1/5] Fixing locale & checking disk space..."
df -h /

echo ""
echo "==> [2/5] Installing the controller, including the AUX alarm on the 3.5mm output..."
bash "${ROOT_DIR}/pi-server/deploy/install_pi2.sh" --console-kiosk

echo ""
echo "==> [3/5] Installing AD-1A08 DVR Voice Alert service (dvr-voice)..."
bash "${ROOT_DIR}/dvr-voice/setup.sh"

echo ""
echo "==> [4/5] Verifying cloudflared & connecting Cloudflare Zero Trust Tunnel..."
cloudflared --version

if [ -n "${TUNNEL_TOKEN}" ]; then
  if systemctl is-active --quiet cloudflared 2>/dev/null; then
    echo "cloudflared service is already active."
  else
    sudo cloudflared service uninstall >/dev/null 2>&1 || true
    sudo cloudflared service install "${TUNNEL_TOKEN}"
  fi
else
  echo "WARNING: No --tunnel-token provided; skipping cloudflared service install."
fi

echo ""
echo "==> [5/5] Installing the fullscreen Cog DRM kiosk for Raspberry Pi OS Lite..."
sudo apt-get install -y --no-install-recommends cog dbus-daemon
sudo usermod -aG video,render,input "${SERVICE_USER}"

# Replace the launcher inside the previous installer-managed block on upgrades.
BASH_PROFILE="${USER_HOME}/.bash_profile"
if grep -Fqx '# Auto-launch Father System Home HDMI Kiosk on tty1' "${BASH_PROFILE}" 2>/dev/null; then
  sudo -u "${SERVICE_USER}" sed -i \
    '/^# Auto-launch Father System Home HDMI Kiosk on tty1$/,/^[[:space:]]*fi[[:space:]]*$/s@^[[:space:]]*exec[[:space:]]\+startx\([[:space:]].*\)\?$@  exec /opt/father-home/pi-server/deploy/start_kiosk.sh --drm@' \
    "${BASH_PROFILE}"
fi
if ! grep -Fqx '  exec /opt/father-home/pi-server/deploy/start_kiosk.sh --drm' "${BASH_PROFILE}" 2>/dev/null; then
  sudo -u "${SERVICE_USER}" bash -s -- "${BASH_PROFILE}" <<'PROFILE_INSTALL'
set -euo pipefail
profile="$1"
staged_profile=$(mktemp "${profile}.XXXXXX")
trap 'rm -f "${staged_profile}"' EXIT
cat > "${staged_profile}" <<'KIOSK_PROFILE'

# Auto-launch Father System Home HDMI Kiosk on tty1
if [ -z "${DISPLAY:-}" ] && [ "$(tty)" = "/dev/tty1" ]; then
  exec /opt/father-home/pi-server/deploy/start_kiosk.sh --drm
fi
KIOSK_PROFILE
if [[ -f "${profile}" ]]; then
  cat "${profile}" >> "${staged_profile}"
  chmod --reference="${profile}" "${staged_profile}"
fi
mv -- "${staged_profile}" "${profile}"
PROFILE_INSTALL
fi

sudo env "SUDO_USER=${SERVICE_USER}" raspi-config nonint do_boot_behaviour B2
legacy_kiosk_packages=()
for package in chromium chromium-browser chromium-common chromium-l10n chromium-sandbox rpi-chromium-mods unclutter; do
  if [[ "$(dpkg-query -W -f='${db:Status-Status}' "${package}" 2>/dev/null)" == installed ]]; then
    legacy_kiosk_packages+=("${package}")
  fi
done
if ((${#legacy_kiosk_packages[@]})); then
  sudo apt-get remove -y "${legacy_kiosk_packages[@]}"
fi

# Clean apt cache to keep SD card tidy
sudo apt-get clean

echo ""
echo "=================================================================="
echo " Service status"
echo "=================================================================="
for service in father-home dvr-voice cloudflared; do
  printf ' %s %s\n' "${service}" "$(systemctl is-active "${service}" || true)"
done
echo ""
echo "Health check:"
curl -fsS --max-time 5 http://127.0.0.1:8000/health || true
echo ""
echo "=================================================================="
echo " HDMI Kiosk: http://127.0.0.1:8000/kiosk (auto-starts on reboot)"
echo "=================================================================="

if [ "${SKIP_REBOOT}" = false ]; then
  echo "Rebooting in 5 seconds to launch HDMI Kiosk... (Ctrl+C to cancel)"
  sleep 5
  sudo reboot
fi
