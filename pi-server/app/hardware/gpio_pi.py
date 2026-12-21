from __future__ import annotations

import logging
from typing import Dict

from .base import HardwareDriver, SensorCallback

logger = logging.getLogger(__name__)


class RaspberryPiHardwareDriver(HardwareDriver):
    """Real Raspberry Pi 2 GPIO driver using gpiozero (RPi.GPIO / lgpio pin factory)."""

    driver_name = "raspberry_pi_gpiozero"

    def __init__(self) -> None:
        try:
            from gpiozero import DigitalInputDevice, OutputDevice  # type: ignore
        except ImportError as exc:
            raise RuntimeError(
                "gpiozero is not installed. Install with: pip install gpiozero RPi.GPIO"
            ) from exc

        self._OutputDevice = OutputDevice
        self._DigitalInputDevice = DigitalInputDevice
        self._relays: Dict[int, object] = {}
        self._sensors: Dict[str, object] = {}
        self._sensor_active_high: Dict[str, bool] = {}

    def setup_relay(self, relay_id: int, pin: int, active_low: bool, initial_on: bool = False) -> None:
        # Glitch-free initialization for Active-LOW relay boards:
        # active_high=False + initial_value=False drives the pin HIGH immediately (Relay OFF).
        device = self._OutputDevice(
            pin,
            active_high=not active_low,
            initial_value=initial_on,
        )
        self._relays[relay_id] = device
        logger.info(
            "Configured Pi GPIO relay %d on BCM %d (active_low=%s, initial_on=%s)",
            relay_id,
            pin,
            active_low,
            initial_on,
        )

    def set_relay(self, relay_id: int, is_on: bool) -> None:
        device = self._relays.get(relay_id)
        if device is None:
            raise KeyError(f"Relay {relay_id} is not initialized")
        if is_on:
            device.on()  # type: ignore[attr-defined]
        else:
            device.off()  # type: ignore[attr-defined]

    def get_relay(self, relay_id: int) -> bool:
        device = self._relays.get(relay_id)
        if device is None:
            raise KeyError(f"Relay {relay_id} is not initialized")
        return bool(device.is_active)  # type: ignore[attr-defined]

    def remove_relay(self, relay_id: int) -> None:
        device = self._relays.pop(relay_id, None)
        if device is not None:
            try:
                device.off()  # type: ignore[attr-defined]
            finally:
                device.close()  # type: ignore[attr-defined]

    def setup_sensor(
        self,
        sensor_id: str,
        pin: int,
        pull_up: bool,
        active_high: bool,
        debounce_ms: int,
        on_change: SensorCallback,
    ) -> None:
        # In gpiozero, DigitalInputDevice(pull_up=True) treats LOW as active;
        # we normalize to `active_high` explicitly so wiring semantics are crystal clear.
        device = self._DigitalInputDevice(
            pin,
            pull_up=pull_up,
            bounce_time=max(debounce_ms, 10) / 1000.0,
        )
        def _is_triggered() -> bool:
            raw_high = (not bool(device.is_active)) if pull_up else bool(device.is_active)
            return raw_high if active_high else (not raw_high)

        def _handle_edge() -> None:
            try:
                on_change(sensor_id, _is_triggered())
            except Exception:
                logger.exception("Error handling sensor edge for %s", sensor_id)

        try:
            device.when_activated = _handle_edge
            device.when_deactivated = _handle_edge
        except Exception:
            device.close()
            raise
        self._sensors[sensor_id] = device
        self._sensor_active_high[sensor_id] = active_high
        logger.info(
            "Configured Pi GPIO sensor %s on BCM %d (pull_up=%s, active_high=%s)",
            sensor_id,
            pin,
            pull_up,
            active_high,
        )

    def read_sensor(self, sensor_id: str) -> bool:
        device = self._sensors.get(sensor_id)
        if device is None:
            raise KeyError(f"Sensor {sensor_id} is not initialized")
        pull_up = bool(getattr(device, "pull_up", False))
        raw_high = (not bool(device.is_active)) if pull_up else bool(device.is_active)  # type: ignore[attr-defined]
        active_high = self._sensor_active_high[sensor_id]
        return raw_high if active_high else (not raw_high)

    def remove_sensor(self, sensor_id: str) -> None:
        device = self._sensors.get(sensor_id)
        if device is not None:
            device.close()  # type: ignore[attr-defined]
            del self._sensors[sensor_id]
            del self._sensor_active_high[sensor_id]

    def cleanup(self) -> None:
        for relay_id, device in self._relays.items():
            try:
                device.off()  # type: ignore[attr-defined]
                device.close()  # type: ignore[attr-defined]
            except Exception:
                logger.exception("Failed closing relay %d", relay_id)
        for sensor_id in list(self._sensors):
            try:
                self.remove_sensor(sensor_id)
            except Exception:
                logger.exception("Failed closing sensor %s", sensor_id)
        self._relays.clear()
        self._sensors.clear()
        self._sensor_active_high.clear()
