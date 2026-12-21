from __future__ import annotations

from abc import ABC, abstractmethod
from typing import Callable, Optional

SensorCallback = Callable[[str, bool], None]


class HardwareDriver(ABC):
    """Abstract interface for controlling relays and reading digital GPIO sensors."""

    driver_name: str = "abstract"

    @abstractmethod
    def setup_relay(self, relay_id: int, pin: int, active_low: bool, initial_on: bool = False) -> None:
        """Configure a GPIO output pin for a relay channel."""

    @abstractmethod
    def set_relay(self, relay_id: int, is_on: bool) -> None:
        """Turn a relay channel ON or OFF."""

    @abstractmethod
    def get_relay(self, relay_id: int) -> bool:
        """Return current logical ON/OFF state of a relay."""

    def remove_relay(self, relay_id: int) -> None:
        """Release a relay initialized during an unsuccessful configuration attempt."""
        raise NotImplementedError("This GPIO driver cannot release an individual relay")

    @abstractmethod
    def setup_sensor(
        self,
        sensor_id: str,
        pin: int,
        pull_up: bool,
        active_high: bool,
        debounce_ms: int,
        on_change: SensorCallback,
    ) -> None:
        """Configure a digital GPIO input pin for a sensor with edge callback."""

    @abstractmethod
    def read_sensor(self, sensor_id: str) -> bool:
        """Return current logical triggered state of a sensor."""

    @abstractmethod
    def remove_sensor(self, sensor_id: str) -> None:
        """Release a sensor input and stop delivering its GPIO callbacks."""

    def simulate_sensor(self, sensor_id: str, triggered: bool) -> bool:
        """Optional hook to simulate a sensor state change (for testing/mock mode)."""
        raise NotImplementedError("Sensor simulation is only available in mock hardware mode")

    @abstractmethod
    def cleanup(self) -> None:
        """Safely turn off outputs and release GPIO resources."""


def detect_raspberry_pi() -> bool:
    """Return True if running on a Raspberry Pi board."""
    for path in ("/proc/device-tree/model", "/sys/firmware/devicetree/base/model"):
        try:
            with open(path, "r", encoding="utf-8", errors="ignore") as f:
                if "raspberry pi" in f.read().lower():
                    return True
        except OSError:
            continue
    return False


def create_hardware_driver(mode: str = "auto") -> HardwareDriver:
    normalized = mode.strip().lower()
    if normalized == "mock":
        from .mock_gpio import MockHardwareDriver

        return MockHardwareDriver()

    if normalized in ("gpio", "auto"):
        if normalized == "gpio" or detect_raspberry_pi():
            try:
                from .gpio_pi import RaspberryPiHardwareDriver

                return RaspberryPiHardwareDriver()
            except Exception as exc:
                if normalized == "gpio":
                    raise RuntimeError(
                        f"HARDWARE_MODE=gpio requested, but Pi GPIO initialization failed: {exc}"
                    ) from exc

    from .mock_gpio import MockHardwareDriver

    return MockHardwareDriver()
