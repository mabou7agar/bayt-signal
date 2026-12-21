#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Father System Home — Remote OTA Update Pusher (from Mac/PC over Cloudflare Zero Trust)
#
# Usage:
#   ./push_remote_update.sh           # Packages & pushes current VERSION
#   ./push_remote_update.sh 1.0.1     # Bumps VERSION to 1.0.1, packages & pushes remotely
# ==============================================================================

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
CREDS_FILE="${ROOT_DIR}/CLOUDFLARE_CREDENTIALS.local.txt"

CURRENT_VER="${1:-$(tr -d '[:space:]' < "${ROOT_DIR}/VERSION")}"
if [[ ! "${CURRENT_VER}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$ ]]; then
  echo "ERROR: Provide a version like 1.0.1." >&2
  exit 1
fi
TARGET_URL="${FH_URL:-}"
API_KEY="${FH_API_KEY:-}"
CF_ID="${FH_CF_CLIENT_ID:-}"
CF_SECRET="${FH_CF_CLIENT_SECRET:-}"

# Auto-load local credentials if present
if [ -f "${CREDS_FILE}" ]; then
  [ -z "${TARGET_URL}" ] && TARGET_URL="$(awk '/^URL:/ {print $2; exit}' "${CREDS_FILE}")"
  [ -z "${API_KEY}" ] && API_KEY="$(grep -E 'App API Key:' "${CREDS_FILE}" | awk '{print $NF}')"
  [ -z "${CF_ID}" ] && CF_ID="$(grep -E 'CF-Access-Client-Id:' "${CREDS_FILE}" | awk '{print $NF}')"
  [ -z "${CF_SECRET}" ] && CF_SECRET="$(grep -E 'CF-Access-Client-Secret:' "${CREDS_FILE}" | awk '{print $NF}')"
fi

if [[ "${TARGET_URL}" != https://* ]]; then
    echo "ERROR: Set FH_URL to your controller's HTTPS URL." >&2
    exit 1
fi
TARGET_URL="${TARGET_URL%/}"

if [ -z "${API_KEY}" ]; then
  echo "ERROR: Missing API_KEY. Set FH_API_KEY or ensure CLOUDFLARE_CREDENTIALS.local.txt exists."
  exit 1
fi

BUNDLE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bayt-signal-ota.XXXXXX")"
trap 'rm -f -- "${BUNDLE_DIR}/VERSION" "${BUNDLE_DIR}/update.tar.gz"; rmdir -- "${BUNDLE_DIR}"' EXIT
BUNDLE="${BUNDLE_DIR}/update.tar.gz"
printf '%s\n' "${CURRENT_VER}" > "${BUNDLE_DIR}/VERSION"
echo "==> Packaging Father System Home v${CURRENT_VER} -> ${BUNDLE} (excluding secrets, .venv, data)..."
COPYFILE_DISABLE=1 tar -czf "${BUNDLE}" \
  --exclude='.venv' \
  --exclude='__pycache__' \
  --exclude='.pytest_cache' \
  --exclude='.env*' \
  --exclude='*.local.txt' \
  --exclude='*.local.env' \
  --exclude='firebase-service-account.json' \
  -C "${BUNDLE_DIR}" VERSION \
  -C "${ROOT_DIR}" pi-server/app pi-server/requirements.txt pi-server/pyproject.toml \
  dvr-voice/main.py dvr-voice/dvr_listener.py dvr-voice/audio_player.py \
  dvr-voice/mock_dvr_server.py dvr-voice/requirements.txt

echo "==> Uploading OTA update v${CURRENT_VER} to ${TARGET_URL}/api/system/update/upload ..."
CURL_ARGS=(
  -fsS -X POST "${TARGET_URL}/api/system/update/upload"
  -H "X-API-Key: ${API_KEY}"
  -H "X-Update-Filename: father-home-v${CURRENT_VER}.tar.gz"
  -H "Content-Type: application/octet-stream"
  --data-binary "@${BUNDLE}"
)
if [ -n "${CF_ID}" ] && [ -n "${CF_SECRET}" ]; then
  CURL_ARGS+=(-H "CF-Access-Client-Id: ${CF_ID}" -H "CF-Access-Client-Secret: ${CF_SECRET}")
fi

RESP="$(curl "${CURL_ARGS[@]}")"
if [ -n "${1:-}" ]; then
  printf '%s\n' "${CURRENT_VER}" > "${ROOT_DIR}/VERSION"
fi
echo "==> Pi 2 Response:"
echo "${RESP}"
