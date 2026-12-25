"""Sync: accept the changes of a device and return those of the others.

Protocol 2. A device keeps a cursor, "how far it has read", and sends it with the rows that it has changed:
    {"protocol": 2, "cursor": "", "changes": {"tasks": [row, …]}, "check": false}
A row holds all its fields, `updated_at` (the time of its last change), `stamps` with the times of the fields that were
last changed earlier, and `base` for a note that has been edited on the device:
    note      the text that the edit started from: the server joins the note with what other devices have added since
    server    the last text that the device has got from the server, if it is another one
    at        the time of the change that made that text
    lost      the note and its base come from a server that has been restored from a copy since then: nobody knows now
              what they have in common with the note here
    own       the task was made on this device, but another one may have made the same: the next one of a repeating task
The answer:
    cursor    where to read from next time
    more      there is more to read, ask again at once
    reset     the server does not know this cursor (it was restored from a copy): it starts from the beginning, and the
              device sends whatever the server lacks
    changes   rows changed by others and the final version of every row just sent
    rejected  rows that were not accepted; the others are not affected
    now       the server clock, for the stamps of a device whose own clock is wrong
    digest    checksum of all rows of the user, if `check` was set
Any request may be repeated: see merge.py. A device forgets that it has something to send only when the final version of
the row has come back.

Protocol 1 has `since` and `rev` instead of the cursor and treats a row as a whole.
"""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
from typing import Any

from . import db
from .auth import now_ms
from .merge import Stamps, Values, join_text, merge, merge_text

STR, INT, REAL, BOOL = "str", "int", "real", "bool"

# Table -> {field: (type, nullable)}. Service fields are handled separately.
TABLES: dict[str, dict[str, tuple[str, bool]]] = {
    "groups": {"name": (STR, False), "position": (REAL, False), "created_at": (INT, False)},
    "lists": {
        "name": (STR, False), "group_id": (STR, True), "emoji": (STR, True), "color": (STR, True),
        "position": (REAL, False), "sort_by": (STR, True), "show_completed": (BOOL, False),
        "is_default": (BOOL, False), "created_at": (INT, False),
    },
    "tasks": {
        "list_id": (STR, False), "title": (STR, False), "note": (STR, False), "is_completed": (BOOL, False),
        "completed_at": (INT, True), "is_important": (BOOL, False), "my_day": (STR, True),
        "due_date": (STR, True), "reminder_at": (INT, True), "recurrence": (STR, True),
        "position": (REAL, False), "created_at": (INT, False),
    },
    "steps": {
        "task_id": (STR, False), "title": (STR, False), "is_completed": (BOOL, False),
        "position": (REAL, False), "created_at": (INT, False),
    },
    "views": {"kind": (STR, False), "color": (STR, True)},
}
DEFAULTS = {STR: "", INT: 0, REAL: 0.0, BOOL: 0}
MAX_CLOCK_SKEW_MS = 5 * 60 * 1000
# The apps do not let anyone type more than this, so nothing is cut in normal use.
MAX_TEXT = {"title": 1000, "name": 200, "note": 100_000}
MAX_ITEMS = int(os.environ.get("RUNLEO_MAX_ITEMS") or 20_000)  # lists, tasks and steps of one user
MAX_DELETED = 5  # deleted rows are kept as empty marks, at most this many times MAX_ITEMS
PAGE = 1000


class BadChange(ValueError):
    pass


class LimitReached(Exception):
    pass


# ---------- Rows ----------


def _coerce(table: str, field: str, value: Any) -> Any:
    kind, nullable = TABLES[table][field]
    if value is None:
        return None if nullable else DEFAULTS[kind]
    if kind == STR and isinstance(value, str):
        return value[:MAX_TEXT.get(field, 1000)]
    if kind == BOOL and isinstance(value, (bool, int)):
        return int(bool(value))
    if kind in (INT, REAL) and isinstance(value, (int, float)) and not isinstance(value, bool):
        return int(value) if kind == INT else float(value)
    raise BadChange(f"{table}.{field}: wrong type")


def _stamp(value: Any, latest: int) -> int:
    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
        raise BadChange("invalid time of a change")
    return min(value, latest)  # the device clock may run ahead: such a row must not win forever


