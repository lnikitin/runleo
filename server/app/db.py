"""SQLite: подключение и схема.

Каждая синхронизируемая таблица содержит служебные поля:
  updated_at — время последнего изменения на клиенте (мс, UTC), правило «последняя запись побеждает»;
  deleted    — признак удаления (запись остаётся, чтобы удаление дошло до всех устройств);
  rev        — номер ревизии на сервере, по нему клиенты забирают изменения.
"""

from __future__ import annotations

import os
import sqlite3
import threading
from pathlib import Path

DB_PATH = Path(os.environ.get("RUNLEO_DB", "data/runleo.db"))

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    username      TEXT NOT NULL UNIQUE COLLATE NOCASE,
    password_hash TEXT NOT NULL,
    created_at    INTEGER NOT NULL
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
"""

_init_lock = threading.Lock()
_initialized_path: Path | None = None


def connect() -> sqlite3.Connection:
    """Новое подключение к базе. Схема создаётся при первом обращении."""
    global _initialized_path
    path = DB_PATH
    path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(path, timeout=30, check_same_thread=False, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA busy_timeout = 30000")
    if _initialized_path != path:
        with _init_lock:
            if _initialized_path != path:
                conn.execute("PRAGMA journal_mode = WAL")
                conn.executescript(SCHEMA)
                _initialized_path = path
    return conn


def set_db_path(path: str | Path) -> None:
    """Сменить файл базы (используется в тестах)."""
    global DB_PATH, _initialized_path
    DB_PATH = Path(path)
    _initialized_path = None


def next_rev(conn: sqlite3.Connection) -> int:
    """Выдать следующий номер ревизии. Вызывать внутри транзакции."""
    conn.execute("UPDATE counter SET rev = rev + 1 WHERE id = 1")
    return conn.execute("SELECT rev FROM counter WHERE id = 1").fetchone()[0]


def current_rev(conn: sqlite3.Connection) -> int:
    return conn.execute("SELECT rev FROM counter WHERE id = 1").fetchone()[0]
