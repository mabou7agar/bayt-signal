from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Path, Request, Response

from .database import PairedRoleRequired
from .pairing_models import DeviceRole, PairedDevice, PairingGrant, PhoneInvitationRequest
from .security import is_direct_local_kiosk, verify_http_auth
from .services.pairing import (
    PAIRED_DEVICE, PAIRING_TRANSPORT, PairedCredential, PairedRemoteConnection, PairingAddress,
    PairingQr, PairingRedemption, PhoneInvitation,
)

router = APIRouter(prefix="/api/v1/pairing", tags=["pairing"])
DeviceId = Annotated[str, Path(pattern=r"^[0-9a-f]{32}$")]


def require_console(request: Request) -> None:
    host = request.client.host if request.client else None
    if request.scope.get(PAIRING_TRANSPORT) or not is_direct_local_kiosk(host, request.headers):
        raise HTTPException(status_code=403, detail="Pairing must be managed on the HDMI console")


def require_phone_manager(request: Request) -> None:
    device = request.scope.get(PAIRED_DEVICE)
    if device is not None and device.access.role == DeviceRole.FULL:
        return
    require_console(request)


async def local_pairing_address(request: Request) -> PairingAddress:
    runtime = request.app.state.runtime
    await runtime.start_pairing()
    address = runtime.pairing_listener.address
    if address is None:
        raise HTTPException(status_code=503, detail="Local pairing is unavailable")
    return address


@router.post("/session", dependencies=[Depends(verify_http_auth), Depends(require_console)])
async def create_pairing_qr(request: Request, response: Response, grant: PairingGrant | None = None) -> PairingQr:
    address = await local_pairing_address(request)
    response.headers["Cache-Control"] = "no-store"
    return request.app.state.runtime.pairing.issue(address, grant or PairingGrant())


@router.delete("/session", status_code=204, dependencies=[Depends(verify_http_auth), Depends(require_console)])
async def cancel_pairing_qr(request: Request) -> Response:
    request.app.state.runtime.pairing.cancel()
    return Response(status_code=204)


def require_paired_issuer(request: Request) -> PairedDevice:
    device = request.scope.get(PAIRED_DEVICE)
    if device is None or device.access.role != DeviceRole.FULL:
        raise HTTPException(status_code=403, detail="Phone invitations require a Full access paired phone")
    return device


@router.post("/invitations", dependencies=[Depends(verify_http_auth)])
async def invite_phone(
    body: PhoneInvitationRequest, request: Request, response: Response,
    issuer: Annotated[PairedDevice, Depends(require_paired_issuer)],
) -> PhoneInvitation:
    address = await local_pairing_address(request)
    response.headers["Cache-Control"] = "no-store"
    try:
        return request.app.state.runtime.pairing.issue_invitation(address, body.label, issuer.id)
    except PairedRoleRequired as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc


@router.delete("/invitations", status_code=204, dependencies=[Depends(verify_http_auth)])
async def cancel_phone_invitation(
    request: Request, issuer: Annotated[PairedDevice, Depends(require_paired_issuer)],
) -> Response:
    request.app.state.runtime.pairing.cancel(issuer.id)
    return Response(status_code=204)


@router.post("/redeem", response_model_exclude_none=True)
async def redeem_pairing_code(
    body: PairingRedemption, request: Request, response: Response,
) -> PairedCredential:
    if not request.scope.get(PAIRING_TRANSPORT):
        raise HTTPException(status_code=404, detail="Not found")
    runtime = request.app.state.runtime
    credential = runtime.pairing.redeem(body.code)
    if credential is None:
        raise HTTPException(status_code=410, detail="Pairing code expired or already used")
    response.headers["Cache-Control"] = "no-store"
    settings = runtime.settings
    if body.include_remote and settings.remote_pairing_enabled:
        credential.remote = PairedRemoteConnection(
            origin=settings.pairing_remote_origin,
            cf_access_client_id=settings.pairing_remote_client_id,
            cf_access_client_secret=settings.pairing_remote_client_secret,
        )
    return credential


@router.delete("/devices", status_code=204, dependencies=[Depends(verify_http_auth), Depends(require_console)])
async def forget_paired_devices(request: Request) -> Response:
    runtime = request.app.state.runtime
    runtime.pairing.revoke_all()
    await runtime.ws_manager.close_matching(lambda ws: ws.scope.get(PAIRING_TRANSPORT) is True)
    return Response(status_code=204)


@router.get("/devices", dependencies=[Depends(verify_http_auth), Depends(require_phone_manager)])
async def list_paired_devices(request: Request, response: Response) -> list[PairedDevice]:
    response.headers["Cache-Control"] = "no-store"
    caller = request.scope.get(PAIRED_DEVICE)
    if caller is not None:
        response.headers["X-Current-Paired-Phone"] = caller.id
    return request.app.state.runtime.pairing.list_devices()


@router.put("/devices/{device_id}", dependencies=[Depends(verify_http_auth), Depends(require_phone_manager)])
async def set_device_permissions(device_id: DeviceId, grant: PairingGrant, request: Request) -> PairedDevice:
    runtime = request.app.state.runtime
    try:
        device = runtime.pairing.update_device(device_id, grant, actor=request.scope.get(PAIRED_DEVICE))
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    if device is None:
        raise HTTPException(status_code=404, detail="Paired phone not found")
    await runtime.ws_manager.close_matching(lambda ws: _socket_for_device(ws.scope, device_id))
    return device


@router.delete("/devices/{device_id}", status_code=204, dependencies=[Depends(verify_http_auth), Depends(require_phone_manager)])
async def revoke_device(device_id: DeviceId, request: Request) -> Response:
    runtime = request.app.state.runtime
    try:
        revoked = runtime.pairing.revoke_device(device_id, actor=request.scope.get(PAIRED_DEVICE))
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    if not revoked:
        raise HTTPException(status_code=404, detail="Paired phone not found")
    await runtime.ws_manager.close_matching(lambda ws: _socket_for_device(ws.scope, device_id))
    return Response(status_code=204)


def _socket_for_device(scope: dict, device_id: str) -> bool:
    device = scope.get(PAIRED_DEVICE)
    return device is not None and device.id == device_id
