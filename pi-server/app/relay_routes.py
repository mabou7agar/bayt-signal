from fastapi import APIRouter, Depends, HTTPException, Request, Response

from .database import PairedRoleRequired
from .models import RelayCreateRequest, RelayManagementOptions, RelayState
from .security import verify_http_auth
from .services.pairing import PAIRED_DEVICE
from .services.relay_service import RelayOutputUnavailable, RelayPinUnavailable

router = APIRouter(prefix="/api/v1/relays", tags=["relays"], dependencies=[Depends(verify_http_auth)])


@router.get("/options")
async def relay_options(request: Request, response: Response) -> RelayManagementOptions:
    response.headers["Cache-Control"] = "no-store"
    return request.app.state.runtime.relay_management.options()


@router.post("", status_code=201)
async def add_relay(body: RelayCreateRequest, request: Request) -> RelayState:
    runtime = request.app.state.runtime
    actor = request.scope.get(PAIRED_DEVICE)
    try:
        relay = runtime.relay_management.add(body, actor.id if actor else None)
    except RelayPinUnavailable as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except RelayOutputUnavailable as exc:
        raise HTTPException(status_code=503, detail=str(exc)) from exc
    except PairedRoleRequired as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    await runtime.broadcast_snapshot("relay_updated")
    return relay
