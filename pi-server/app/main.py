from __future__ import annotations

import asyncio
import logging
import os
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import List, Optional

from fastapi import Depends, FastAPI, HTTPException, Request, Response, WebSocket, WebSocketDisconnect, status
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, RedirectResponse

from .config import Settings, get_settings
from .database import Database, PairedRoleRequired
from .hardware.base import HardwareDriver, create_hardware_driver
from .hardware.sensors import SensorInputUnavailable, SensorManager, SensorPinUnavailable
from .mobile_dvr_routes import paired_actor_id, router as mobile_dvr_router
from .models import (
    AlarmDismissRequest,
    AlarmPhase,
    AlarmSnoozeRequest,
    AlarmState,
    AlarmTriggerRequest,
    AuxAlarmConfigUpdate,
    AuxAlarmStatus,
    DeviceTokenRequest,
    DvrConfigResponse,
    DvrConfigUpdateRequest,
    DvrTestRequest,
    EventLogEntry,
    IpConfigRequest,
    NetworkStatusResponse,
    RelayRenameRequest,
    RelayState,
    RelayUpdateRequest,
    SensorConfigUpdate,
    SensorCreateRequest,
    SensorManagementOptions,
    SensorSimulateRequest,
    SensorState,
    SetupCompleteRequest,
    SystemSnapshot,
    UpdateRepoConfigRequest,
    VersionStatusResponse,
    WifiConnectRequest,
    WifiNetworkItem,
)
from .pairing_routes import router as pairing_router
from .relay_routes import router as relay_router
from .pairing_models import PairedDevice
from .security import verify_http_auth, verify_websocket_auth
from .services.pairing import PAIRED_DEVICE, PAIRING_TRANSPORT, PairingService
from .services.paired_access import allows_sensor_fields
from .services.pairing_transport import PairingListener
from .services.alarm_service import AlarmService
from .services.audio_alarm_service import AuxAudioAlarmService, AuxVolumeUnavailable
from .services.dvr_config_service import DvrConfigService, DvrRelayUnavailable
from .services.fcm_service import FCMService
from .services.network_service import NetworkSetupService
from .services.relay_service import RelayService
from .services.relay_management import RelayManagement
from .services.update_service import UpdateService
from .services.ws_manager import WebSocketManager

logger = logging.getLogger(__name__)


