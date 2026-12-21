from __future__ import annotations

import os
import sqlite3
import threading
from datetime import datetime, timezone
from typing import Dict, List, Optional

from .models import EventLogEntry, RelayState, SensorState
from .pairing_models import DeviceAccess, DeviceRole, PairedDevice, PairingGrant


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()

class PairedRoleRequired(PermissionError):
    pass


class Database:
    """Lightweight thread-safe SQLite store for Raspberry Pi 2 persistence."""

    def __init__(self, db_path: str) -> None:
        self.db_path = db_path
        if db_path != ":memory:":
            parent = os.path.dirname(os.path.abspath(db_path))
            os.makedirs(parent, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def _init_schema(self) -> None:
        with self._lock:
            self._conn.executescript(
                """
                PRAGMA journal_mode=WAL;
                CREATE TABLE IF NOT EXISTS relays (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    pin INTEGER NOT NULL,
                    active_low INTEGER NOT NULL,
                    is_alarm_relay INTEGER NOT NULL,
                    is_on INTEGER NOT NULL DEFAULT 0,
                    updated_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS sensors (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    sensor_type TEXT NOT NULL,
                    pin INTEGER NOT NULL,
                    pull_up INTEGER NOT NULL,
                    active_high INTEGER NOT NULL,
                    armed INTEGER NOT NULL DEFAULT 0,
                    triggers_alarm INTEGER NOT NULL DEFAULT 1,
                    debounce_ms INTEGER NOT NULL DEFAULT 300,
                    last_triggered_at TEXT
                );

                CREATE TABLE IF NOT EXISTS device_tokens (
                    token TEXT PRIMARY KEY,
                    platform TEXT NOT NULL,
                    device_name TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    pairing_digest TEXT
                );

                CREATE TABLE IF NOT EXISTS paired_devices (
                    token_digest TEXT PRIMARY KEY,
                    created_at TEXT NOT NULL,
                    public_id TEXT,
                    label TEXT NOT NULL DEFAULT '',
                    access_json TEXT NOT NULL DEFAULT '{"role":"full"}'
                );

                CREATE TABLE IF NOT EXISTS events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    category TEXT NOT NULL,
                    action TEXT NOT NULL,
                    details TEXT NOT NULL,
                    created_at TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS app_settings (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                """
            )
            if not any(row["name"] == "pairing_digest" for row in self._conn.execute("PRAGMA table_info(device_tokens)")):
                self._conn.execute("ALTER TABLE device_tokens ADD COLUMN pairing_digest TEXT")
            columns = {row["name"] for row in self._conn.execute("PRAGMA table_info(paired_devices)")}
            if "public_id" not in columns:
                self._conn.execute("ALTER TABLE paired_devices ADD COLUMN public_id TEXT")
            if "label" not in columns:
                self._conn.execute("ALTER TABLE paired_devices ADD COLUMN label TEXT NOT NULL DEFAULT ''")
            if "access_json" not in columns:
                self._conn.execute(
                    """ALTER TABLE paired_devices ADD COLUMN access_json TEXT NOT NULL DEFAULT '{"role":"full"}'"""
                )
            self._conn.execute("UPDATE paired_devices SET public_id = lower(hex(randomblob(16))) WHERE public_id IS NULL")
            self._conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS paired_devices_public_id ON paired_devices(public_id)")
            self._conn.commit()

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    # --- Relays ---
    def ensure_relays(self, defaults: List[dict]) -> List[dict]:
        now = utc_now_iso()
        with self._lock, self._conn:
            for item in defaults:
                existing = self._conn.execute(
                    "SELECT id FROM relays WHERE id = ?", (item["id"],)
                ).fetchone()
                if existing is None:
                    self._conn.execute(
                        """
                        INSERT INTO relays (id, name, pin, active_low, is_alarm_relay, is_on, updated_at)
                        VALUES (?, ?, ?, ?, ?, 0, ?)
                        """,
                        (
                            item["id"],
                            item["name"],
                            item["pin"],
                            int(item["active_low"]),
                            int(item["is_alarm_relay"]),
                            now,
                        ),
                    )
                else:
                    # Keep saved name and state, update pin/active_low/is_alarm_relay from config
                    self._conn.execute(
                        """
                        UPDATE relays
                        SET pin = ?, active_low = ?, is_alarm_relay = ?
                        WHERE id = ?
                        """,
                        (
                            item["pin"],
                            int(item["active_low"]),
                            int(item["is_alarm_relay"]),
                            item["id"],
                        ),
                    )
            rows = self._conn.execute("SELECT * FROM relays ORDER BY id ASC").fetchall()
            relay_pins = {row["pin"] for row in rows}
            if len(relay_pins) != len(rows):
                raise ValueError("Relay GPIO assignments contain duplicate pins")
            sensor_pins = {row[0] for row in self._conn.execute("SELECT pin FROM sensors")}
            if relay_pins & sensor_pins:
                raise ValueError("A GPIO pin is assigned to both a relay and a sensor")
            return [dict(r) for r in rows]

    def add_relay(self, relay: RelayState) -> None:
        with self._lock, self._conn:
            self._conn.execute(
                """INSERT INTO relays (id, name, pin, active_low, is_alarm_relay, is_on, updated_at)
                   VALUES (?, ?, ?, ?, 0, 0, ?)""",
                (relay.id, relay.name, relay.pin, int(relay.active_low), relay.updated_at.isoformat()),
            )
            self._insert_event("relay", "added", relay.name)

    def has_relay(self, relay_id: int) -> bool:
        with self._lock:
            return self._conn.execute("SELECT 1 FROM relays WHERE id = ?", (relay_id,)).fetchone() is not None

    def set_relay_state(self, relay_id: int, is_on: bool) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE relays SET is_on = ?, updated_at = ? WHERE id = ?",
                (int(is_on), utc_now_iso(), relay_id),
            )
            self._conn.commit()

    def rename_relay(self, relay_id: int, name: str) -> None:
        with self._lock:
            self._conn.execute(
                "UPDATE relays SET name = ?, updated_at = ? WHERE id = ?",
                (name, utc_now_iso(), relay_id),
            )
            self._conn.commit()

    # --- Sensors ---
    def ensure_sensors(self, defaults: List[dict]) -> List[dict]:
        with self._lock, self._conn:
            if self.get_setting("sensor_defaults_seeded") is None:
                for item in defaults:
                    self._insert_sensor(SensorState(**item), ignore_existing=True)
                self._conn.execute(
                    "INSERT INTO app_settings (key, value, updated_at) VALUES (?, ?, ?)",
                    ("sensor_defaults_seeded", "1", utc_now_iso()),
                )
            rows = self._conn.execute("SELECT * FROM sensors ORDER BY pin ASC").fetchall()
            return [dict(r) for r in rows]

    def _insert_sensor(self, sensor: SensorState, *, ignore_existing: bool = False) -> None:
        conflict = "ON CONFLICT(id) DO NOTHING" if ignore_existing else ""
        self._conn.execute(
            f"""
            INSERT INTO sensors (
                id, name, sensor_type, pin, pull_up, active_high,
                armed, triggers_alarm, debounce_ms, last_triggered_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL) {conflict}
            """,
            (
                sensor.id, sensor.name, sensor.sensor_type, sensor.pin,
                int(sensor.pull_up), int(sensor.active_high), int(sensor.armed),
                int(sensor.triggers_alarm), sensor.debounce_ms,
            ),
        )

    def add_sensor(self, sensor: SensorState) -> None:
        with self._lock, self._conn:
            self._insert_sensor(sensor)
            self._insert_event("sensor", "added", sensor.name)

    def remove_sensor(self, sensor: SensorState) -> None:
        with self._lock, self._conn:
            self._conn.execute("DELETE FROM sensors WHERE id = ?", (sensor.id,))
            self._insert_event("sensor", "removed", sensor.name)

    def update_sensor(
        self,
        sensor_id: str,
        name: Optional[str] = None,
        armed: Optional[bool] = None,
        triggers_alarm: Optional[bool] = None,
        last_triggered_at: Optional[str] = None,
    ) -> None:
        updates: List[str] = []
        values: List[object] = []
        if name is not None:
            updates.append("name = ?")
            values.append(name)
        if armed is not None:
            updates.append("armed = ?")
            values.append(int(armed))
        if triggers_alarm is not None:
            updates.append("triggers_alarm = ?")
            values.append(int(triggers_alarm))
        if last_triggered_at is not None:
            updates.append("last_triggered_at = ?")
            values.append(last_triggered_at)
        if not updates:
            return
        values.append(sensor_id)
        with self._lock:
            self._conn.execute(
                f"UPDATE sensors SET {', '.join(updates)} WHERE id = ?",
                tuple(values),
            )
            self._conn.commit()

    # --- Device Tokens (FCM) ---
    def upsert_device_token(
        self, token: str, platform: str, device_name: str, pairing_digest: Optional[str] = None,
    ) -> bool:
        with self._lock, self._conn:
            if pairing_digest is not None and not self.has_paired_device(pairing_digest):
                return False
            self._conn.execute(
                """
                INSERT INTO device_tokens (token, platform, device_name, updated_at, pairing_digest)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(token) DO UPDATE SET
                    platform = excluded.platform,
                    device_name = excluded.device_name,
                    updated_at = excluded.updated_at,
                    pairing_digest = excluded.pairing_digest
                """,
                (token, platform, device_name, utc_now_iso(), pairing_digest),
            )
            return True

    def remove_device_token(self, token: str) -> None:
        with self._lock:
            self._conn.execute("DELETE FROM device_tokens WHERE token = ?", (token,))
            self._conn.commit()

    def list_device_tokens(self) -> List[Dict[str, str]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT token, platform, device_name FROM device_tokens"
            ).fetchall()
            return [dict(r) for r in rows]

    def add_paired_device(
        self, token_digest: str, public_id: str, grant: PairingGrant, *,
        actor: tuple[str, DeviceRole] | None = None,
    ) -> None:
        with self._lock, self._conn:
            self._check_paired_actor(actor)
            self._conn.execute(
                """INSERT INTO paired_devices (token_digest, created_at, public_id, label, access_json)
                   VALUES (?, ?, ?, ?, ?)""",
                (token_digest, utc_now_iso(), public_id, grant.label, grant.access.model_dump_json()),
            )

    @staticmethod
    def _paired_device(row: sqlite3.Row) -> PairedDevice:
        return PairedDevice(
            id=row["public_id"], created_at=row["created_at"], label=row["label"],
            access=DeviceAccess.model_validate_json(row["access_json"]),
            registered_name=row["registered_name"] if "registered_name" in row.keys() else None,
        )

    def paired_device_for_token(self, token_digest: str) -> PairedDevice | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM paired_devices WHERE token_digest = ?", (token_digest,)
            ).fetchone()
        return None if row is None else self._paired_device(row)

    def list_paired_devices(self) -> list[PairedDevice]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT p.*, (
                    SELECT d.device_name FROM device_tokens d WHERE d.pairing_digest = p.token_digest
                    ORDER BY d.updated_at DESC LIMIT 1
                ) AS registered_name
                FROM paired_devices p ORDER BY p.created_at DESC
                """
            ).fetchall()
        return [self._paired_device(row) for row in rows]

    def _check_paired_actor(self, actor: tuple[str, DeviceRole] | None) -> None:
        if actor is None:
            return
        actor_id, expected_role = actor
        row = self._conn.execute(
            "SELECT access_json FROM paired_devices WHERE public_id = ?", (actor_id,)
        ).fetchone()
        if row is None or DeviceAccess.model_validate_json(row["access_json"]).role != expected_role:
            raise PairedRoleRequired("This action requires Full access")

    def require_paired_role(self, public_id: str, role: DeviceRole) -> None:
        with self._lock:
            self._check_paired_actor((public_id, role))

    def update_paired_device(
        self, public_id: str, grant: PairingGrant, *, actor: tuple[str, DeviceRole] | None = None,
    ) -> PairedDevice | None:
        with self._lock, self._conn:
            self._check_paired_actor(actor)
            self._conn.execute(
                "UPDATE paired_devices SET label = ?, access_json = ? WHERE public_id = ?",
                (grant.label, grant.access.model_dump_json(), public_id),
            )
            row = self._conn.execute("SELECT * FROM paired_devices WHERE public_id = ?", (public_id,)).fetchone()
        return None if row is None else self._paired_device(row)

    def revoke_paired_device(self, public_id: str, *, actor: tuple[str, DeviceRole] | None = None) -> bool:
        with self._lock, self._conn:
            self._check_paired_actor(actor)
            self._conn.execute(
                """DELETE FROM device_tokens WHERE pairing_digest IN
                   (SELECT token_digest FROM paired_devices WHERE public_id = ?)""",
                (public_id,),
            )
            return self._conn.execute("DELETE FROM paired_devices WHERE public_id = ?", (public_id,)).rowcount == 1

    def has_paired_device(self, token_digest: str) -> bool:
        with self._lock:
            return self._conn.execute(
                "SELECT 1 FROM paired_devices WHERE token_digest = ?", (token_digest,)
            ).fetchone() is not None

    def revoke_paired_devices(self) -> None:
        with self._lock, self._conn:
            self._conn.execute("DELETE FROM device_tokens WHERE pairing_digest IS NOT NULL")
            self._conn.execute("DELETE FROM paired_devices")

    # --- Events ---
    def add_event(self, category: str, action: str, details: str) -> EventLogEntry:
        with self._lock, self._conn:
            return self._insert_event(category, action, details)

    def _insert_event(self, category: str, action: str, details: str) -> EventLogEntry:
        now = utc_now_iso()
        cur = self._conn.execute(
            "INSERT INTO events (category, action, details, created_at) VALUES (?, ?, ?, ?)",
            (category, action, details, now),
        )
        # Retain last 500 events to protect SD card longevity on Pi 2
        self._conn.execute("DELETE FROM events WHERE id NOT IN (SELECT id FROM events ORDER BY id DESC LIMIT 500)")
        return EventLogEntry(
            id=int(cur.lastrowid),
            category=category,
            action=action,
            details=details,
            created_at=datetime.fromisoformat(now),
        )

    def list_events(self, limit: int = 50) -> List[EventLogEntry]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT id, category, action, details, created_at FROM events ORDER BY id DESC LIMIT ?",
                (limit,),
            ).fetchall()
            return [
                EventLogEntry(
                    id=r["id"],
                    category=r["category"],
                    action=r["action"],
                    details=r["details"],
                    created_at=datetime.fromisoformat(r["created_at"]),
                )
                for r in rows
            ]

    # --- Key/Value App Settings (First-Time Setup state, etc.) ---
    def get_setting(self, key: str, default: Optional[str] = None) -> Optional[str]:
        with self._lock:
            row = self._conn.execute(
                "SELECT value FROM app_settings WHERE key = ?", (key,)
            ).fetchone()
            return row["value"] if row is not None else default

    def set_setting(self, key: str, value: str) -> None:
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO app_settings (key, value, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET
                    value = excluded.value,
                    updated_at = excluded.updated_at
                """,
                (key, value, utc_now_iso()),
            )
            self._conn.commit()