def _parse(table: str, row: Any, with_stamps: bool) -> tuple[str, Values, Stamps, dict[str, Any] | None]:
    if not isinstance(row, dict) or not isinstance(row.get("id"), str) or not 1 <= len(row["id"]) <= 64:
        raise BadChange(f"{table}: invalid id")
    latest = now_ms() + MAX_CLOCK_SKEW_MS
    updated = _stamp(row.get("updated_at"), latest)
    values = {f: _coerce(table, f, row.get(f)) for f in TABLES[table]} | {"deleted": int(bool(row.get("deleted")))}
    own = row.get("stamps") if with_stamps else None
    own = own if isinstance(own, dict) else {}
    stamps = {f: _stamp(own[f], latest) if f in own else updated for f in values}
    base = row.get("base") if with_stamps and table == "tasks" else None
    return row["id"], values, stamps, base if isinstance(base, dict) else None


def _load(table: str, row: sqlite3.Row) -> tuple[Values, Stamps]:
    values = {f: row[f] for f in (*TABLES[table], "deleted")}
    return values, {f: row["updated_at"] for f in values} | json.loads(row["stamps"])


def _save(conn: sqlite3.Connection, table: str, user_id: int, row_id: str, values: Values, stamps: Stamps) -> None:
    updated = max(stamps.values())
    older = {f: s for f, s in sorted(stamps.items()) if s != updated}
    row = {"id": row_id, "user_id": user_id, **values, "updated_at": updated,
           "stamps": json.dumps(older, separators=(",", ":")), "rev": db.next_rev(conn)}
    updates = ", ".join(f"{c} = excluded.{c}" for c in row if c not in ("id", "user_id"))
    conn.execute(f"INSERT INTO {table} ({', '.join(row)}) VALUES ({', '.join('?' * len(row))}) "
                 f"ON CONFLICT(id) DO UPDATE SET {updates}", list(row.values()))


def _public(table: str, row: sqlite3.Row, with_stamps: bool) -> dict[str, Any]:
    out = {"id": row["id"], "updated_at": row["updated_at"], "deleted": bool(row["deleted"])}
    for field, (kind, _) in TABLES[table].items():
        out[field] = bool(row[field]) if kind == BOOL else row[field]
    # Apps with protocol 1 must not see the stamps: they keep unknown fields and would send them back out of date.
    if with_stamps and row["stamps"] != "{}":
        out["stamps"] = json.loads(row["stamps"])
    return out


def _final(table: str, old: sqlite3.Row | None, values: Values, stamps: Stamps) -> tuple[Values, Stamps]:
    """What the server never leaves to the devices."""
    if table == "lists":
        values["is_default"] = int(old is not None and old["is_default"])
        if values["is_default"]:
            values["deleted"], values["name"] = 0, values["name"] or old["name"]
    if values["deleted"]:
        values |= {f: "" for f in MAX_TEXT if f in values}  # deleted means deleted: the text does not stay on the server
    return values, stamps


# ---------- History ----------


def _cursor(conn: sqlite3.Connection, read_to: int) -> str:
    """How far a device has read, and the mark of the newest revision at that moment."""
    head = conn.execute("SELECT rev, tag FROM history ORDER BY rev DESC LIMIT 1").fetchone()
    return f"{read_to}.{head['rev']}.{head['tag']}"


def position(conn: sqlite3.Connection, cursor: str) -> int | None:
    """Revision up to which the device has read, or None if the cursor is not from this history."""
    if not cursor:
        return 0
    parts = cursor.split(".")
    if len(parts) != 3 or not all(p.isdigit() and len(p) < 19 for p in parts[:2]):
        return None
    known = conn.execute("SELECT 1 FROM history WHERE rev = ? AND tag = ?", (int(parts[1]), parts[2])).fetchone()
    return int(parts[0]) if known else None


def _forgotten(conn: sqlite3.Connection, cursor: str) -> bool:
    """The device has not been here for so long that its place in the history is gone."""
    rev = cursor.split(".")[1:2]
    return bool(rev) and rev[0].isdigit() and int(rev[0]) < conn.execute("SELECT min(rev) FROM history").fetchone()[0]


def latest(conn: sqlite3.Connection, user_id: int) -> int:
    """Revision of the last change in the data of the user."""
    return max(conn.execute(f"SELECT coalesce(max(rev), 0) FROM {t} WHERE user_id = ?", (user_id,)).fetchone()[0] for t in TABLES)


def digest(conn: sqlite3.Connection, user_id: int) -> str:
    """The apps compute the same sum over their rows and compare."""
    total = 0
    for t in TABLES:
        for row in conn.execute(f"SELECT id, updated_at, stamps FROM {t} WHERE user_id = ? AND NOT deleted", (user_id,)):
            older = ",".join(f"{f}={s}" for f, s in sorted(json.loads(row["stamps"]).items()))
            line = f"{t}/{row['id']}/{row['updated_at']}/{older}"
            total += int.from_bytes(hashlib.sha256(line.encode()).digest()[:8], "big")
    return f"{total % 2**64:016x}"