class AppRuntime:
    """Holds initialized services for the running FastAPI application."""

    def __init__(self, settings: Settings, app: FastAPI) -> None:
        self.settings = settings
        self.db = Database(settings.database_path)
        self.hardware: HardwareDriver = create_hardware_driver(settings.hardware_mode)
        self.ws_manager = WebSocketManager()
        self.fcm_service = FCMService(self.db, settings.firebase_credentials_path)
        self.relay_service = RelayService(
            hardware=self.hardware,
            db=self.db,
            default_relays=settings.default_relays(),
        )
        data_dir = (
            os.path.dirname(os.path.abspath(settings.database_path))
            if settings.database_path != ":memory:"
            else "./data"
        )
        self.pairing = PairingService(self.db)
        self.pairing_listener = PairingListener(app, Path(data_dir) / "pairing")
        self._pairing_start_lock = asyncio.Lock()
        self._pairing_monitor: asyncio.Task | None = None
        self.aux_audio_service = AuxAudioAlarmService(
            enabled=settings.aux_alarm_enabled,
            audio_device=settings.aux_audio_device,
            sound_path=settings.aux_alarm_sound_path,
            volume_percent=settings.aux_alarm_volume,
            data_dir=data_dir,
            dry_run=settings.aux_alarm_dry_run,
            db=self.db,
        )
        self.alarm_service = AlarmService(
            relay_service=self.relay_service,
            fcm_service=self.fcm_service,
            db=self.db,
            aux_audio=self.aux_audio_service,
            alarm_relay_id=settings.alarm_relay_id,
            default_snooze_minutes=settings.alarm_default_snooze_minutes,
            max_siren_seconds=settings.alarm_max_siren_seconds,
        )
        self.sensor_manager = SensorManager(
            hardware=self.hardware,
            db=self.db,
            default_sensors=settings.default_sensors(),
            input_pins=set(settings.sensor_input_pins),
            relay_pins={relay.pin for relay in self.relay_service.list_relays()},
            enabled=settings.sensors_enabled,
        )
        self.relay_management = RelayManagement(
            self.relay_service, self.sensor_manager, set(settings.relay_output_pins),
        )
        self.network_service = NetworkSetupService(
            db=self.db,
            mock_mode=(self.hardware.driver_name == "mock_gpio"),
        )
        self.dvr_config_service = DvrConfigService(
            config_path=settings.dvr_config_path,
            db=self.db,
            app_api_key=settings.api_key,
            dry_run=(settings.aux_alarm_dry_run or self.hardware.driver_name == "mock_gpio"),
        )
        self.update_service = UpdateService(
            db=self.db,
            version_file_path=settings.version_file_path,
            repo_url=settings.update_repo_url,
            branch=settings.update_branch,
            dry_run=(settings.update_dry_run or self.hardware.driver_name == "mock_gpio"),
        )
        self.alarm_service.set_broadcaster(self.broadcast_snapshot)

    def build_snapshot(self, event_limit: int = 25, *, device: PairedDevice | None = None) -> SystemSnapshot:
        return SystemSnapshot(
            version=self.update_service.get_current_version(),
            hardware_driver=self.hardware.driver_name,
            server_time=datetime.now(timezone.utc),
            relays=self.relay_service.list_relays(),
            sensors=self.sensor_manager.list_sensors(),
            alarm=self.alarm_service.get_state(),
            aux_alarm=AuxAlarmStatus(**self.aux_audio_service.get_status()),
            recent_events=self.db.list_events(limit=event_limit),
            paired_access=device.access if device is not None else None,
        )

    async def broadcast_snapshot(self, event_type: str = "state_update") -> None:
        snapshot = self.build_snapshot()
        await self.ws_manager.broadcast(event_type, snapshot.model_dump(mode="json"))

    async def _on_sensor_alert(self, sensor: SensorState) -> None:
        await self.alarm_service.trigger(
            source=f"sensor:{sensor.id}",
            message=f"{sensor.name} detected an alert!",
            can_start=lambda: self.sensor_manager.can_trigger_alarm(sensor),
        )

    async def _on_sensor_change(self, sensor: SensorState) -> None:
        await self.broadcast_snapshot("sensor_updated")

    def start(self, loop: asyncio.AbstractEventLoop) -> None:
        self.sensor_manager.start(
            loop=loop,
            on_alert=self._on_sensor_alert,
            on_change=self._on_sensor_change,
        )
        self.db.add_event(
            category="system",
            action="started",
            details=f"Server started with hardware driver '{self.hardware.driver_name}'",
        )

    async def stop(self) -> None:
        try:
            if self._pairing_monitor is not None:
                self._pairing_monitor.cancel()
                try:
                    await self._pairing_monitor
                except asyncio.CancelledError:
                    pass
            await self.pairing_listener.stop()
        finally:
            await self.alarm_service.shutdown()
            self.hardware.cleanup()
            self.db.close()

    async def start_pairing(self) -> None:
        mock = self.hardware.driver_name == "mock_gpio"
        if not self.settings.pairing_enabled or (mock and not self.settings.pairing_host):
            return
        async with self._pairing_start_lock:
            try:
                await self.pairing_listener.start(
                    self.settings.pairing_host,
                    self.settings.pairing_port,
                    allow_loopback=mock,
                )
            except Exception:
                logger.exception("Local phone pairing is unavailable")
        if self._pairing_monitor is None:
            self._pairing_monitor = asyncio.create_task(self._maintain_pairing())

    async def _maintain_pairing(self) -> None:
        loop = asyncio.get_running_loop()
        next_check = loop.time() + 3600
        while True:
            await asyncio.sleep(15)
            if self.pairing_listener.address is None or loop.time() >= next_check:
                await self.start_pairing()
                next_check = loop.time() + 3600


