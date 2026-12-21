from __future__ import annotations

import asyncio
import logging
from datetime import datetime, timedelta, timezone
from typing import Awaitable, Callable, Optional

from ..database import Database
from ..models import AlarmMode, AlarmPhase, AlarmState
from .audio_alarm_service import AuxAudioAlarmService
from .fcm_service import FCMService
from .relay_service import RelayService

logger = logging.getLogger(__name__)

StateBroadcaster = Callable[[str], Awaitable[None]]


class AlarmService:
    """
    Flexible Alarm state machine linked to any selected relay (default Relay 4) and 3.5mm AUX audio.

    Supports per-trigger (e.g., per DVR camera or sensor):
      - Target relay selection (Relay 1..4 on its configured BCM pin)
      - Start delay (`delay_seconds`) before energizing the relay
      - Mode:
          * `continuous`: relay stays ON until Snooze, Close/Dismiss, or `stop_after_seconds`
          * `pulse`: relay repeats ON (`on_seconds`) / OFF (`off_seconds`) for `repeat_count` cycles
            (0 = repeat indefinitely until Snooze, Close/Dismiss, or `stop_after_seconds`)
      - Auto-stop after period (`stop_after_seconds`, 0 = continuous until Snooze/Close)
      - Full Snooze (silences relay + AUX, re-triggers with the exact same rule when snooze expires)
        and Close/Dismiss (stops relay + AUX + timers immediately).
    """

    def __init__(
        self,
        relay_service: RelayService,
        fcm_service: FCMService,
        db: Database,
        aux_audio: Optional[AuxAudioAlarmService] = None,
        alarm_relay_id: int = 4,
        default_snooze_minutes: int = 5,
        max_siren_seconds: int = 0,
    ) -> None:
        self._relays = relay_service
        self._fcm = fcm_service
        self._db = db
        self._aux_audio = aux_audio
        self._default_alarm_relay_id = alarm_relay_id
        self._max_siren_seconds = float(max_siren_seconds)
        self._broadcaster: Optional[StateBroadcaster] = None

        self._snooze_task: Optional[asyncio.Task[None]] = None
        self._pattern_task: Optional[asyncio.Task[None]] = None
        self._safety_task: Optional[asyncio.Task[None]] = None
        self._lock = asyncio.Lock()

        self._state = AlarmState(
            phase=AlarmPhase.IDLE,
            alarm_relay_id=alarm_relay_id,
            default_snooze_minutes=default_snooze_minutes,
        )

    def set_broadcaster(self, broadcaster: StateBroadcaster) -> None:
        self._broadcaster = broadcaster

    def get_state(self) -> AlarmState:
        return self._state.model_copy()

    def _cancel_task(self, task: Optional[asyncio.Task[None]]) -> None:
        if task is not None and not task.done():
            task.cancel()

    def _cancel_all_timers(self) -> None:
        self._cancel_task(self._snooze_task)
        self._cancel_task(self._pattern_task)
        self._cancel_task(self._safety_task)
        self._snooze_task = None
        self._pattern_task = None
        self._safety_task = None

    async def shutdown(self) -> None:
        self._cancel_all_timers()
        if self._aux_audio is not None:
            await self._aux_audio.stop()

    async def trigger(
        self,
        source: str,
        message: str,
        relay_id: Optional[int] = None,
        mode: AlarmMode = AlarmMode.CONTINUOUS,
        delay_seconds: float = 0.0,
        on_seconds: float = 5.0,
        off_seconds: float = 3.0,
        repeat_count: int = 0,
        stop_after_seconds: float = 0.0,
        *,
        can_start: Optional[Callable[[], bool]] = None,
    ) -> AlarmState:
        target_relay = relay_id if relay_id is not None else self._default_alarm_relay_id
        # Validate relay exists before mutating state
        self._relays.get_relay(target_relay)

        async with self._lock:
            # A queued GPIO alert may refer to an input removed while waiting.
            if can_start is not None and not can_start():
                return self._state.model_copy()
            prev_relay_id = self._state.alarm_relay_id
            prev_phase = self._state.phase
            self._cancel_all_timers()

            # If switching from another active alarm relay, safely turn the previous one OFF
            if prev_phase == AlarmPhase.TRIGGERED and prev_relay_id != target_relay:
                self._relays.set_relay(prev_relay_id, False, actor=f"alarm_switch:{source}")

            now = datetime.now(timezone.utc)
            self._state.phase = AlarmPhase.TRIGGERED
            self._state.alarm_relay_id = target_relay
            self._state.source = source
            self._state.message = message
            self._state.mode = mode
            self._state.delay_seconds = max(0.0, float(delay_seconds))
            self._state.on_seconds = max(0.05, float(on_seconds))
            self._state.off_seconds = max(0.05, float(off_seconds))
            self._state.repeat_count = max(0, int(repeat_count))
            self._state.stop_after_seconds = max(0.0, float(stop_after_seconds))
            self._state.triggered_at = now
            self._state.snoozed_until = None

            # Effective auto-stop duration: trigger-specific stop_after_seconds takes priority,
            # falling back to global max_siren_seconds safety cap if set.
            effective_stop_after = (
                self._state.stop_after_seconds
                if self._state.stop_after_seconds > 0
                else self._max_siren_seconds
            )

            # Start immediate continuous relay ON synchronously when delay == 0 so callers see relay ON right away
            if self._state.delay_seconds == 0.0 and self._state.mode == AlarmMode.CONTINUOUS:
                self._relays.set_relay(target_relay, True, actor=f"alarm:{source}")
                if self._aux_audio is not None:
                    await self._aux_audio.start_alarm_loop()
            elif self._state.delay_seconds == 0.0 and self._state.mode == AlarmMode.PULSE:
                # Start first pulse ON immediately, then let background pattern task handle OFF/repeats
                self._relays.set_relay(target_relay, True, actor=f"alarm_pulse:{source}")
                if self._aux_audio is not None:
                    await self._aux_audio.start_alarm_loop()
                self._pattern_task = asyncio.create_task(
                    self._run_pulse_pattern(
                        relay_id=target_relay,
                        source=source,
                        on_seconds=self._state.on_seconds,
                        off_seconds=self._state.off_seconds,
                        repeat_count=self._state.repeat_count,
                        first_on_already_started=True,
                    )
                )
            else:
                # Delayed trigger: keep relay OFF during grace delay, then energize continuous or pulse
                self._relays.set_relay(target_relay, False, actor=f"alarm_delay:{source}")
                self._pattern_task = asyncio.create_task(
                    self._run_delayed_alarm(
                        relay_id=target_relay,
                        source=source,
                        mode=self._state.mode,
                        delay_seconds=self._state.delay_seconds,
                        on_seconds=self._state.on_seconds,
                        off_seconds=self._state.off_seconds,
                        repeat_count=self._state.repeat_count,
                    )
                )

            if effective_stop_after > 0:
                total_timeout = self._state.delay_seconds + effective_stop_after
                self._safety_task = asyncio.create_task(
                    self._auto_stop_timer(total_timeout)
                )

            pattern_desc = (
                f"pulse({self._state.on_seconds}s ON/{self._state.off_seconds}s OFF x "
                f"{self._state.repeat_count or '∞'})"
                if self._state.mode == AlarmMode.PULSE
                else "continuous"
            )
            self._db.add_event(
                category="alarm",
                action="triggered",
                details=(
                    f"Alarm triggered by {source} on Relay {target_relay} "
                    f"[{pattern_desc}, delay={self._state.delay_seconds}s, "
                    f"auto_stop={effective_stop_after or 'manual'}s]: {message}"
                ),
            )
            snapshot_state = self._state.model_copy()

        if self._broadcaster is not None:
            await self._broadcaster("alarm_triggered")

        await self._fcm.send_alarm_triggered(
            title=f"ALARM — RELAY {target_relay}",
            body=message,
            source=source,
            alarm_relay_id=target_relay,
            default_snooze_minutes=self._state.default_snooze_minutes,
        )
        return snapshot_state

    async def snooze(
        self,
        minutes: Optional[int] = None,
        actor: str = "mobile_app",
        _override_seconds: Optional[float] = None,
    ) -> AlarmState:
        async with self._lock:
            if self._state.phase == AlarmPhase.IDLE:
                return self._state.model_copy()

            self._cancel_all_timers()

            snooze_min = minutes or self._state.default_snooze_minutes
            delay_seconds = (
                _override_seconds if _override_seconds is not None else float(snooze_min * 60)
            )
            snooze_until = datetime.now(timezone.utc) + timedelta(seconds=delay_seconds)

            self._state.phase = AlarmPhase.SNOOZED
            self._state.snoozed_until = snooze_until
            self._state.snooze_count += 1

            # Silence active alarm relay and 3.5mm AUX speaker during snooze window
            self._relays.set_relay(self._state.alarm_relay_id, False, actor=f"snooze:{actor}")
            if self._aux_audio is not None:
                await self._aux_audio.stop()
            self._db.add_event(
                category="alarm",
                action="snoozed",
                details=(
                    f"Alarm on Relay {self._state.alarm_relay_id} snoozed for {snooze_min} min "
                    f"by {actor} (count={self._state.snooze_count})"
                ),
            )

            saved_rule = self._state.model_copy()
            self._snooze_task = asyncio.create_task(
                self._snooze_retrigger_timer(delay_seconds, saved_rule)
            )
            snapshot_state = self._state.model_copy()

        if self._broadcaster is not None:
            await self._broadcaster("alarm_snoozed")

        await self._fcm.send_alarm_sync(
            event="alarm_snoozed",
            message=f"Alarm snoozed for {snooze_min} min by {actor}",
            snoozed_until=snapshot_state.snoozed_until.isoformat()
            if snapshot_state.snoozed_until
            else None,
        )
        return snapshot_state

    async def dismiss(self, actor: str = "mobile_app") -> AlarmState:
        async with self._lock:
            current_task = asyncio.current_task()
            for task in (self._snooze_task, self._pattern_task, self._safety_task):
                if task is not None and task is not current_task and not task.done():
                    task.cancel()
            self._snooze_task = None
            self._pattern_task = None
            self._safety_task = None

            was_active = self._state.phase != AlarmPhase.IDLE
            active_relay_id = self._state.alarm_relay_id

            self._state.phase = AlarmPhase.IDLE
            self._state.alarm_relay_id = self._default_alarm_relay_id
            self._state.source = None
            self._state.message = None
            self._state.mode = AlarmMode.CONTINUOUS
            self._state.delay_seconds = 0.0
            self._state.repeat_count = 0
            self._state.stop_after_seconds = 0.0
            self._state.triggered_at = None
            self._state.snoozed_until = None
            self._state.snooze_count = 0

            # Always ensure active alarm relay and 3.5mm AUX speaker are OFF
            self._relays.set_relay(active_relay_id, False, actor=f"dismiss:{actor}")
            if self._aux_audio is not None:
                await self._aux_audio.stop()
            if was_active:
                self._db.add_event(
                    category="alarm",
                    action="dismissed",
                    details=f"Alarm on Relay {active_relay_id} closed/dismissed by {actor}",
                )
            snapshot_state = self._state.model_copy()

        if self._broadcaster is not None:
            await self._broadcaster("alarm_dismissed")

        if was_active:
            await self._fcm.send_alarm_sync(
                event="alarm_dismissed",
                message=f"Alarm closed by {actor}",
            )
        return snapshot_state

    async def _run_delayed_alarm(
        self,
        relay_id: int,
        source: str,
        mode: AlarmMode,
        delay_seconds: float,
        on_seconds: float,
        off_seconds: float,
        repeat_count: int,
    ) -> None:
        try:
            await asyncio.sleep(delay_seconds)
            if self._state.phase != AlarmPhase.TRIGGERED:
                return
            self._relays.set_relay(relay_id, True, actor=f"alarm_after_delay:{source}")
            if self._aux_audio is not None:
                await self._aux_audio.start_alarm_loop()
            if self._broadcaster is not None:
                await self._broadcaster("relay_updated")

            if mode == AlarmMode.PULSE:
                await self._run_pulse_pattern(
                    relay_id=relay_id,
                    source=source,
                    on_seconds=on_seconds,
                    off_seconds=off_seconds,
                    repeat_count=repeat_count,
                    first_on_already_started=True,
                )
        except asyncio.CancelledError:
            return

    async def _run_pulse_pattern(
        self,
        relay_id: int,
        source: str,
        on_seconds: float,
        off_seconds: float,
        repeat_count: int,
        first_on_already_started: bool = False,
    ) -> None:
        try:
            cycle = 0
            while repeat_count == 0 or cycle < repeat_count:
                if self._state.phase != AlarmPhase.TRIGGERED:
                    return
                if not (cycle == 0 and first_on_already_started):
                    self._relays.set_relay(relay_id, True, actor=f"alarm_pulse:{source}")
                    if self._broadcaster is not None:
                        await self._broadcaster("relay_updated")

                await asyncio.sleep(on_seconds)
                if self._state.phase != AlarmPhase.TRIGGERED:
                    return

                self._relays.set_relay(relay_id, False, actor=f"alarm_pulse_pause:{source}")
                if self._broadcaster is not None:
                    await self._broadcaster("relay_updated")

                cycle += 1
                if repeat_count != 0 and cycle >= repeat_count:
                    break
                await asyncio.sleep(off_seconds)

            # All finite repeats completed -> cleanly close alarm
            if repeat_count > 0 and self._state.phase == AlarmPhase.TRIGGERED:
                await self.dismiss(actor="pattern_complete")
        except asyncio.CancelledError:
            return

    async def _snooze_retrigger_timer(self, delay_seconds: float, saved_rule: AlarmState) -> None:
        try:
            await asyncio.sleep(delay_seconds)
            logger.info("Snooze expired; re-triggering alarm on Relay %d", saved_rule.alarm_relay_id)
            prev_source = saved_rule.source or "alarm"
            prev_msg = saved_rule.message or "Alarm active"
            await self.trigger(
                source=f"{prev_source} (snooze ended)",
                message=f"Snooze ended: {prev_msg}",
                relay_id=saved_rule.alarm_relay_id,
                mode=saved_rule.mode,
                delay_seconds=0.0,  # Re-trigger immediately after snooze ends
                on_seconds=saved_rule.on_seconds,
                off_seconds=saved_rule.off_seconds,
                repeat_count=saved_rule.repeat_count,
                stop_after_seconds=saved_rule.stop_after_seconds,
            )
        except asyncio.CancelledError:
            return

    async def _auto_stop_timer(self, delay_seconds: float) -> None:
        try:
            await asyncio.sleep(delay_seconds)
            if self._state.phase == AlarmPhase.TRIGGERED:
                logger.info("Auto-stop duration (%.1fs) reached; stopping alarm", delay_seconds)
                await self.dismiss(actor="auto_stop_timeout")
        except asyncio.CancelledError:
            return
