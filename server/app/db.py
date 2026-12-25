"""SQLite: connection and schema.

Every synced table has these service fields:
  updated_at — time of the last change (ms, UTC);
  stamps     — JSON with the times of the fields that were last changed earlier than that, see merge.py;
  deleted    — deletion mark (the row stays so that the deletion reaches every device);
  rev        — server revision number that clients use to fetch changes.
"""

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

CREATE TABLE IF NOT EXISTS counter (
    id  INTEGER PRIMARY KEY CHECK (id = 1),
    rev INTEGER NOT NULL
);
INSERT OR IGNORE INTO counter (id, rev) VALUES (1, 0);

-- A random mark for every revision. After a restore from a copy the same numbers get other marks.
CREATE TABLE IF NOT EXISTS history (
    rev INTEGER PRIMARY KEY,
    tag TEXT NOT NULL,
    at  INTEGER NOT NULL
);

-- `copy`: this file was made as a copy; `restored`: since when the server has been running on such a copy.
CREATE TABLE IF NOT EXISTS marks (
    name TEXT PRIMARY KEY,
    at   INTEGER NOT NULL
);
-- Notes changed since the server was restored from a copy, with the time of the note in the copy.
CREATE TABLE IF NOT EXISTS restored_notes (
    task_id TEXT PRIMARY KEY,
    stamp   INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS groups (
    id         TEXT PRIMARY KEY,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name       TEXT NOT NULL DEFAULT '',
    position   REAL NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    deleted    INTEGER NOT NULL DEFAULT 0,
    rev        INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_groups_user_rev ON groups(user_id, rev);

CREATE TABLE IF NOT EXISTS lists (
    id             TEXT PRIMARY KEY,
    user_id        INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name           TEXT NOT NULL DEFAULT '',
    group_id       TEXT,
    emoji          TEXT,
    color          TEXT,
    position       REAL NOT NULL DEFAULT 0,
    sort_by        TEXT,
    show_completed INTEGER NOT NULL DEFAULT 1,
    is_default     INTEGER NOT NULL DEFAULT 0,
    created_at     INTEGER NOT NULL DEFAULT 0,
    updated_at     INTEGER NOT NULL,
    deleted        INTEGER NOT NULL DEFAULT 0,
    rev            INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_lists_user_rev ON lists(user_id, rev);

CREATE TABLE IF NOT EXISTS tasks (
    id           TEXT PRIMARY KEY,
    user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    list_id      TEXT NOT NULL,
    title        TEXT NOT NULL DEFAULT '',
    note         TEXT NOT NULL DEFAULT '',
    is_completed INTEGER NOT NULL DEFAULT 0,
    completed_at INTEGER,
    is_important INTEGER NOT NULL DEFAULT 0,
    my_day       TEXT,
    due_date     TEXT,
    reminder_at  INTEGER,
    recurrence   TEXT,
    position     REAL NOT NULL DEFAULT 0,
    created_at   INTEGER NOT NULL DEFAULT 0,
    updated_at   INTEGER NOT NULL,
    deleted      INTEGER NOT NULL DEFAULT 0,
    rev          INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_tasks_user_rev ON tasks(user_id, rev);
CREATE INDEX IF NOT EXISTS ix_tasks_list ON tasks(list_id);

CREATE TABLE IF NOT EXISTS steps (
    id           TEXT PRIMARY KEY,
    user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    task_id      TEXT NOT NULL,
    title        TEXT NOT NULL DEFAULT '',
    is_completed INTEGER NOT NULL DEFAULT 0,
    position     REAL NOT NULL DEFAULT 0,
    created_at   INTEGER NOT NULL DEFAULT 0,
    updated_at   INTEGER NOT NULL,
    deleted      INTEGER NOT NULL DEFAULT 0,
    rev          INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_steps_user_rev ON steps(user_id, rev);
CREATE INDEX IF NOT EXISTS ix_steps_task ON steps(task_id);

-- Settings of My Day, Important and the other built-in views.
CREATE TABLE IF NOT EXISTS views (
    id         TEXT PRIMARY KEY,
    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind       TEXT NOT NULL DEFAULT '',
    color      TEXT,
    updated_at INTEGER NOT NULL,
    deleted    INTEGER NOT NULL DEFAULT 0,
    rev        INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_views_user_rev ON views(user_id, rev);
"""

# Columns added after the first release: table -> {column: definition}.
ADDED_COLUMNS = {"users": {"email": "TEXT", "disabled": "INTEGER NOT NULL DEFAULT 0"},
                 # Lets the server withdraw its access to an Apple account when the user deletes theirs.
                 "identities": {"refresh_token": "TEXT", "client_id": "TEXT"},
                 **{t: {"stamps": "TEXT NOT NULL DEFAULT '{}'"} for t in ("groups", "lists", "tasks", "steps", "views")}}


def _migrate(conn: sqlite3.Connection) -> None:
    conn.executescript(SCHEMA)
    for table, columns in ADDED_COLUMNS.items():
        present = {r["name"] for r in conn.execute(f"PRAGMA table_info({table})")}
        for name, definition in columns.items():
            if name not in present:
                conn.execute(f"ALTER TABLE {table} ADD COLUMN {name} {definition}")
    conn.execute("CREATE UNIQUE INDEX IF NOT EXISTS ux_users_email ON users(email COLLATE NOCASE)")
    _mark(conn)
    if conn.execute("DELETE FROM marks WHERE name = 'copy'").rowcount:
        restored(conn)


def restored(conn: sqlite3.Connection) -> None:
    """The database has been restored from a copy. The devices bring back what is newer than the copy, see sync.py."""
    conn.execute("INSERT INTO marks (name, at) VALUES ('restored', ?) ON CONFLICT(name) DO UPDATE SET at = excluded.at",
                 (int(time.time() * 1000),))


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


def _mark(conn: sqlite3.Connection) -> None:
    conn.execute("INSERT OR IGNORE INTO history (rev, tag, at) SELECT rev, lower(hex(randomblob(4))), ? FROM counter",
                 (int(time.time() * 1000),))


def next_rev(conn: sqlite3.Connection) -> int:
    """Issue the next revision number. Call inside a transaction."""
    conn.execute("UPDATE counter SET rev = rev + 1 WHERE id = 1")
    _mark(conn)
    return current_rev(conn)


def current_rev(conn: sqlite3.Connection) -> int:
    return conn.execute("SELECT rev FROM counter WHERE id = 1").fetchone()[0]
