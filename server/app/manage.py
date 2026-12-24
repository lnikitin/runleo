"""User management: python -m app.manage adduser|passwd NAME"""

import argparse
import getpass
import sys

from . import auth, db


def main() -> None:
    p = argparse.ArgumentParser(prog="python -m app.manage")
    p.add_argument("command", choices=["adduser", "passwd"])
    p.add_argument("username")
    a = p.parse_args()
    password = getpass.getpass("Password: ")
    if len(password) < 8:
        sys.exit("The password must be at least 8 characters long")
    if password != getpass.getpass("Repeat: "):
        sys.exit("The passwords do not match")
    conn = db.connect()
    user = auth.find_user(conn, a.username)
    if a.command == "adduser":
        if user:
            sys.exit("This user already exists")
        auth.create_user(conn, a.username, password)
    else:
        if not user:
            sys.exit("User not found")
        auth.set_password(conn, user["id"], password)
        print("All devices have been signed out. Sign in on them again.")
    print("Done")


if __name__ == "__main__":
    main()
