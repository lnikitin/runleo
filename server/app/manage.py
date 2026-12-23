"""Управление пользователями: python -m app.manage adduser|passwd ИМЯ"""

import argparse
import getpass
import sys

from . import auth, db


def main() -> None:
    p = argparse.ArgumentParser(prog="python -m app.manage")
    p.add_argument("command", choices=["adduser", "passwd"])
    p.add_argument("username")
    a = p.parse_args()
    password = getpass.getpass("Пароль: ")
    if len(password) < 8:
        sys.exit("Пароль должен быть не короче 8 символов")
    if password != getpass.getpass("Ещё раз: "):
        sys.exit("Пароли не совпадают")
    conn = db.connect()
    user = auth.find_user(conn, a.username)
    if a.command == "adduser":
        if user:
            sys.exit("Такой пользователь уже есть")
        auth.create_user(conn, a.username, password)
    else:
        if not user:
            sys.exit("Пользователь не найден")
        auth.set_password(conn, user["id"], password)
        print("Все устройства отключены, войдите на них заново.")
    print("Готово")


if __name__ == "__main__":
    main()
