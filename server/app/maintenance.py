"""Background upkeep: a daily copy of the database and removal of forgotten devices."""

from __future__ import annotations

import logging
import os
import sqlite3
import threading
from collections.abc import Callable
from datetime import date

from . import auth, db

log = logging.getLogger("uvicorn.error")
DEVICE_TTL_MS = 180 * 24 * 3600 * 1000
RESTORED_MS = 30 * 24 * 3600 * 1000  # the devices have this long to bring back what a restored server lacks


def backups_to_keep() -> int:
    return int(os.environ.get("RUNLEO_BACKUPS") or 7)


def run_once(today: date | None = None) -> None:
    conn = db.connect()
    try:
        conn.execute("DELETE FROM tokens WHERE last_used_at < ?", (auth.now_ms() - DEVICE_TTL_MS,))
        # A device that comes back later than this reads everything from the beginning.
        conn.execute("DELETE FROM history WHERE at < ? AND rev < (SELECT max(rev) FROM history)", (auth.now_ms() - DEVICE_TTL_MS,))
        if conn.execute("DELETE FROM marks WHERE name = 'restored' AND at < ?", (auth.now_ms() - RESTORED_MS,)).rowcount:
            conn.execute("DELETE FROM restored_notes")
        # Rows deleted before version 1.2 still hold their text.
        conn.execute("UPDATE tasks SET title = '', note = '' WHERE deleted AND (title <> '' OR note <> '')")
        conn.execute("UPDATE steps SET title = '' WHERE deleted AND title <> ''")
        keep = backups_to_keep()
        if keep < 1:
            return
        folder = db.DB_PATH.parent / "backups"
        folder.mkdir(exist_ok=True)
        target = folder / f"runleo-{today or date.today()}.db"
        if not target.exists():
            partial = target.with_suffix(".tmp")
            partial.unlink(missing_ok=True)
            copy = sqlite3.connect(partial)
            try:
                db.copy_to(conn, copy)
            finally:
                copy.close()
            partial.rename(target)
        for old in sorted(folder.glob("runleo-*.db"))[:-keep]:
            old.unlink()
    finally:
        conn.close()


def start() -> Callable[[], None]:
    stop = threading.Event()

    def loop() -> None:
        while True:
            try:
                run_once()
            except Exception:
                log.exception("Maintenance failed")
            if stop.wait(3600):
                return

    thread = threading.Thread(target=loop, daemon=True, name="maintenance")
    thread.start()

    def finish() -> None:
        stop.set()
        thread.join(10)

    return finish
