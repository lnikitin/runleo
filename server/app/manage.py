"""User management.

  python -m app.manage list                 show users
  python -m app.manage adduser NAME         create a user with a password
  python -m app.manage passwd NAME          change a password
  python -m app.manage email NAME ADDRESS   let this user sign in with Google or Microsoft and keep their tasks
  python -m app.manage disable NAME         sign the user out everywhere and block sign-in; tasks are kept
  python -m app.manage enable NAME          undo disable
"""

import argparse
import getpass
import sqlite3
import sys
from datetime import datetime

from . import auth, db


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


def main() -> None:
    p = argparse.ArgumentParser(
        prog="python -m app.manage", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["list", "adduser", "passwd", "email", "disable", "enable"])
    p.add_argument("username", nargs="?")
    p.add_argument("address", nargs="?")
    a = p.parse_args()
    conn = db.connect()
    if a.command == "list":
        return show_users(conn)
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
    else:
        auth.set_disabled(conn, user["id"], a.command == "disable")
    print("Done")


if __name__ == "__main__":
    main()
