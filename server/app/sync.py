"""Sync: keep the encrypted rows of a user and hand out what has changed.

The server cannot read the rows and knows nothing about lists or tasks: it has names and data that only the devices of the
user can open. Joining the changes of two devices is therefore up to the devices, see tools/runleo.py. The server only
makes sure that nobody overwrites a version that they have not seen.

A device keeps a cursor, "how far it has read", and sends it with the rows that it has changed:
    {"protocol": 3, "key": check, "cursor": "", "items": [{"id", "rev", "data"}, …], "check": false}
`rev` is the revision of the row that the change is based on, 0 for a new row.
The answer:
    cursor    where to read from next time
    more      there is more to read, ask again at once
    reset     the server does not know this cursor (it was restored from a copy) and has not accepted anything: the answer
              starts from the beginning, and the device compares all its rows
    accepted  {id: revision} of the rows that are stored now
    items     rows changed by others, and the current version of every row that was sent on top of an older one: the device
              adds its change to that version and sends it again
    rejected  {id: reason} of rows that are too large or do not fit any more
    copy      the last revision that is certainly from the common history of the server and the device, although the server
              does not know the cursor: after a restore the last one that comes from the copy, otherwise 0
    now       the server clock, for the stamps of a device whose own clock is wrong
    digest    checksum of the names and revisions, if `check` was set
Any request may be repeated. If only the answer was lost, the device gets its own row back as a newer version, and nothing
is left to do.
"""

from __future__ import annotations

import hashlib
import os
import sqlite3
from typing import Any

from . import db
from .auth import now_ms

MAX_DATA = 700_000  # one row; a note of 100 000 characters fits in any language
MAX_ITEMS = int(os.environ.get("RUNLEO_MAX_ITEMS") or 100_000)  # rows of one user, together with the marks of deleted ones
MAX_BYTES = int(os.environ.get("RUNLEO_MAX_MB") or 100) * 1_000_000
PAGE, PAGE_BYTES = 1000, 4_000_000


class WrongKey(Exception):
    """The rows of this user are encrypted with another key."""


# ---------- Key ----------


def key(conn: sqlite3.Connection, user_id: int, check: str | None, replaces: str | None) -> tuple[str | None, bool]:
    """Returns the mark of the key in use and whether the other devices have to know. The first device sets it.

    With [replaces] the user starts over because the key is lost: all rows are deleted, nobody can read them any more.
    """
    def body():
        now = conn.execute("SELECT key_check FROM users WHERE id = ?", (user_id,)).fetchone()[0]
        if check and (now is None or now == replaces != check):
            conn.execute("DELETE FROM items WHERE user_id = ?", (user_id,))
            conn.execute("UPDATE users SET key_check = ? WHERE id = ?", (check, user_id))
            db.next_rev(conn, user_id)
            db.mark(conn, user_id)
            return check, now is not None
        return now, False

    return _transaction(conn, check is not None, body)


def check_key(conn: sqlite3.Connection, user_id: int, check: str) -> None:
    if conn.execute("SELECT key_check FROM users WHERE id = ?", (user_id,)).fetchone()[0] != check:
        raise WrongKey


# ---------- History ----------


def _cursor(conn: sqlite3.Connection, user_id: int, read_to: int) -> str:
    """How far a device has read, and the mark of the newest revision at that moment."""
    head = conn.execute("SELECT rev, tag FROM heads WHERE user_id = ? ORDER BY rev DESC LIMIT 1", (user_id,)).fetchone()
    return f"{read_to}.{head['rev']}.{head['tag']}"


def position(conn: sqlite3.Connection, user_id: int, cursor: str) -> tuple[int | None, bool]:
    """Revision up to which the device has read, or None if the cursor is not from this history. The second value is true
    if the device has just been away for so long that its place in the history is gone."""
    if not cursor:
        return 0, False
    parts = cursor.split(".")
    if len(parts) != 3 or not all(p.isdigit() and len(p) < 19 for p in parts[:2]):
        return None, False
    read_to, head, tag = int(parts[0]), int(parts[1]), parts[2]
    if conn.execute("SELECT 1 FROM heads WHERE user_id = ? AND rev = ? AND tag = ?", (user_id, head, tag)).fetchone():
        return read_to, False
    return None, head < conn.execute("SELECT min(rev) FROM heads WHERE user_id = ?", (user_id,)).fetchone()[0]


