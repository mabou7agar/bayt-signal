#!/usr/bin/env bash
set -euo pipefail

browser=surf
if [[ $# -eq 1 && "${1}" == --drm ]]; then
  browser=cog
elif (($#)); then
  echo "Usage: $0 [--drm]" >&2
  exit 1
fi

# Prevent duplicate kiosk instances if both XDG and labwc autostart trigger
LOCK_FILE="/tmp/father-home-kiosk.lock"
exec 9>"${LOCK_FILE}"
if ! flock -n 9; then
  exit 0
fi

# Launches the Father System Home Control Console full-screen on Raspberry Pi 2 HDMI
APP_DIR="/opt/father-home/pi-server"
ENV_FILE="${APP_DIR}/.env"

if ! command -v "${browser}" >/dev/null; then
  echo "Kiosk browser missing. Install with: sudo apt-get install --no-install-recommends ${browser}" >&2
  exit 1
fi

# Wait for local FastAPI backend to come up (max 45s)
for _ in $(seq 1 45); do
  if curl -sf http://127.0.0.1:8000/health >/dev/null 2>&1; then
    break
  fi
  sleep 1
done

# Read API_KEY from .env
API_KEY=""
if [ -f "${ENV_FILE}" ]; then
  API_KEY=$(sed -n '/^API_KEY=/{s/^API_KEY=//;p;q;}' "${ENV_FILE}" | tr -d '\r"' | tr -d "'")
fi

# Keep audio on 3.5mm AUX jack even when HDMI display is plugged in
amixer cset numid=3 1 >/dev/null 2>&1 || true

KIOSK_URL="http://127.0.0.1:8000/kiosk"
if [ -n "${API_KEY}" ]; then
  KIOSK_URL="${KIOSK_URL}#key=${API_KEY}"
fi

if [[ "${browser}" == cog ]]; then
  umask 077
  state_dir="${XDG_STATE_HOME:-${HOME}/.local/state}/father-home"
  mkdir -p "${state_dir}"
  log_file="${state_dir}/kiosk.log"
  if [[ -f "${log_file}" ]]; then
    chmod 0600 "${log_file}"
    mv -f -- "${log_file}" "${log_file}.1"
  fi
  # Cog 0.18 uses the cursor option to enable mouse events as well as the cursor.
  export COG_PLATFORM_DRM_CURSOR=1
  # Cog logs URLs, so redact the bootstrap fragment before saving its output.
  exec dbus-run-session -- cog --platform=drm --platform-params=renderer=modeset \
    --webprocess-failure=exit "${KIOSK_URL}" \
    > >(sed -u -E 's/(#|%23)key(=|%3[dD])[^[:space:]<>]+/#key=[redacted]/g' > "${log_file}" 9>&-) 2>&1
fi

# Disable screen blanking / sleep on X11 HDMI display
if command -v xset >/dev/null 2>&1; then
  xset s off || true
  xset -dpms || true
  xset s noblank || true
fi

# Hide idle mouse cursor if unclutter is installed (great for HDMI touchscreens)
if command -v unclutter >/dev/null 2>&1; then
  unclutter -idle 2 -root 9>&- &
fi

# Surf uses X11 directly and runs through XWayland on labwc.
export GDK_BACKEND=x11
export WEBKIT_DISABLE_COMPOSITING_MODE=1
exec surf -b -F -g -S "${KIOSK_URL}"
