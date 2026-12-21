from __future__ import annotations

from datetime import datetime, timezone
import logging
from typing import Dict, List

from ..database import Database
from ..hardware.base import HardwareDriver
from ..models import RelayCreateRequest, RelayState
from ..pairing_models import DeviceRole, MAX_RELAY_ID

logger = logging.getLogger(__name__)


class RelayPinUnavailable(ValueError):
    pass


class RelayOutputUnavailable(RuntimeError):
    pass


class RelayService:
    """Controls the relay outputs and keeps SQLite and hardware state synchronized."""

    def __init__(
        self,
        hardware: HardwareDriver,
        db: Database,
        default_relays: List[dict],
    ) -> None:
        self._hardware = hardware
        self._db = db
        self._relays: Dict[int, RelayState] = {}

        rows = self._db.ensure_relays(default_relays)
        now = datetime.now(timezone.utc)
        for row in rows:
            relay_id = int(row["id"])
            # Always initialize relays safely OFF on boot to prevent unwanted activation after power loss
            self._hardware.setup_relay(
                relay_id=relay_id,
                pin=int(row["pin"]),
                active_low=bool(row["active_low"]),
                initial_on=False,
            )
            self._db.set_relay_state(relay_id, False)
            self._relays[relay_id] = RelayState(
                id=relay_id,
                name=row["name"],
                pin=int(row["pin"]),
                active_low=bool(row["active_low"]),
                is_alarm_relay=bool(row["is_alarm_relay"]),
                is_on=False,
                updated_at=now,
            )

    def list_relays(self) -> List[RelayState]:
        return [self._relays[i] for i in sorted(self._relays.keys())]

    def add_relay(self, body: RelayCreateRequest, actor_id: str | None) -> RelayState:
        if actor_id is not None:
            self._db.require_paired_role(actor_id, DeviceRole.FULL)
        relay_id = max(self._relays, default=0) + 1
        if relay_id > MAX_RELAY_ID:
            raise RelayPinUnavailable("No additional relay channels are available")
        relay = RelayState(id=relay_id, **body.model_dump(), updated_at=datetime.now(timezone.utc))
        try:
            self._hardware.setup_relay(relay_id, relay.pin, relay.active_low, initial_on=False)
        except Exception as exc:
            self._release_failed_output(relay)
            raise RelayOutputUnavailable("Could not initialize this GPIO output") from exc
        try:
            self._db.add_relay(relay)
        except Exception:
            self._release_failed_output(relay)
            raise
        self._relays[relay.id] = relay
        return relay

    def _release_failed_output(self, relay: RelayState) -> None:
        try:
            self._hardware.remove_relay(relay.id)
        except Exception:
            logger.exception("Could not release BCM %d after failed relay creation", relay.pin)

    def get_relay(self, relay_id: int) -> RelayState:
        relay = self._relays.get(relay_id)
        if relay is None:
            raise KeyError(f"Unknown relay ID: {relay_id}")
        return relay

    def set_relay(self, relay_id: int, is_on: bool, actor: str = "api") -> RelayState:
        relay = self.get_relay(relay_id)
        self._hardware.set_relay(relay_id, is_on)
        relay.is_on = bool(is_on)
        relay.updated_at = datetime.now(timezone.utc)
        self._db.set_relay_state(relay_id, relay.is_on)
        self._db.add_event(
            category="relay",
            action="turned_on" if relay.is_on else "turned_off",
            details=f"Relay {relay.id} ({relay.name}) -> {'ON' if relay.is_on else 'OFF'} by {actor}",
        )
        return relay

    def rename_relay(self, relay_id: int, name: str) -> RelayState:
        relay = self.get_relay(relay_id)
        old_name = relay.name
        relay.name = name.strip()
        relay.updated_at = datetime.now(timezone.utc)
        self._db.rename_relay(relay_id, relay.name)
        self._db.add_event(
            category="relay",
            action="renamed",
            details=f"Relay {relay.id} renamed from '{old_name}' to '{relay.name}'",
        )
        return relay
