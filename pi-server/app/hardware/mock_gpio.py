from __future__ import annotations

import logging
from typing import Dict

from .base import HardwareDriver, SensorCallback

logger = logging.getLogger(__name__)


class MockHardwareDriver(HardwareDriver):
    """In-memory GPIO driver for development, testing, and desktop simulation."""

    driver_name = "mock_gpio"

    def __init__(self) -> None:
        self._relays: Dict[int, bool] = {}
        self._relay_pins: Dict[int, int] = {}
        self._sensors: Dict[str, bool] = {}
        self._sensor_callbacks: Dict[str, SensorCallback] = {}

    def setup_relay(self, relay_id: int, pin: int, active_low: bool, initial_on: bool = False) -> None:
        self._relays[relay_id] = bool(initial_on)
        self._relay_pins[relay_id] = pin
        logger.info(
            "[MOCK GPIO] Relay %d configured on BCM %d (active_low=%s, initial_on=%s)",
            relay_id,
            pin,
            active_low,
            initial_on,
        )

    def set_relay(self, relay_id: int, is_on: bool) -> None:
        if relay_id not in self._relays:
            raise KeyError(f"Relay {relay_id} is not initialized")
        self._relays[relay_id] = bool(is_on)
        logger.info("[MOCK GPIO] Relay %d (BCM %d) -> %s", relay_id, self._relay_pins[relay_id], "ON" if is_on else "OFF")

    def get_relay(self, relay_id: int) -> bool:
        if relay_id not in self._relays:
            raise KeyError(f"Relay {relay_id} is not initialized")
        return self._relays[relay_id]

    def remove_relay(self, relay_id: int) -> None:
        self._relays.pop(relay_id, None)
        self._relay_pins.pop(relay_id, None)

    def setup_sensor(
        self,
        sensor_id: str,
        pin: int,
        pull_up: bool,
        active_high: bool,
        debounce_ms: int,
        on_change: SensorCallback,
    ) -> None:
        self._sensors[sensor_id] = False
        self._sensor_callbacks[sensor_id] = on_change
        logger.info(
            "[MOCK GPIO] Sensor %s configured on BCM %d (pull_up=%s, active_high=%s)",
            sensor_id,
            pin,
            pull_up,
            active_high,
        )

    def read_sensor(self, sensor_id: str) -> bool:
        if sensor_id not in self._sensors:
            raise KeyError(f"Sensor {sensor_id} is not initialized")
        return self._sensors[sensor_id]

    def remove_sensor(self, sensor_id: str) -> None:
        self._sensor_callbacks.pop(sensor_id, None)
        self._sensors.pop(sensor_id, None)

    def simulate_sensor(self, sensor_id: str, triggered: bool) -> bool:
        if sensor_id not in self._sensors:
            raise KeyError(f"Sensor {sensor_id} is not initialized")
        self._sensors[sensor_id] = bool(triggered)
        cb = self._sensor_callbacks.get(sensor_id)
        if cb is not None:
            cb(sensor_id, bool(triggered))
        return self._sensors[sensor_id]

    def cleanup(self) -> None:
        for relay_id in list(self._relays.keys()):
            self._relays[relay_id] = False
        self._sensor_callbacks.clear()
        self._sensors.clear()
