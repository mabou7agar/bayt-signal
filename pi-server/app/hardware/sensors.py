from __future__ import annotations

import asyncio
import logging
from datetime import datetime, timezone
from typing import Awaitable, Callable, Dict, List, Optional
from uuid import uuid4

from ..database import Database
from ..models import SensorConfigUpdate, SensorCreateRequest, SensorManagementOptions, SensorState
from .base import HardwareDriver

logger = logging.getLogger(__name__)

SensorAlertHandler = Callable[[SensorState], Awaitable[None]]


class SensorPinUnavailable(ValueError):
    pass


class SensorInputUnavailable(RuntimeError):
    pass


class SensorManager:
    """Manages extensible digital GPIO sensor inputs and routes armed triggers to the alarm engine."""

    def __init__(
        self,
        hardware: HardwareDriver,
        db: Database,
        default_sensors: List[dict],
        input_pins: set[int],
        relay_pins: set[int],
        enabled: bool = True,
    ) -> None:
        self._hardware = hardware
        self._db = db
        self._enabled = enabled
        self._input_pins = input_pins - relay_pins
        self._sensors: Dict[str, SensorState] = {}
        self._loop: Optional[asyncio.AbstractEventLoop] = None
        self._on_alert: Optional[SensorAlertHandler] = None
        self._on_change: Optional[Callable[[SensorState], Awaitable[None]]] = None

        rows = self._db.ensure_sensors(default_sensors)
        for row in rows:
            self._sensors[row["id"]] = SensorState(
                id=row["id"],
                name=row["name"],
                sensor_type=row["sensor_type"],
                pin=row["pin"],
                pull_up=bool(row["pull_up"]),
                active_high=bool(row["active_high"]),
                armed=bool(row["armed"]),
                triggers_alarm=bool(row["triggers_alarm"]),
                debounce_ms=row["debounce_ms"],
                triggered=False,
                last_triggered_at=(
                    datetime.fromisoformat(row["last_triggered_at"])
                    if row["last_triggered_at"]
                    else None
                ),
            )

    def start(
        self,
        loop: asyncio.AbstractEventLoop,
        on_alert: SensorAlertHandler,
        on_change: Callable[[SensorState], Awaitable[None]],
    ) -> None:
        self._loop = loop
        self._on_alert = on_alert
        self._on_change = on_change
        if not self._enabled:
            logger.info("GPIO sensors disabled by config")
            return

        for sensor in self._sensors.values():
            self._start_input(sensor)

    def _start_input(self, sensor: SensorState) -> None:
        self._hardware.setup_sensor(
            sensor_id=sensor.id,
            pin=sensor.pin,
            pull_up=sensor.pull_up,
            active_high=sensor.active_high,
            debounce_ms=sensor.debounce_ms,
            on_change=self._handle_gpio_thread_callback,
        )
        sensor.triggered = self._hardware.read_sensor(sensor.id)

    def management_options(self) -> SensorManagementOptions:
        return SensorManagementOptions(
            enabled=self._enabled,
            available_pins=sorted(self._input_pins - self.claimed_pins) if self._enabled else [],
        )

    @property
    def claimed_pins(self) -> set[int]:
        return {sensor.pin for sensor in self._sensors.values()}

    def reserve_relay_pin(self, pin: int) -> None:
        self._input_pins.discard(pin)

    async def add_sensor(self, request: SensorCreateRequest) -> SensorState:
        if not self._enabled:
            raise SensorInputUnavailable("GPIO sensors are disabled")
        if request.pin not in self.management_options().available_pins:
            raise SensorPinUnavailable("BCM pin is reserved or already in use")

        sensor = SensorState(id=f"sensor_{uuid4().hex}", **request.model_dump())
        try:
            self._start_input(sensor)
        except Exception as exc:
            self._release_after_failed_add(sensor)
            logger.exception("Could not configure BCM %d as a sensor input", sensor.pin)
            raise SensorInputUnavailable("Could not start monitoring this GPIO input") from exc

        try:
            self._db.add_sensor(sensor)
        except Exception:
            self._release_after_failed_add(sensor)
            raise
        self._sensors[sensor.id] = sensor
        await self._publish_change(sensor)
        return sensor

    def _release_after_failed_add(self, sensor: SensorState) -> None:
        try:
            self._hardware.remove_sensor(sensor.id)
        except Exception:
            logger.exception("Could not release BCM %d after failed sensor creation", sensor.pin)

    async def remove_sensor(self, sensor_id: str) -> None:
        sensor = self._sensors.get(sensor_id)
        if sensor is None:
            return
        if self._enabled:
            try:
                self._hardware.remove_sensor(sensor_id)
            except Exception as exc:
                logger.exception("Could not release BCM %d", sensor.pin)
                raise SensorInputUnavailable("Could not release this GPIO input") from exc
        try:
            self._db.remove_sensor(sensor)
        except Exception:
            if self._enabled:
                try:
                    self._start_input(sensor)
                except Exception:
                    logger.exception("Could not restore BCM %d after failed sensor removal", sensor.pin)
            raise
        del self._sensors[sensor_id]
        await self._publish_change(sensor)

    async def _publish_change(self, sensor: SensorState) -> None:
        if self._on_change is not None:
            await self._on_change(sensor)

    def _handle_gpio_thread_callback(self, sensor_id: str, triggered: bool) -> None:
        if self._loop is None or self._loop.is_closed():
            return
        self._loop.call_soon_threadsafe(
            lambda: asyncio.create_task(self._process_sensor_change(sensor_id, triggered))
        )

    async def _process_sensor_change(self, sensor_id: str, triggered: bool) -> None:
        sensor = self._sensors.get(sensor_id)
        if sensor is None:
            return

        sensor.triggered = triggered
        if triggered:
            now = datetime.now(timezone.utc)
            sensor.last_triggered_at = now
            self._db.update_sensor(sensor_id, last_triggered_at=now.isoformat())
            self._db.add_event(
                category="sensor",
                action="triggered",
                details=f"{sensor.name} (BCM {sensor.pin}) triggered (armed={sensor.armed})",
            )

        await self._publish_change(sensor)

        if triggered and self._on_alert is not None and self.can_trigger_alarm(sensor):
            await self._on_alert(sensor)

    def can_trigger_alarm(self, sensor: SensorState) -> bool:
        return self._sensors.get(sensor.id) is sensor and sensor.armed and sensor.triggers_alarm

    def list_sensors(self) -> List[SensorState]:
        return sorted(self._sensors.values(), key=lambda sensor: sensor.pin)

    def get_sensor(self, sensor_id: str) -> SensorState:
        sensor = self._sensors.get(sensor_id)
        if sensor is None:
            raise KeyError(f"Unknown sensor: {sensor_id}")
        return sensor

    async def update_sensor_config(self, sensor_id: str, patch: SensorConfigUpdate) -> SensorState:
        sensor = self.get_sensor(sensor_id)
        if patch.name is not None:
            sensor.name = patch.name
        if patch.armed is not None:
            sensor.armed = patch.armed
        if patch.triggers_alarm is not None:
            sensor.triggers_alarm = patch.triggers_alarm

        self._db.update_sensor(
            sensor_id,
            name=patch.name,
            armed=patch.armed,
            triggers_alarm=patch.triggers_alarm,
        )
        self._db.add_event(
            category="sensor",
            action="updated",
            details=f"{sensor.name}: armed={sensor.armed}, triggers_alarm={sensor.triggers_alarm}",
        )
        await self._publish_change(sensor)
        return sensor

    async def simulate(self, sensor_id: str, triggered: bool) -> SensorState:
        sensor = self.get_sensor(sensor_id)
        # Update hardware mock state and run processing directly in current loop so caller sees updated state immediately
        if self._hardware.driver_name != "mock_gpio":
            raise RuntimeError("Sensor simulation is only permitted when running with mock_gpio")
        # Directly update mock state without double-firing callback
        self._hardware._sensors[sensor_id] = bool(triggered)  # type: ignore[attr-defined]
        await self._process_sensor_change(sensor_id, bool(triggered))
        return sensor
