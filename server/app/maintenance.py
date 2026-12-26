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
MAX_HEADS = 50_000  # per user; a device that has missed more changes than this reads everything again
RESTORED_MS = 30 * 24 * 3600 * 1000  # the devices have this long to bring back what a restored server lacks


def backups_to_keep() -> int:
    return int(os.environ.get("RUNLEO_BACKUPS") or 7)


def run_once(today: date | None = None) -> None:
    conn = db.connect()
    try:
        conn.execute("DELETE FROM tokens WHERE last_used_at < ?", (auth.now_ms() - DEVICE_TTL_MS,))
        # A device that comes back later than this reads everything from the beginning.
        conn.execute("DELETE FROM heads WHERE at < ? AND rev < (SELECT rev FROM users WHERE id = user_id)", (auth.now_ms() - DEVICE_TTL_MS,))
        for user, count in conn.execute("SELECT user_id, count(*) FROM heads GROUP BY user_id HAVING count(*) > ?", (MAX_HEADS,)).fetchall():
            conn.execute("DELETE FROM heads WHERE user_id = ? AND rev IN (SELECT rev FROM heads WHERE user_id = ? ORDER BY rev LIMIT ?)",
                         (user, user, count - MAX_HEADS))
        if conn.execute("DELETE FROM marks WHERE name = 'restored' AND at < ?", (auth.now_ms() - RESTORED_MS,)).rowcount:
            conn.execute("UPDATE users SET copy = NULL")
        if old := db.plain_rows(conn):
            log.warning("%d rows from before version 1.3 are not encrypted. The apps do not need them once every user has opened "
                        "the new version; delete them with: python -m app.manage drop-plain", old)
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