# ---------- Writing ----------


class _Writer:
    def __init__(self, conn: sqlite3.Connection, user_id: int, reset: bool = False):
        self.conn, self.user_id = conn, user_id
        totals = [conn.execute(f"SELECT count(*), coalesce(sum(deleted), 0) FROM {t} WHERE user_id = ?", (user_id,)).fetchone()
                  for t in TABLES]
        self.deleted = sum(t[1] for t in totals)
        self.live = sum(t[0] for t in totals) - self.deleted
        self.written = False
        self.reset = reset
        self.restored = conn.execute("SELECT 1 FROM marks WHERE name = 'restored'").fetchone() is not None

    def get(self, table: str, row_id: str) -> sqlite3.Row | None:
        old = self.conn.execute(f"SELECT * FROM {table} WHERE id = ?", (row_id,)).fetchone()
        if old is not None and old["user_id"] != self.user_id:
            raise BadChange(f"{table}: id is taken")
        return old

    def put(self, table: str, old: sqlite3.Row | None, row_id: str, values: Values, stamps: Stamps) -> None:
        values, stamps = _final(table, old, values, stamps)
        if old is not None and _load(table, old) == (values, stamps):
            return  # nothing new: the other devices are not bothered
        if old is None or old["deleted"]:
            # Edits and deletions always work, even over the limit.
            if not values["deleted"] and (self.live >= MAX_ITEMS or self.deleted > MAX_ITEMS * MAX_DELETED):
                raise LimitReached
        self.live += (not values["deleted"]) - (old is not None and not old["deleted"])
        if self.restored and table == "tasks":
            before = _load(table, old)[1]["note"] if old is not None else 0
            if before != stamps["note"]:
                self.conn.execute("INSERT OR IGNORE INTO restored_notes (task_id, stamp) VALUES (?, ?)", (row_id, before))
        _save(self.conn, table, self.user_id, row_id, values, stamps)
        self.written = True

    def accept(self, table: str, raw: Any) -> str:
        row_id, values, stamps, base = _parse(table, raw, True)
        old = self.get(table, row_id)
        if old is not None:
            mine = _load(table, old)
            if table == "tasks" and not old["deleted"]:
                values["note"], stamps["note"] = self.join(row_id, mine[0]["note"], mine[1]["note"], values["note"], stamps["note"], base)
            values, stamps = merge(mine, (values, stamps))
        self.put(table, old, row_id, values, stamps)
        return row_id

    def join(self, task: str, ours: str, our_stamp: int, theirs: str, stamp: int, base: dict[str, Any] | None) -> tuple[str, int]:
        """The note of a task and the time of its change, after a device has sent its version of the note."""
        base = base or {}
        start, seen = [t if isinstance(t := base.get(k), str) else None for k in ("note", "server")]
        at = base["at"] if isinstance(base.get("at"), int) else 0
        text = None
        if self.reset or base.get("lost"):
            known = self.conn.execute("SELECT stamp FROM restored_notes WHERE task_id = ?", (task,)).fetchone()
            # What the copy had. It is where both come from if the device started from something that is not newer.
            if start is None or at > (known["stamp"] if known else our_stamp):
                if start is not None and seen is not None:
                    theirs = merge_text(start, seen, theirs)
                # A note as it was in the copy is older than the one of the device or newer, and the later one wins. If it
                # has been changed since then, both have something of their own, unless the device was away when the copy
                # was made.
                if known is None or start is None and stamp <= known["stamp"] or ours == theirs:
                    return theirs, stamp
                text = join_text(ours, theirs)
        if text is None:
            if base.get("own"):
                text = join_text(ours, theirs)
            elif start is not None:
                text = merge_text(start, ours, theirs)
            else:
                return theirs, stamp
        text = text[:MAX_TEXT["note"]]
        return (text, max(stamp, our_stamp)) if text == ours else (text, max(stamp, our_stamp + 1) + (text != theirs))

    def accept_whole(self, table: str, raw: Any) -> str | None:
        """Protocol 1. Returns the id if the version of the server has won."""
        row_id, values, stamps, _ = _parse(table, raw, False)
        old = self.get(table, row_id)
        if old is not None and old["updated_at"] >= stamps["deleted"]:
            return row_id
        self.put(table, old, row_id, values, stamps)
        return None

    def rescue(self) -> None:
        """A list was deleted on one device while another one added or edited a task in it: the task moves to Tasks."""
        lost = self.conn.execute(
            "SELECT t.*, l.updated_at AS list_updated FROM tasks t JOIN lists l ON l.id = t.list_id "
            "WHERE t.user_id = ? AND NOT t.deleted AND l.deleted", (self.user_id,)).fetchall()
        if not lost:
            return
        home = self.conn.execute("SELECT id FROM lists WHERE user_id = ? AND is_default", (self.user_id,)).fetchone()
        for row in lost if home else []:
            values, stamps = _load("tasks", row)
            values["list_id"], stamps["list_id"] = home["id"], max(stamps["list_id"], row["list_updated"]) + 1
            _save(self.conn, "tasks", self.user_id, row["id"], values, stamps)


