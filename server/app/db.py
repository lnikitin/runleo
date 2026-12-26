"""SQLite: connection and schema. What users write is in `items` and can be read only on their devices, see sync.py."""

from __future__ import annotations

import os
import sqlite3
import threading
import time
from pathlib import Path

DB_PATH = Path(os.environ.get("RUNLEO_DB", "data/runleo.db"))

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    username      TEXT NOT NULL UNIQUE COLLATE NOCASE,
    password_hash TEXT NOT NULL,
    created_at    INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS identities (
    provider   TEXT NOT NULL,
    subject    TEXT NOT NULL,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (provider, subject)
);

CREATE TABLE IF NOT EXISTS tokens (
    token_hash   TEXT PRIMARY KEY,
    user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_name  TEXT,
    created_at   INTEGER NOT NULL,
    last_used_at INTEGER NOT NULL
);

-- A random mark for the state after every request that changes something. After a restore from a copy the same numbers get other marks.
CREATE TABLE IF NOT EXISTS heads (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    rev     INTEGER NOT NULL,
    tag     TEXT NOT NULL,
    at      INTEGER NOT NULL,
    PRIMARY KEY (user_id, rev)
);

-- `copy`: this file was made as a copy; `restored`: since when the server has been running on such a copy.
CREATE TABLE IF NOT EXISTS marks (
    name TEXT PRIMARY KEY,
    at   INTEGER NOT NULL
);

-- One row of a user: a task, a list, a deletion mark… The names and the data say nothing about it.
CREATE TABLE IF NOT EXISTS items (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id      TEXT NOT NULL,
    rev     INTEGER NOT NULL,
    data    TEXT NOT NULL,
    PRIMARY KEY (user_id, id)
);
CREATE INDEX IF NOT EXISTS ix_items_user_rev ON items(user_id, rev);
"""

# Columns added after the first release: table -> {column: definition}.
ADDED_COLUMNS = {
    # key_check tells whether a device has the right key; the key itself never gets here. rev is the number of the last
    # change. copy is set after a restore: the number of the last change that comes from the copy, 0 if nobody knows it.
    "users": {"email": "TEXT", "disabled": "INTEGER NOT NULL DEFAULT 0", "key_check": "TEXT",
              "rev": "INTEGER NOT NULL DEFAULT 0", "copy": "INTEGER"},
    # Lets the server withdraw its access to an Apple account when the user deletes theirs.
    "identities": {"refresh_token": "TEXT", "client_id": "TEXT"},
}
# Until version 1.3 the server kept these tables as plain text.
PLAIN = ("steps", "tasks", "lists", "groups", "views")


def plain_rows(conn: sqlite3.Connection) -> int:
    """How many rows from before the encryption are still here. `python -m app.manage drop-plain` deletes them."""
    present = {r["name"] for r in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
    return sum(conn.execute(f"SELECT count(*) FROM {t}").fetchone()[0] for t in PLAIN if t in present)


def drop_plain(conn: sqlite3.Connection) -> None:
    for t in (*PLAIN, "restored_notes", "history", "counter"):
        conn.execute(f"DROP TABLE IF EXISTS {t}")
    conn.execute("VACUUM")
    conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")


def _migrate(conn: sqlite3.Connection) -> None:
    conn.executescript(SCHEMA)
    for table, columns in ADDED_COLUMNS.items():
        present = {r["name"] for r in conn.execute(f"PRAGMA table_info({table})")}
        for name, definition in columns.items():
            if name not in present:
                conn.execute(f"ALTER TABLE {table} ADD COLUMN {name} {definition}")
    conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS ux_users_email ON users(email COLLATE NOCASE)")
    if conn.execute("DELETE FROM marks WHERE name = 'copy'").rowcount:
        restored(conn)


def restored(conn: sqlite3.Connection) -> None:
    """The database has been restored from a copy. The devices bring back what is newer than the copy, see sync.py.

    If it was restored before, too, only the rows that have not changed since the first time count as old.
    """
    conn.execute("INSERT OR REPLACE INTO marks (name, at) VALUES ('restored', ?)", (int(time.time() * 1000),))
    conn.execute("UPDATE users SET copy = rev WHERE copy IS NULL")


def copy_to(conn: sqlite3.Connection, target: sqlite3.Connection) -> None:
    """Makes a copy that knows that it is one."""
    conn.backup(target, pages=1000)
    target.execute("INSERT OR REPLACE INTO marks (name, at) VALUES ('copy', ?)", (int(time.time() * 1000),))
    target.commit()


_init_lock = threading.Lock()
_initialized_path: Path | None = None


def connect() -> sqlite3.Connection:
    """Open a new connection. The schema is created on first use."""
    global _initialized_path
    path = DB_PATH
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(path, timeout=30, check_same_thread=False, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA busy_timeout = 30000")
    conn.execute("PRAGMA synchronous = FULL")  # an accepted change survives a power failure
    conn.execute("PRAGMA secure_delete = ON")  # overwrite deleted text instead of leaving it in the file
    if _initialized_path != path:
        with _init_lock:
            if _initialized_path != path:
                conn.execute("PRAGMA journal_mode = WAL")
                _migrate(conn)
                _initialized_path = path
    return conn


def set_db_path(path: str | Path) -> None:
    """Switch the database file (used in tests)."""
    global DB_PATH, _initialized_path
    DB_PATH = Path(path)
    _initialized_path = None


def next_rev(conn: sqlite3.Connection, user_id: int) -> int:
    """The number for the next change in the data of the user. Call inside a transaction and mark() at its end."""
    return conn.execute("UPDATE users SET rev = rev + 1 WHERE id = ? RETURNING rev", (user_id,)).fetchone()[0]


def mark(conn: sqlite3.Connection, user_id: int) -> None:
    """Marks the state after the changes. Call at the end of the transaction."""
    conn.execute("INSERT INTO heads (user_id, rev, tag, at) SELECT id, rev, lower(hex(randomblob(4))), ? FROM users WHERE id = ?",
                 (int(time.time() * 1000), user_id))
