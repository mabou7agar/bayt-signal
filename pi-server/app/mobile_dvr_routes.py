import asyncio
from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Path, Request, Response

from .database import PairedRoleRequired
from .mobile_dvr_models import MobileDvrChannelSettings, MobileDvrConfig, MobileDvrSettings
from .models import DvrTestRequest
from .security import verify_http_auth
from .services.dvr_config_service import DvrPasswordRequired, DvrRelayUnavailable
from .services.pairing import PAIRED_DEVICE

router = APIRouter(prefix="/api/v1/dvr", dependencies=[Depends(verify_http_auth)], tags=["DVR"])
Channel = Annotated[int, Path(ge=0, le=7)]


def paired_actor_id(request: Request) -> str | None:
    actor = request.scope.get(PAIRED_DEVICE)
    return actor.id if actor is not None else None


@router.get("/config")
async def read_config(request: Request, response: Response) -> MobileDvrConfig:
    response.headers["Cache-Control"] = "no-store"
    config = await asyncio.to_thread(request.app.state.runtime.dvr_config_service.get_public_config)
    return MobileDvrConfig.model_validate(config)


@router.patch("/config")
async def change_settings(body: MobileDvrSettings, request: Request) -> MobileDvrConfig:
    runtime = request.app.state.runtime
    try:
        updated = await runtime.dvr_config_service.update_mobile_settings(body, paired_actor_id(request))
    except DvrPasswordRequired as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except PairedRoleRequired as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    await runtime.broadcast_snapshot("state_update")
    return MobileDvrConfig.model_validate(updated)


@router.patch("/channels/{channel}")
async def change_channel(channel: Channel, body: MobileDvrChannelSettings, request: Request) -> MobileDvrConfig:
    runtime = request.app.state.runtime
    try:
        updated = await runtime.dvr_config_service.update_mobile_channel(channel, body, paired_actor_id(request))
    except DvrRelayUnavailable as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    except PairedRoleRequired as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    await runtime.broadcast_snapshot("state_update")
    return MobileDvrConfig.model_validate(updated)


@router.post("/test-voice")
async def test_voice(request: Request, body: DvrTestRequest = DvrTestRequest()) -> dict[str, bool]:
    try:
        result = await request.app.state.runtime.dvr_config_service.test_voice(
            channel=body.channel, actor_id=paired_actor_id(request),
        )
    except PairedRoleRequired as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    return {"played": bool(result["played"])}
