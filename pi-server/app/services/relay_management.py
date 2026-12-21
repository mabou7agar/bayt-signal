from ..hardware.sensors import SensorManager
from ..models import RelayCreateRequest, RelayManagementOptions, RelayState
from .relay_service import RelayPinUnavailable, RelayService


class RelayManagement:
    def __init__(self, relays: RelayService, sensors: SensorManager, output_pins: set[int]) -> None:
        self._relays = relays
        self._sensors = sensors
        self._output_pins = output_pins

    def options(self) -> RelayManagementOptions:
        used = {relay.pin for relay in self._relays.list_relays()} | self._sensors.claimed_pins
        return RelayManagementOptions(
            enabled=bool(self._output_pins),
            available_pins=sorted(self._output_pins - used),
        )

    def add(self, body: RelayCreateRequest, actor_id: str | None) -> RelayState:
        if body.pin not in self.options().available_pins:
            raise RelayPinUnavailable("BCM pin is reserved or already in use")
        relay = self._relays.add_relay(body, actor_id)
        self._sensors.reserve_relay_pin(relay.pin)
        return relay