def latest(conn: sqlite3.Connection, user_id: int) -> int:
    """Revision of the last change in the data of the user."""
    return conn.execute("SELECT rev FROM users WHERE id = ?", (user_id,)).fetchone()[0]


def digest(conn: sqlite3.Connection, user_id: int) -> str:
    """The apps compute the same sum over their rows and compare."""
    total = 0
    for row in conn.execute("SELECT id, rev FROM items WHERE user_id = ?", (user_id,)):
        total += int.from_bytes(hashlib.sha256(f"{row['id']}/{row['rev']}".encode()).digest()[:8], "big")
    return f"{total % 2**64:016x}"


# ---------- Sync ----------


def _transaction(conn: sqlite3.Connection, writes: bool, body):
    conn.execute("BEGIN IMMEDIATE" if writes else "BEGIN")
    try:
        result = body()
        conn.execute("COMMIT")
        return result
    except BaseException:
        conn.execute("ROLLBACK")
        raise


class _Writer:
    def __init__(self, conn: sqlite3.Connection, user_id: int):
        self.conn, self.user_id = conn, user_id
        self.count, self.size = conn.execute(
            "SELECT count(*), coalesce(sum(length(data)), 0) FROM items WHERE user_id = ?", (user_id,)).fetchone()
        self.accepted: dict[str, int] = {}
        self.outdated: dict[str, sqlite3.Row] = {}
        self.rejected: dict[str, str] = {}
        self.written = False

    def put(self, id: str, rev: int, data: str) -> None:
        old = self.conn.execute("SELECT id, rev, data FROM items WHERE user_id = ? AND id = ?", (self.user_id, id)).fetchone()
        if old is not None and old["data"] == data:
            self.accepted[id] = old["rev"]  # the same request again
            return
        if old is not None and old["rev"] != rev:
            self.outdated[id] = old
            return
        growth = len(data) - (len(old["data"]) if old is not None else 0)
        if len(data) > MAX_DATA:
            self.rejected[id] = "too large"
        elif growth > 0 and (self.size + growth > MAX_BYTES or old is None and self.count >= MAX_ITEMS):
            self.rejected[id] = "limit"
        else:
            self.accepted[id] = new = db.next_rev(self.conn, self.user_id)
            self.conn.execute("INSERT INTO items (user_id, id, rev, data) VALUES (?, ?, ?, ?) "
                              "ON CONFLICT(user_id, id) DO UPDATE SET rev = excluded.rev, data = excluded.data", (self.user_id, id, new, data))
            self.count += old is None
            self.size += growth
            self.written = True


def sync(conn: sqlite3.Connection, user_id: int, key: str, cursor: str, items: list[tuple[str, int, str]],
         check: bool = False) -> tuple[dict[str, Any], bool]:
    """Returns the answer and whether the other devices have something to fetch."""
    def body():
        check_key(conn, user_id, key)
        since, away = position(conn, user_id, cursor)
        reset = since is None
        if reset and not away:
            # Restored by other means than our own copies: nobody knows which rows are old.
            conn.execute("UPDATE users SET copy = 0 WHERE id = ? AND copy IS NULL", (user_id,))
        writer = _Writer(conn, user_id)
        if not reset:
            for item in items:
                writer.put(*item)
            if writer.written:
                db.mark(conn, user_id)
        found, size = [], 0
        rows = conn.execute("SELECT id, rev, data FROM items WHERE user_id = ? AND rev > ? ORDER BY rev", (user_id, since or 0))
        more = False
        for row in rows:
            if row["id"] in writer.accepted:
                continue
            if len(found) >= PAGE or size > PAGE_BYTES:
                more = True
                break
            found.append(row)
            size += len(row["data"])
        rows.close()
        head = latest(conn, user_id)
        end = found[-1]["rev"] if more else head
        known = {row["id"] for row in found}
        found += [row for id, row in writer.outdated.items() if id not in known]
        copy = conn.execute("SELECT copy FROM users WHERE id = ?", (user_id,)).fetchone()[0] or 0
        reply = {"cursor": _cursor(conn, user_id, end), "more": more, "reset": reset, "now": now_ms(), "copy": head if away else copy,
                 "accepted": writer.accepted, "rejected": writer.rejected, "items": [dict(row) for row in found]}
        if check:
            reply["digest"] = digest(conn, user_id)
        return reply, writer.written

    return _transaction(conn, bool(items) or position(conn, user_id, cursor)[0] is None, body)
