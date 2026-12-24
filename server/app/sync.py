"""Sync: accept client changes and return new rows."""

from __future__ import annotations

import sqlite3
from typing import Any

from . import db
from .auth import now_ms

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
}
DEFAULTS = {STR: "", INT: 0, REAL: 0.0, BOOL: 0}
MAX_CLOCK_SKEW_MS = 5 * 60 * 1000


class BadChange(ValueError):
    pass


def _coerce(table: str, field: str, value: Any) -> Any:
    kind, nullable = TABLES[table][field]
    if value is None:
        return None if nullable else DEFAULTS[kind]
    if kind == STR and isinstance(value, str):
        return value
    if kind == BOOL and isinstance(value, (bool, int)):
        return int(bool(value))
    if kind in (INT, REAL) and isinstance(value, (int, float)) and not isinstance(value, bool):
        return int(value) if kind == INT else float(value)
    raise BadChange(f"{table}.{field}: wrong type")


def _parse(table: str, row: Any) -> dict[str, Any]:
    if not isinstance(row, dict) or not isinstance(row.get("id"), str) or not 1 <= len(row["id"]) <= 64:
        raise BadChange(f"{table}: invalid id")
    stamp = row.get("updated_at")
    if not isinstance(stamp, int) or isinstance(stamp, bool) or stamp < 0:
        raise BadChange(f"{table}: invalid updated_at")
    out = {f: _coerce(table, f, row.get(f)) for f in TABLES[table]}
    out["id"] = row["id"]
    # The device clock may run ahead: such a row must not win forever.
    out["updated_at"] = min(stamp, now_ms() + MAX_CLOCK_SKEW_MS)
    out["deleted"] = int(bool(row.get("deleted")))
    return out


def _public(table: str, row: sqlite3.Row) -> dict[str, Any]:
    out = {"id": row["id"], "updated_at": row["updated_at"], "deleted": bool(row["deleted"])}
    for field, (kind, _) in TABLES[table].items():
        out[field] = bool(row[field]) if kind == BOOL else row[field]
    return out


def sync(conn: sqlite3.Connection, user_id: int, since: int, changes: dict[str, list]) -> dict[str, Any]:
    parsed = {t: [_parse(t, r) for r in changes.get(t, [])] for t in TABLES}
    result: dict[str, dict[str, Any]] = {t: {} for t in TABLES}
    conn.execute("BEGIN IMMEDIATE")
    try:
        # The database was restored from an old backup and the client knows a newer revision: send everything again.
        reset = since > db.current_rev(conn)
        if reset:
            since = 0
        for table, rows in parsed.items():
            for row in rows:
                old = conn.execute(f"SELECT * FROM {table} WHERE id = ?", (row["id"],)).fetchone()
                if old is not None and old["user_id"] != user_id:
                    raise BadChange(f"{table}: id is taken")
                if old is not None and old["updated_at"] >= row["updated_at"]:
                    result[table][row["id"]] = _public(table, old)  # the server version won
                    continue
                if table == "lists" and old is not None and old["is_default"]:
                    row["is_default"], row["deleted"] = 1, 0
                elif table == "lists":
                    row["is_default"] = 0
                values = {**row, "user_id": user_id, "rev": db.next_rev(conn)}
                cols = list(values)
                updates = ", ".join(f"{c} = excluded.{c}" for c in cols if c not in ("id", "user_id"))
                conn.execute(
                    f"INSERT INTO {table} ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))}) "
                    f"ON CONFLICT(id) DO UPDATE SET {updates}",
                    list(values.values()),
                )
        for table in TABLES:
            for row in conn.execute(
                f"SELECT * FROM {table} WHERE user_id = ? AND rev > ? ORDER BY rev", (user_id, since)
            ):
                result[table][row["id"]] = _public(table, row)
        rev = db.current_rev(conn)
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    return {"rev": rev, "reset": reset, "changes": {t: list(r.values()) for t, r in result.items()}}
