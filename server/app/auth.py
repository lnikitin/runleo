"""Users, passwords and device tokens."""

from __future__ import annotations

import base64
import hashlib
import hmac
import secrets
import sqlite3
import threading
import time
import uuid

from . import db

SCRYPT_N, SCRYPT_R, SCRYPT_P = 2**14, 8, 1
DEFAULT_LIST_NAME = "Задачи"  # stored name only: the apps show it in the interface language

# scrypt takes 16 MB per call: without a limit, many sign-ins at once would use up the server memory.
_scrypt_slots = threading.BoundedSemaphore(2)


def _scrypt(password: str, salt: bytes, n: int, r: int, p: int, dklen: int) -> bytes:
    with _scrypt_slots:
        return hashlib.scrypt(password.encode(), salt=salt, n=n, r=r, p=p, dklen=dklen)


def now_ms() -> int:
    return int(time.time() * 1000)


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    digest = _scrypt(password, salt, SCRYPT_N, SCRYPT_R, SCRYPT_P, 32)
    return "scrypt${}${}${}${}${}".format(
        SCRYPT_N, SCRYPT_R, SCRYPT_P,
        base64.b64encode(salt).decode(), base64.b64encode(digest).decode(),
    )


def verify_password(password: str, stored: str) -> bool:
    try:
        algo, n, r, p, salt_b64, hash_b64 = stored.split("$")
        if algo != "scrypt":
            return False
        salt = base64.b64decode(salt_b64)
        expected = base64.b64decode(hash_b64)
        digest = _scrypt(password, salt, int(n), int(r), int(p), len(expected))
        return hmac.compare_digest(digest, expected)
    except (ValueError, TypeError):
        return False


def _token_hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def user_count(conn: sqlite3.Connection) -> int:
    return conn.execute("SELECT COUNT(*) FROM users").fetchone()[0]


def create_user(conn: sqlite3.Connection, username: str, password: str | None, email: str | None = None) -> int:
    """Create a user together with their default list. Without a password only Google, Microsoft or Apple sign-in works."""
    ts = now_ms()
    hashed = hash_password(password) if password else ""
    conn.execute("BEGIN IMMEDIATE")
    try:
        cur = conn.execute(
            "INSERT INTO users (username, password_hash, email, created_at) VALUES (?, ?, ?, ?)",
            (username, hashed, email, ts),
        )
        user_id = cur.lastrowid
        conn.execute(
            """INSERT INTO lists (id, user_id, name, position, is_default, created_at, updated_at, rev)
               VALUES (?, ?, ?, 0, 1, ?, ?, ?)""",
            (str(uuid.uuid4()), user_id, DEFAULT_LIST_NAME, ts, ts, db.next_rev(conn)),
        )
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    return user_id


def set_password(conn: sqlite3.Connection, user_id: int, password: str, revoke_tokens: bool = True) -> None:
    conn.execute("UPDATE users SET password_hash = ? WHERE id = ?", (hash_password(password), user_id))
    if revoke_tokens:
        conn.execute("DELETE FROM tokens WHERE user_id = ?", (user_id,))


def set_disabled(conn: sqlite3.Connection, user_id: int, disabled: bool) -> None:
    conn.execute("UPDATE users SET disabled = ? WHERE id = ?", (int(disabled), user_id))
    if disabled:
        conn.execute("DELETE FROM tokens WHERE user_id = ?", (user_id,))


def find_user(conn: sqlite3.Connection, username: str) -> sqlite3.Row | None:
    return conn.execute("SELECT * FROM users WHERE username = ?", (username,)).fetchone()


def issue_token(conn: sqlite3.Connection, user_id: int, device_name: str | None) -> str:
    token = secrets.token_urlsafe(32)
    ts = now_ms()
    conn.execute(
        "INSERT INTO tokens (token_hash, user_id, device_name, created_at, last_used_at) VALUES (?, ?, ?, ?, ?)",
        (_token_hash(token), user_id, (device_name or "")[:100], ts, ts),
    )
    return token


def user_by_token(conn: sqlite3.Connection, token: str) -> sqlite3.Row | None:
    th = _token_hash(token)
    row = conn.execute(
        "SELECT u.*, t.last_used_at FROM tokens t JOIN users u ON u.id = t.user_id WHERE t.token_hash = ? AND NOT u.disabled", (th,)
    ).fetchone()
    # Once an hour is enough to see that a device is in use.
    if row is not None and row["last_used_at"] < now_ms() - 3600_000:
        conn.execute("UPDATE tokens SET last_used_at = ? WHERE token_hash = ?", (now_ms(), th))
    return row


def revoke_token(conn: sqlite3.Connection, token: str) -> None:
    conn.execute("DELETE FROM tokens WHERE token_hash = ?", (_token_hash(token),))


def delete_user(conn: sqlite3.Connection, user_id: int) -> None:
    """Delete the user with all lists, tasks, sign-in links and devices."""
    conn.execute("DELETE FROM users WHERE id = ?", (user_id,))


class LoginThrottle:
    """Simple brute-force protection: at most N failed attempts per time window."""

    def __init__(self, max_failures: int = 10, window_s: int = 900):
        self.max_failures = max_failures
        self.window_s = window_s
        self._failures: dict[str, list[float]] = {}
        self._lock = threading.Lock()

    def _recent(self, key: str) -> list[float]:
        cutoff = time.time() - self.window_s
        items = [t for t in self._failures.get(key, []) if t > cutoff]
        self._failures[key] = items
        return items

    def blocked(self, key: str) -> bool:
        with self._lock:
            return len(self._recent(key)) >= self.max_failures

    def fail(self, key: str) -> None:
        with self._lock:
            if len(self._failures) > 10_000:
                self._failures = {k: v for k, v in self._failures.items() if v and v[-1] > time.time() - self.window_s}
            self._recent(key).append(time.time())

    def reset(self, key: str) -> None:
        with self._lock:
            self._failures.pop(key, None)


class RateLimit:
    """At most [limit] calls per key within [window_s] seconds."""

    def __init__(self, limit: int, window_s: int):
        self.limit, self.window_s = limit, window_s
        self._counts: dict[object, int] = {}
        self._current = 0
        self._lock = threading.Lock()

    def allow(self, key: object) -> bool:
        window = int(time.time() // self.window_s)
        with self._lock:
            if window != self._current:
                self._counts.clear()
                self._current = window
            self._counts[key] = self._counts.get(key, 0) + 1
            return self._counts[key] <= self.limit
