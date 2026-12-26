"""User management.

  python -m app.manage list                 show users
  python -m app.manage stats                number of users, devices and encrypted rows
  python -m app.manage adduser NAME         create a user with a password
  python -m app.manage passwd NAME          change a password
  python -m app.manage email NAME ADDRESS   let this user sign in with Google, Microsoft or Apple and keep their tasks
  python -m app.manage disable NAME         sign the user out everywhere and block sign-in; tasks are kept
  python -m app.manage enable NAME          undo disable
  python -m app.manage delete NAME          delete the user with all tasks
  python -m app.manage drop-plain           delete what the versions before 1.3 stored without encryption
"""

import argparse
import getpass
import os
import sqlite3
import sys
from datetime import datetime

from . import auth, db, sso


def ask_password() -> str:
    password = getpass.getpass("Password: ")
    if len(password) < 8:
        sys.exit("The password must be at least 8 characters long")
    if password != getpass.getpass("Repeat: "):
        sys.exit("The passwords do not match")
    return password


def show_users(conn: sqlite3.Connection) -> None:
    for u in conn.execute(
        """SELECT u.*, (SELECT group_concat(provider, ', ') FROM identities WHERE user_id = u.id) AS linked,
                  (SELECT max(last_used_at) FROM tokens WHERE user_id = u.id) AS seen
           FROM users u ORDER BY u.username"""
    ):
        methods = ", ".join(filter(None, ["password" if u["password_hash"] else "", u["linked"]])) or "-"
        seen = datetime.fromtimestamp(u["seen"] / 1000).strftime("%Y-%m-%d") if u["seen"] else "never"
        print(f"{u['username']}  email: {u['email'] or '-'}  sign-in: {methods}  last seen: {seen}"
              + ("  DISABLED" if u["disabled"] else ""))


def show_stats(conn: sqlite3.Connection) -> None:
    def one(sql: str, *args: int) -> int:
        return conn.execute(sql, args).fetchone()[0]

    day = 24 * 3600 * 1000
    now = auth.now_ms()
    print("Users:", one("SELECT count(*) FROM users"))
    for days in (1, 7, 30):
        print(f"  new in {days} d:", one("SELECT count(*) FROM users WHERE created_at > ?", now - days * day),
              f" active in {days} d:", one("SELECT count(DISTINCT user_id) FROM tokens WHERE last_used_at > ?",
                                           now - days * day))
    print("Devices:", one("SELECT count(*) FROM tokens"))
    print("Encrypted rows:", one("SELECT count(*) FROM items"))
    print(f"Database: {db.DB_PATH.stat().st_size / 1e6:.1f} MB")


def become_owner() -> None:
    """In the container the data belongs to a user without rights, and new files next to it have to belong to them, too."""
    folder = db.DB_PATH.parent
    if hasattr(os, "getuid") and os.getuid() == 0 and folder.is_dir() and folder.stat().st_uid:
        os.setgroups([])
        os.setgid(folder.stat().st_gid)
        os.setuid(folder.stat().st_uid)


def main() -> None:
    p = argparse.ArgumentParser(
        prog="python -m app.manage", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["list", "adduser", "passwd", "email", "disable", "enable", "delete", "stats", "drop-plain"])
    p.add_argument("username", nargs="?")
    p.add_argument("address", nargs="?")
    a = p.parse_args()
    become_owner()
    conn = db.connect()
    if a.command == "list":
        return show_users(conn)
    if a.command == "stats":
        return show_stats(conn)
    if a.command == "drop-plain":
        old = db.plain_rows(conn)
        if old and input(f"Delete {old} rows that are not encrypted? The apps must have been updated and opened. Type yes: ") != "yes":
            sys.exit("Cancelled")
        db.drop_plain(conn)
        return print("Done. Copies in the backups folder made before today still hold these rows: delete them too.")
    if not a.username:
        p.error("NAME is required")
    user = auth.find_user(conn, a.username)
    if a.command == "adduser":
        if user:
            sys.exit("This user already exists")
        auth.create_user(conn, a.username, ask_password())
    elif not user:
        sys.exit("User not found")
    elif a.command == "passwd":
        auth.set_password(conn, user["id"], ask_password())
        print("All devices have been signed out. Sign in on them again.")
    elif a.command == "email":
        if not a.address or "@" not in a.address:
            p.error("ADDRESS is required")
        try:
            conn.execute("UPDATE users SET email = ? WHERE id = ?", (a.address.strip().lower(), user["id"]))
        except sqlite3.IntegrityError:
            sys.exit("Another user already has this address")
    elif a.command == "delete":
        if input(f"Delete {user['username']} and all tasks? Type yes: ") != "yes":
            sys.exit("Cancelled")
        access = sso.access_to_revoke(conn, user["id"])
        auth.delete_user(conn, user["id"])
        sso.revoke(access)
    else:
        auth.set_disabled(conn, user["id"], a.command == "disable")
    print("Done")


if __name__ == "__main__":
    main()
