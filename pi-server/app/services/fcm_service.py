from __future__ import annotations

import asyncio
import logging
import os
from typing import Dict, Optional

from ..database import Database

logger = logging.getLogger(__name__)


class FCMService:
    """Sends high-priority alarm alerts and sync notifications via Firebase Cloud Messaging."""

    def __init__(self, db: Database, credentials_path: str = "") -> None:
        self._db = db
        self._enabled = False
        self._messaging = None
        self._init_firebase(credentials_path)

    @property
    def enabled(self) -> bool:
        return self._enabled

    def _init_firebase(self, credentials_path: str) -> None:
        if not credentials_path:
            logger.info("FIREBASE_CREDENTIALS_PATH not set; FCM push notifications disabled (WebSocket still active)")
            return
        if not os.path.exists(credentials_path):
            logger.warning("Firebase credentials file not found at %s; FCM disabled", credentials_path)
            return
        try:
            import firebase_admin
            from firebase_admin import credentials, messaging

            if not firebase_admin._apps:
                cred = credentials.Certificate(credentials_path)
                firebase_admin.initialize_app(cred)
            self._messaging = messaging
            self._enabled = True
            logger.info("Firebase Admin SDK initialized successfully")
        except Exception:
            logger.exception("Failed to initialize Firebase Admin SDK; FCM disabled")

    async def send_alarm_triggered(
        self,
        title: str,
        body: str,
        source: str,
        alarm_relay_id: int,
        default_snooze_minutes: int,
    ) -> int:
        """Send high-priority wake-up alarm notification to all registered devices."""
        data = {
            "event": "alarm_triggered",
            "title": title,
            "body": body,
            "source": source,
            "alarm_relay_id": str(alarm_relay_id),
            "default_snooze_minutes": str(default_snooze_minutes),
        }
        return await self._send_to_all(
            data=data,
            ios_alert_title=title,
            ios_alert_body=body,
            ios_category="ALARM_CATEGORY",
            high_priority=True,
        )

    async def send_alarm_sync(self, event: str, message: str, snoozed_until: Optional[str] = None) -> int:
        """Notify all devices that alarm was snoozed or dismissed so phones stop ringing immediately."""
        data = {
            "event": event,  # alarm_snoozed | alarm_dismissed
            "message": message,
            "snoozed_until": snoozed_until or "",
        }
        return await self._send_to_all(
            data=data,
            ios_alert_title=None,
            ios_alert_body=None,
            ios_category=None,
            high_priority=True,
        )

    async def _send_to_all(
        self,
        data: Dict[str, str],
        ios_alert_title: Optional[str],
        ios_alert_body: Optional[str],
        ios_category: Optional[str],
        high_priority: bool,
    ) -> int:
        devices = self._db.list_device_tokens()
        if not devices:
            return 0
        if not self._enabled or self._messaging is None:
            logger.info("[FCM DRY-RUN] Would push %s to %d device(s)", data.get("event"), len(devices))
            return 0

        # Run blocking Firebase Admin HTTP calls in worker thread so event loop stays responsive
        return await asyncio.to_thread(
            self._send_sync_batch,
            devices,
            data,
            ios_alert_title,
            ios_alert_body,
            ios_category,
            high_priority,
        )

    def _send_sync_batch(
        self,
        devices: list[Dict[str, str]],
        data: Dict[str, str],
        ios_alert_title: Optional[str],
        ios_alert_body: Optional[str],
        ios_category: Optional[str],
        high_priority: bool,
    ) -> int:
        messaging = self._messaging
        assert messaging is not None
        sent_count = 0

        for device in devices:
            token = device["token"]
            platform = device["platform"]
            try:
                android_config = messaging.AndroidConfig(
                    priority="high" if high_priority else "normal",
                    ttl=300,
                )

                # On Android, we send a data-only high-priority message so Flutter's background
                # handler renders the local alarm notification with Snooze/Close action buttons
                # and full-screen intent without duplicate system notifications.
                # On iOS, APNs requires an `aps.alert` payload to wake the lock screen visibly.
                apns_config = None
                if platform == "ios":
                    if ios_alert_title and ios_alert_body:
                        apns_config = messaging.APNSConfig(
                            headers={"apns-priority": "10", "apns-push-type": "alert"},
                            payload=messaging.APNSPayload(
                                aps=messaging.Aps(
                                    alert=messaging.ApsAlert(
                                        title=ios_alert_title,
                                        body=ios_alert_body,
                                    ),
                                    sound="default",
                                    category=ios_category,
                                    content_available=True,
                                    custom_data={"interruption-level": "time-sensitive"},
                                )
                            ),
                        )
                    else:
                        apns_config = messaging.APNSConfig(
                            headers={"apns-priority": "5", "apns-push-type": "background"},
                            payload=messaging.APNSPayload(
                                aps=messaging.Aps(content_available=True)
                            ),
                        )

                msg = messaging.Message(
                    token=token,
                    data=data,
                    android=android_config,
                    apns=apns_config,
                )
                messaging.send(msg)
                sent_count += 1
            except Exception as exc:
                err_name = type(exc).__name__
                logger.warning("FCM send failed for token %s... (%s): %s", token[:12], err_name, exc)
                if "Unregistered" in err_name or "NotFound" in err_name:
                    self._db.remove_device_token(token)
        return sent_count
