"""Tells the open apps at once that there is something to fetch.

An app keeps one request to /api/wait open. It is answered when another device has sent a change, or after WAIT seconds,
and the app asks again. The server runs as one process, so the list of waiting devices is kept in memory.
"""

from __future__ import annotations

import asyncio

WAIT = 25  # shorter than the time after which phone networks and proxies drop a silent connection
MAX_WAITING = 100  # per user


class Hub:
    def __init__(self) -> None:
        self._waiting: dict[int, set[asyncio.Event]] = {}
        self._loop: asyncio.AbstractEventLoop | None = None

    def start(self) -> None:
        self._loop = asyncio.get_running_loop()

    def join(self, user_id: int) -> asyncio.Event | None:
        """Call before looking for changes, so that none slips in between."""
        events = self._waiting.setdefault(user_id, set())
        if len(events) >= MAX_WAITING:
            return None
        event = asyncio.Event()
        events.add(event)
        return event

    def leave(self, user_id: int, event: asyncio.Event) -> None:
        events = self._waiting.get(user_id, set())
        events.discard(event)
        if not events:
            self._waiting.pop(user_id, None)

    def notify(self, user_id: int) -> None:
        """May be called from any thread."""
        if self._loop and not self._loop.is_closed():
            self._loop.call_soon_threadsafe(lambda: [e.set() for e in self._waiting.get(user_id, ())])


hub = Hub()