def create_app(settings: Optional[Settings] = None) -> FastAPI:
    active_settings = settings or get_settings()

    logging.basicConfig(
        level=getattr(logging, active_settings.log_level.upper(), logging.INFO),
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        runtime = AppRuntime(active_settings, app)
        app.state.runtime = runtime
        runtime.start(asyncio.get_running_loop())
        try:
            await runtime.start_pairing()
            yield
        finally:
            await runtime.stop()

    app = FastAPI(
        title="Father System Home — Raspberry Pi 2 Controller",
        version="1.0.0",
        lifespan=lifespan,
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    # Override settings dependency when custom Settings are injected (e.g., tests)
    app.dependency_overrides[get_settings] = lambda: active_settings
    app.include_router(pairing_router)
    app.include_router(mobile_dvr_router)
    app.include_router(relay_router)

    def get_runtime() -> AppRuntime:
        return app.state.runtime

    # --- Local HDMI Kiosk Control UI (Raspberry Pi 2 Display) ---
    kiosk_html_path = os.path.join(os.path.dirname(__file__), "static", "kiosk", "index.html")

    @app.get("/", include_in_schema=False)
    async def root_redirect() -> RedirectResponse:
        return RedirectResponse(url="/kiosk")

    @app.get("/kiosk", include_in_schema=False)
    async def serve_kiosk_ui() -> FileResponse:
        if not os.path.exists(kiosk_html_path):
            raise HTTPException(status_code=404, detail="HDMI Kiosk UI bundle not found")
        return FileResponse(kiosk_html_path, media_type="text/html")

    @app.get("/kiosk/gpio-pinout.png", include_in_schema=False)
    async def serve_gpio_pinout() -> FileResponse:
        diagram = Path(kiosk_html_path).with_name("gpio-pinout.png")
        if not diagram.is_file():
            raise HTTPException(status_code=404, detail="GPIO pinout diagram not found")
        return FileResponse(diagram, media_type="image/png")

    # --- Public Health Endpoint (for Cloudflare Tunnel health check) ---
    @app.get("/health")
    async def health() -> dict:
        rt = get_runtime()
        return {
            "status": "ok",
            "version": rt.update_service.get_current_version(),
            "git_commit": rt.update_service.get_git_commit(),
            "hardware_driver": rt.hardware.driver_name,
            "alarm_phase": rt.alarm_service.get_state().phase.value,
            "ws_clients": rt.ws_manager.active_count,
            "fcm_enabled": rt.fcm_service.enabled,
            "server_time": datetime.now(timezone.utc).isoformat(),
        }

    # --- Authenticated System Snapshot ---
    @app.get("/api/state", response_model=SystemSnapshot, dependencies=[Depends(verify_http_auth)])
    async def get_system_state(request: Request, response: Response) -> SystemSnapshot:
        device = request.scope.get(PAIRED_DEVICE)
        if device is not None:
            response.headers["Cache-Control"] = "no-store"
        return get_runtime().build_snapshot(device=device)

    # --- 4-Relay Control Endpoints ---
    @app.get("/api/relays", response_model=List[RelayState], dependencies=[Depends(verify_http_auth)])
    async def list_relays() -> List[RelayState]:
        return get_runtime().relay_service.list_relays()

    @app.post(
        "/api/relays/{relay_id}",
        response_model=RelayState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def set_relay(relay_id: int, body: RelayUpdateRequest) -> RelayState:
        rt = get_runtime()
        try:
            relay = rt.relay_service.get_relay(relay_id)
        except KeyError as exc:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))

        # Keep active alarm relay (or dedicated alarm relay) synchronized with AlarmService state machine
        alarm_state = rt.alarm_service.get_state()
        if not body.is_on and alarm_state.phase != AlarmPhase.IDLE and alarm_state.alarm_relay_id == relay_id:
            await rt.alarm_service.dismiss(actor="manual_relay_off")
            return rt.relay_service.get_relay(relay_id)
        if relay.is_alarm_relay:
            if body.is_on and alarm_state.phase != AlarmPhase.TRIGGERED:
                await rt.alarm_service.trigger(
                    source="manual_relay",
                    message=f"{relay.name} manually activated",
                    relay_id=relay_id,
                )
            else:
                rt.relay_service.set_relay(relay_id, body.is_on, actor="mobile_app")
                await rt.broadcast_snapshot("relay_updated")
            return rt.relay_service.get_relay(relay_id)

        updated = rt.relay_service.set_relay(relay_id, body.is_on, actor="mobile_app")
        await rt.broadcast_snapshot("relay_updated")
        return updated

    @app.patch(
        "/api/relays/{relay_id}/name",
        response_model=RelayState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def rename_relay(relay_id: int, body: RelayRenameRequest) -> RelayState:
        rt = get_runtime()
        try:
            updated = rt.relay_service.rename_relay(relay_id, body.name)
        except KeyError as exc:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
        await rt.broadcast_snapshot("relay_updated")
        return updated

    # --- Alarm Endpoints (Trigger, Snooze, Close/Dismiss) ---
    @app.get("/api/alarm", response_model=AlarmState, dependencies=[Depends(verify_http_auth)])
    async def get_alarm() -> AlarmState:
        return get_runtime().alarm_service.get_state()

    @app.post(
        "/api/alarm/trigger",
        response_model=AlarmState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def trigger_alarm(body: AlarmTriggerRequest) -> AlarmState:
        try:
            return await get_runtime().alarm_service.trigger(
                source=body.source,
                message=body.message,
                relay_id=body.relay_id,
                mode=body.mode,
                delay_seconds=body.delay_seconds,
                on_seconds=body.on_seconds,
                off_seconds=body.off_seconds,
                repeat_count=body.repeat_count,
                stop_after_seconds=body.stop_after_seconds,
            )
        except KeyError as exc:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))

    @app.post(
        "/api/alarm/snooze",
        response_model=AlarmState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def snooze_alarm(body: AlarmSnoozeRequest) -> AlarmState:
        return await get_runtime().alarm_service.snooze(minutes=body.minutes, actor=body.actor)

    @app.post(
        "/api/alarm/dismiss",
        response_model=AlarmState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def dismiss_alarm(body: AlarmDismissRequest = AlarmDismissRequest()) -> AlarmState:
        return await get_runtime().alarm_service.dismiss(actor=body.actor)

    # --- Raspberry Pi 2 3.5mm AUX Audio Alarm Endpoints ---
    @app.get(
        "/api/aux-alarm",
        response_model=AuxAlarmStatus,
        dependencies=[Depends(verify_http_auth)],
    )
    async def get_aux_alarm() -> AuxAlarmStatus:
        return AuxAlarmStatus(**get_runtime().aux_audio_service.get_status())

    @app.patch(
        "/api/aux-alarm",
        response_model=AuxAlarmStatus,
        dependencies=[Depends(verify_http_auth)],
    )
    async def update_aux_alarm(body: AuxAlarmConfigUpdate) -> AuxAlarmStatus:
        rt = get_runtime()
        try:
            await rt.aux_audio_service.configure(
                enabled=body.enabled,
                volume_percent=body.volume_percent,
                audio_device=body.audio_device,
            )
        except AuxVolumeUnavailable as exc:
            raise HTTPException(status_code=503, detail=str(exc)) from exc
        # Immediately stop/start AUX speaker if an alarm is currently ringing
        if rt.alarm_service.get_state().phase == AlarmPhase.TRIGGERED:
            if rt.aux_audio_service.enabled:
                await rt.aux_audio_service.start_alarm_loop()
            else:
                await rt.aux_audio_service.stop()
        elif not rt.aux_audio_service.enabled:
            await rt.aux_audio_service.stop()

        rt.db.add_event(
            category="alarm",
            action="aux_config",
            details=(
                f"AUX audio alarm updated: enabled={rt.aux_audio_service.enabled}, "
                f"volume={rt.aux_audio_service.volume_percent}%"
            ),
        )
        await rt.broadcast_snapshot("state_update")
        return AuxAlarmStatus(**rt.aux_audio_service.get_status())

    @app.post(
        "/api/aux-alarm/test",
        dependencies=[Depends(verify_http_auth)],
    )
    async def test_aux_alarm() -> dict:
        rt = get_runtime()
        result = await rt.aux_audio_service.play_test_tone()
        if not result["played"]:
            raise HTTPException(status_code=503, detail=result["error"])
        rt.db.add_event(
            category="alarm",
            action="aux_test",
            details="Played test alarm tone on 3.5mm AUX output",
        )
        return result

    # --- Sensor Endpoints ---
    @app.get(
        "/api/v1/sensors/options",
        response_model=SensorManagementOptions,
        dependencies=[Depends(verify_http_auth)],
    )
    async def sensor_management_options() -> SensorManagementOptions:
        return get_runtime().sensor_manager.management_options()

    @app.post(
        "/api/v1/sensors",
        response_model=SensorState,
        status_code=status.HTTP_201_CREATED,
        dependencies=[Depends(verify_http_auth)],
    )
    async def add_sensor(body: SensorCreateRequest) -> SensorState:
        try:
            return await get_runtime().sensor_manager.add_sensor(body)
        except SensorPinUnavailable as exc:
            raise HTTPException(status_code=status.HTTP_409_CONFLICT, detail=str(exc)) from exc
        except SensorInputUnavailable as exc:
            raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc

    @app.delete(
        "/api/v1/sensors/{sensor_id}",
        status_code=status.HTTP_204_NO_CONTENT,
        dependencies=[Depends(verify_http_auth)],
    )
    async def remove_sensor(sensor_id: str) -> Response:
        try:
            await get_runtime().sensor_manager.remove_sensor(sensor_id)
        except SensorInputUnavailable as exc:
            raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc
        return Response(status_code=status.HTTP_204_NO_CONTENT)

    @app.get("/api/sensors", response_model=List[SensorState], dependencies=[Depends(verify_http_auth)])
    async def list_sensors() -> List[SensorState]:
        return get_runtime().sensor_manager.list_sensors()

    @app.patch(
        "/api/sensors/{sensor_id}",
        response_model=SensorState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def update_sensor(sensor_id: str, body: SensorConfigUpdate, request: Request) -> SensorState:
        device = request.scope.get(PAIRED_DEVICE)
        if not allows_sensor_fields(device.access if device is not None else None, body.model_fields_set):
            raise HTTPException(status_code=403, detail="This phone can only arm or disarm assigned sensors")
        try:
            return await get_runtime().sensor_manager.update_sensor_config(sensor_id, body)
        except KeyError as exc:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))

    @app.post(
        "/api/sensors/{sensor_id}/simulate",
        response_model=SensorState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def simulate_sensor(sensor_id: str, body: SensorSimulateRequest) -> SensorState:
        try:
            return await get_runtime().sensor_manager.simulate(sensor_id, body.triggered)
        except KeyError as exc:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))

    # --- FCM Push Device Registration ---
    @app.post("/api/devices/register", dependencies=[Depends(verify_http_auth)])
    async def register_device(body: DeviceTokenRequest, request: Request) -> dict:
        rt = get_runtime()
        paired_digest = (
            rt.pairing.token_digest(request.headers["x-api-key"])
            if request.scope.get(PAIRING_TRANSPORT) else None
        )
        if not rt.db.upsert_device_token(body.token, body.platform, body.device_name, paired_digest):
            raise HTTPException(status_code=401, detail="Invalid paired device")
        return {"status": "registered", "fcm_enabled": rt.fcm_service.enabled}

    @app.delete("/api/devices/register", dependencies=[Depends(verify_http_auth)])
    async def unregister_device(token: str) -> dict:
        get_runtime().db.remove_device_token(token)
        return {"status": "removed"}

    # --- Audit / Event Log ---
    @app.get(
        "/api/events",
        response_model=List[EventLogEntry],
        dependencies=[Depends(verify_http_auth)],
    )
    async def list_events(limit: int = 50) -> List[EventLogEntry]:
        safe_limit = max(1, min(limit, 200))
        return get_runtime().db.list_events(limit=safe_limit)

    # --- First-Time Setup Wizard & Network Config (Wi-Fi / Ethernet / IP) ---
    @app.get(
        "/api/system/network",
        response_model=NetworkStatusResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def get_network_status() -> NetworkStatusResponse:
        data = await get_runtime().network_service.get_status()
        return NetworkStatusResponse(**data)

    @app.get(
        "/api/system/wifi/scan",
        response_model=List[WifiNetworkItem],
        dependencies=[Depends(verify_http_auth)],
    )
    async def scan_wifi() -> List[WifiNetworkItem]:
        items = await get_runtime().network_service.scan_wifi()
        return [WifiNetworkItem(**i) for i in items]

    @app.post(
        "/api/system/wifi/connect",
        dependencies=[Depends(verify_http_auth)],
    )
    async def connect_wifi(body: WifiConnectRequest) -> dict:
        try:
            res = await get_runtime().network_service.connect_wifi(body.ssid, body.password)
            await get_runtime().broadcast_snapshot("state_update")
            return res
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))

    @app.post(
        "/api/system/ip-config",
        dependencies=[Depends(verify_http_auth)],
    )
    async def configure_ip(body: IpConfigRequest) -> dict:
        try:
            res = await get_runtime().network_service.configure_ip(
                interface=body.interface,
                mode=body.mode,
                ip_cidr=body.ip_cidr,
                gateway=body.gateway,
                dns=body.dns,
            )
            await get_runtime().broadcast_snapshot("state_update")
            return res
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
        except RuntimeError as exc:
            raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))

    @app.post(
        "/api/system/setup/complete",
        dependencies=[Depends(verify_http_auth)],
    )
    async def complete_setup(body: SetupCompleteRequest = SetupCompleteRequest()) -> dict:
        completed = get_runtime().network_service.set_setup_completed(body.completed)
        await get_runtime().broadcast_snapshot("state_update")
        return {"setup_completed": completed}

    # --- Versioning & Remote OTA Updates (Git or .zip/.tar.gz upload) ---
    @app.get(
        "/api/system/version",
        response_model=VersionStatusResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def get_version_status() -> VersionStatusResponse:
        return VersionStatusResponse(**get_runtime().update_service.get_status())

    @app.put(
        "/api/system/update/config",
        response_model=VersionStatusResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def configure_update_repo(body: UpdateRepoConfigRequest) -> VersionStatusResponse:
        status_dict = get_runtime().update_service.set_repo_config(body.repo_url, body.branch)
        return VersionStatusResponse(**status_dict)

    @app.post(
        "/api/system/update/check",
        response_model=VersionStatusResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def check_updates() -> VersionStatusResponse:
        status_dict = await get_runtime().update_service.check_for_updates()
        return VersionStatusResponse(**status_dict)

    @app.post(
        "/api/system/update/apply",
        response_model=VersionStatusResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def apply_git_update() -> VersionStatusResponse:
        try:
            status_dict = await get_runtime().update_service.apply_git_update()
            return VersionStatusResponse(**status_dict)
        except RuntimeError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))

    @app.post(
        "/api/system/update/upload",
        response_model=VersionStatusResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def upload_ota_update(request: Request) -> VersionStatusResponse:
        filename = request.headers.get("x-update-filename", "update.tar.gz")
        raw_bytes = await request.body()
        try:
            status_dict = await get_runtime().update_service.apply_uploaded_archive(filename, raw_bytes)
            return VersionStatusResponse(**status_dict)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc))
        except Exception as exc:
            raise HTTPException(status_code=status.HTTP_500_INTERNAL_SERVER_ERROR, detail=str(exc))

    # --- AD-1A08 / Dahua DVR Voice Alert Config & Testing Endpoints ---
    @app.get(
        "/api/dvr/config",
        response_model=DvrConfigResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def get_dvr_config() -> DvrConfigResponse:
        return DvrConfigResponse(**get_runtime().dvr_config_service.get_public_config())

    @app.put(
        "/api/dvr/config",
        response_model=DvrConfigResponse,
        dependencies=[Depends(verify_http_auth)],
    )
    async def update_dvr_config(body: DvrConfigUpdateRequest) -> DvrConfigResponse:
        try:
            updated = await get_runtime().dvr_config_service.update_config(
                body.model_dump(mode="json", exclude_none=True)
            )
        except DvrRelayUnavailable as exc:
            raise HTTPException(status_code=422, detail=str(exc)) from exc
        await get_runtime().broadcast_snapshot("state_update")
        return DvrConfigResponse(**updated)

    @app.post(
        "/api/dvr/test",
        dependencies=[Depends(verify_http_auth)],
    )
    async def test_dvr_voice(body: DvrTestRequest = DvrTestRequest()) -> dict:
        return await get_runtime().dvr_config_service.test_voice(channel=body.channel)

    @app.post(
        "/api/v1/dvr/channels/{channel}/trigger-alarm",
        response_model=AlarmState,
        dependencies=[Depends(verify_http_auth)],
    )
    @app.post(
        "/api/dvr/channels/{channel}/trigger-alarm",
        response_model=AlarmState,
        dependencies=[Depends(verify_http_auth)],
    )
    async def trigger_dvr_channel_alarm(channel: int, request: Request) -> AlarmState:
        if not (0 <= channel <= 7):
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Channel must be 0..7")
        rt = get_runtime()
        cfg = rt.dvr_config_service.get_public_config()
        ch = cfg["channels"][channel]
        from .models import AlarmMode

        mode = AlarmMode.PULSE if ch["alarm_mode"] == "pulse" else AlarmMode.CONTINUOUS
        actor_id = paired_actor_id(request)
        try:
            return await rt.alarm_service.trigger(
                source=f"dvr_ch{channel}",
                message=f"Camera {channel + 1} ({ch['name']}) alarm triggered",
                relay_id=int(ch["alarm_relay_id"]),
                mode=mode,
                delay_seconds=float(ch["alarm_delay_seconds"]),
                on_seconds=float(ch["alarm_on_seconds"]),
                off_seconds=float(ch["alarm_off_seconds"]),
                repeat_count=int(ch["alarm_repeat_count"]),
                stop_after_seconds=float(ch["alarm_stop_after_seconds"]),
                can_start=lambda: rt.dvr_config_service.check_mobile_access(actor_id),
            )
        except PairedRoleRequired as exc:
            raise HTTPException(status_code=403, detail=str(exc)) from exc

    # --- Live WebSocket Stream ---
    @app.websocket("/ws")
    async def websocket_endpoint(websocket: WebSocket) -> None:
        if not verify_websocket_auth(websocket, active_settings):
            await websocket.close(code=status.WS_1008_POLICY_VIOLATION)
            return

        rt = get_runtime()
        guard = (
            lambda: verify_websocket_auth(websocket, active_settings)
        ) if websocket.scope.get(PAIRING_TRANSPORT) else None
        if not await rt.ws_manager.connect(websocket, guard=guard):
            return
        try:
            # Push initial snapshot immediately upon connection
            snapshot = rt.build_snapshot(device=websocket.scope.get(PAIRED_DEVICE))
            await websocket.send_json(
                {"type": "snapshot", "data": snapshot.model_dump(mode="json")}
            )
            while True:
                data = await websocket.receive_json()
                action = data.get("action")
                if action == "ping":
                    await websocket.send_json({"type": "pong", "data": {"ts": datetime.now(timezone.utc).isoformat()}})
                elif action == "refresh":
                    snap = rt.build_snapshot(device=websocket.scope.get(PAIRED_DEVICE))
                    await websocket.send_json({"type": "snapshot", "data": snap.model_dump(mode="json")})
        except WebSocketDisconnect:
            pass
        except Exception:
            logger.debug("WebSocket stream closed with an error", exc_info=True)
        finally:
            rt.ws_manager.disconnect(websocket)

    return app


app = create_app()