def _transaction(conn: sqlite3.Connection, writes: bool, body):
    conn.execute("BEGIN IMMEDIATE" if writes else "BEGIN")
    try:
        result = body()
        conn.execute("COMMIT")
        return result
    except BaseException:
        conn.execute("ROLLBACK")
        raise


def sync(conn: sqlite3.Connection, user_id: int, cursor: str, changes: dict[str, list], check: bool = False) -> tuple[dict[str, Any], bool]:
    """Returns the answer and whether the other devices have something to fetch."""
    def body():
        since = position(conn, cursor)
        reset = since is None
        if reset and not _forgotten(conn, cursor) and not conn.execute("SELECT 1 FROM marks WHERE name = 'restored'").fetchone():
            db.restored(conn)
        writer = _Writer(conn, user_id, reset) if any(changes.values()) else None
        sent: dict[str, list[str]] = {t: [] for t in TABLES}
        rejected = []
        for table in TABLES:
            for raw in changes.get(table, []):
                try:
                    sent[table].append(writer.accept(table, raw))
                except (BadChange, LimitReached) as e:
                    reason = "limit" if isinstance(e, LimitReached) else str(e)
                    rejected.append({"table": table, "id": raw.get("id") if isinstance(raw, dict) else None, "reason": reason})
        if writer and writer.written:
            writer.rescue()
        found = [(row["rev"], t, row) for t in TABLES for row in conn.execute(
            f"SELECT * FROM {t} WHERE user_id = ? AND rev > ? ORDER BY rev LIMIT ?", (user_id, since or 0, PAGE + 1))]
        found.sort(key=lambda x: x[0])
        more = len(found) > PAGE
        end = found[PAGE - 1][0] if more else db.current_rev(conn)
        result: dict[str, dict[str, Any]] = {t: {} for t in TABLES}
        for _, t, row in found[:PAGE]:
            result[t][row["id"]] = _public(t, row, True)
        for t, ids in sent.items():
            for row_id in ids:
                if row_id not in result[t]:
                    result[t][row_id] = _public(t, writer.get(t, row_id), True)
        reply = {"cursor": _cursor(conn, end), "more": more, "reset": reset, "now": now_ms(),
                 "changes": {t: list(rows.values()) for t, rows in result.items()}, "rejected": rejected}
        if check:
            reply["digest"] = digest(conn, user_id)
        return reply, bool(writer and writer.written)

    return _transaction(conn, any(changes.values()) or position(conn, cursor) is None, body)


def sync_whole_rows(conn: sqlite3.Connection, user_id: int, since: int, changes: dict[str, list]) -> tuple[dict[str, Any], bool]:
    """Protocol 1: all or nothing."""
    def body():
        # The database was restored from an old backup and the client knows a newer revision: send everything again.
        reset = since > db.current_rev(conn)
        writer = _Writer(conn, user_id) if any(changes.values()) else None
        result: dict[str, dict[str, Any]] = {t: {} for t in TABLES}
        for table in TABLES:
            for raw in changes.get(table, []):
                kept = writer.accept_whole(table, raw)
                if kept:
                    result[table][kept] = _public(table, writer.get(table, kept), False)
        if writer and writer.written:
            writer.rescue()
        for table in TABLES:
            for row in conn.execute(f"SELECT * FROM {table} WHERE user_id = ? AND rev > ? ORDER BY rev", (user_id, 0 if reset else since)):
                result[table][row["id"]] = _public(table, row, False)
        reply = {"rev": db.current_rev(conn), "reset": reset, "changes": {t: list(r.values()) for t, r in result.items()}}
        return reply, bool(writer and writer.written)

    return _transaction(conn, any(changes.values()), body)
