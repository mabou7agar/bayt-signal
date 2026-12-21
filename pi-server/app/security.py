from __future__ import annotations

import hmac
from typing import Mapping

from fastapi import Depends, HTTPException, Request, WebSocket, status

from .config import Settings, get_settings
from .pairing_models import PairedDevice
from .services.paired_access import allows_paired_operation, paired_operation
from .services.pairing import PAIRED_DEVICE, PAIRING_TRANSPORT


def is_direct_local_kiosk(client_host: str | None, headers: Mapping[str, str]) -> bool:
    """
    Return True only for direct loopback requests (Raspberry Pi 2 HDMI kiosk browser)
    that did NOT traverse Cloudflare's edge/tunnel. Cloudflare always injects
    `cf-ray` and `cf-connecting-ip` on proxied tunnel requests.
    """
    if client_host not in ("127.0.0.1", "::1", "localhost"):
        return False
    if headers.get("cf-ray") or headers.get("cf-connecting-ip") or headers.get("cf-visitor"):
        return False
    return True


def _verify_headers(
    headers: Mapping[str, str],
    settings: Settings,
    client_host: str | None = None,
) -> None:
    provided_key = headers.get("x-api-key", "")
    if not provided_key or not hmac.compare_digest(provided_key.encode(), settings.api_key.encode()):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing X-API-Key header",
        )

    if settings.require_cf_access:
        # Allow local Raspberry Pi 2 HDMI kiosk browser (still requires valid X-API-Key)
        if is_direct_local_kiosk(client_host, headers):
            return
        # Cloudflare Access injects Cf-Access-Jwt-Assertion after validating Service Token or user session
        cf_jwt = headers.get("cf-access-jwt-assertion", "")
        cf_client_id = headers.get("cf-access-client-id", "")
        if not cf_jwt and not cf_client_id:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Missing Cloudflare Access authentication headers",
            )
        if settings.cf_expected_client_id and cf_client_id:
            if not hmac.compare_digest(cf_client_id, settings.cf_expected_client_id):
                raise HTTPException(
                    status_code=status.HTTP_403_FORBIDDEN,
                    detail="Unexpected Cloudflare Access Service Token client ID",
                )


def _is_remote_pairing_request(connection: Request | WebSocket, settings: Settings) -> bool:
    if not settings.remote_pairing_enabled:
        return False
    # The public hostname is protected by Access. Only the loopback origin is
    # reachable by cloudflared, and the edge adds the authenticated assertion.
    return (
        connection.url.hostname == settings.pairing_remote_origin.removeprefix("https://")
        and bool(connection.headers.get("cf-ray"))
        and bool(connection.headers.get("cf-access-jwt-assertion"))
    )


def verify_http_auth(
    request: Request,
    settings: Settings = Depends(get_settings),
) -> None:
    token = request.headers.get("x-api-key", "")
    if request.scope.get(PAIRING_TRANSPORT):
        device = request.app.state.runtime.pairing.authorize(token)
        if device is None:
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid paired device")
        _enforce_paired_access(request, device)
        return
    if (
        not hmac.compare_digest(token.encode(), settings.api_key.encode())
        and _is_remote_pairing_request(request, settings)
    ):
        device = request.app.state.runtime.pairing.authorize(token)
        if device is not None:
            _enforce_paired_access(request, device)
            return
    client_host = request.client.host if request.client else None
    _verify_headers(request.headers, settings, client_host=client_host)


def _enforce_paired_access(request: Request, device: PairedDevice) -> None:
    if paired_operation(request.method, request.url.path) is None:
        raise HTTPException(status_code=404, detail="Not found")
    if not allows_paired_operation(device.access, request.method, request.url.path):
        raise HTTPException(status_code=403, detail="This phone does not have permission for this action")
    request.scope[PAIRING_TRANSPORT] = True
    request.scope[PAIRED_DEVICE] = device


def verify_websocket_auth(websocket: WebSocket, settings: Settings) -> bool:
    token = websocket.headers.get("x-api-key", "")
    local = websocket.scope.get(PAIRING_TRANSPORT)
    remote = (
        websocket.url.path == "/ws"
        and not hmac.compare_digest(token.encode(), settings.api_key.encode())
        and _is_remote_pairing_request(websocket, settings)
    )
    if local or remote:
        device = websocket.app.state.runtime.pairing.authorize(token)
        if device is not None:
            websocket.scope[PAIRING_TRANSPORT] = True
            websocket.scope[PAIRED_DEVICE] = device
            return True
        if local:
            return False
    headers = {k.lower(): v for k, v in websocket.headers.items()}
    # Allow fallback to query param token for browser WebSocket clients (e.g., Pi 2 HDMI Kiosk)
    if "x-api-key" not in headers and "api_key" in websocket.query_params:
        headers["x-api-key"] = websocket.query_params["api_key"]
    client_host = websocket.client.host if websocket.client else None
    try:
        _verify_headers(headers, settings, client_host=client_host)
        return True
    except HTTPException:
        return False
