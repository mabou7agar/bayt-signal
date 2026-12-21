from __future__ import annotations

import logging
from typing import Any, Callable, Dict, Set

from fastapi import WebSocket

logger = logging.getLogger(__name__)


class WebSocketManager:
    """Tracks connected Flutter clients and broadcasts real-time hardware/alarm updates."""

    def __init__(self) -> None:
        self._connections: Set[WebSocket] = set()

    @property
    def active_count(self) -> int:
        return len(self._connections)

    async def connect(self, websocket: WebSocket, *, guard: Callable[[], bool] | None = None) -> bool:
        await websocket.accept()
        if guard is not None and not guard():
            await websocket.close(code=1008)
            return False
        self._connections.add(websocket)
        logger.info("WebSocket connected (active=%d)", len(self._connections))
        return True

    def disconnect(self, websocket: WebSocket) -> None:
        self._connections.discard(websocket)
        logger.info("WebSocket disconnected (active=%d)", len(self._connections))

    async def close_matching(self, predicate: Callable[[WebSocket], bool]) -> None:
        matching = [ws for ws in self._connections if predicate(ws)]
        self._connections.difference_update(matching)
        for ws in matching:
            try:
                await ws.close(code=1008)
            except (RuntimeError, OSError):
                logger.debug("WebSocket already closed")

    async def broadcast(self, event_type: str, payload: Dict[str, Any]) -> None:
        if not self._connections:
            return
        message = {"type": event_type, "data": payload}
        stale: list[WebSocket] = []
        for ws in list(self._connections):
            try:
                await ws.send_json(message)
            except Exception:
                stale.append(ws)
        for ws in stale:
            self.disconnect(ws)
