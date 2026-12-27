#!/usr/bin/env python3
"""Signs what the apps have to believe without asking anybody: that the server has moved, and that there is a new version for Windows.

The key belongs on a computer of the operator or on a stick in a drawer, and never on a server, on GitHub or in a chat. Whoever has it can
lead the apps to another server and offer them another program. Make two and keep them in different places: the second one is for the day
when the first one is lost.

    pip install cryptography
    python sign.py key first.key              makes a key, protected by a password, and shows its public half for design/service.json
    python sign.py moved first.key --number 1 --from https://api.old.example --to https://api.new.example > moved.txt
    python sign.py update first.key --version 1.4.0 --address https://…/v1.4.0/Asterleo-Setup.exe Asterleo-Setup.exe > windows.txt
    python sign.py read moved.txt             shows what is in it and whether the apps believe it
"""

from __future__ import annotations

import argparse
import getpass
import hashlib
import json
import os
import re
import sys
from pathlib import Path

import asterleo

SERVICE = Path(__file__).parents[2] / "design/service.json"


def fail(text: str) -> None:
    raise SystemExit(text)


def public(key) -> str:
    n = key.public_key().public_numbers()
    return asterleo._url(n.x.to_bytes(32, "big") + n.y.to_bytes(32, "big"))


def make(path: Path) -> None:
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    if path.exists():
        fail(f"{path} is there already")
    password = getpass.getpass("A password for the key, at least 12 characters: ")
    if len(password) < 12 or password != getpass.getpass("Once more: "):
        fail("The password is too short, or the two are not the same")
    key = ec.generate_private_key(ec.SECP256R1())
    text = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.BestAvailableEncryption(password.encode()))
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as f:
        f.write(text)
    print(f"The key is in {path}. Without its password nobody can use it, not even you.\nThe public half for design/service.json:\n{public(key)}")


def load(path: Path):
    from cryptography.hazmat.primitives import serialization
    try:
        key = serialization.load_pem_private_key(path.read_bytes(), getpass.getpass(f"The password of {path}: ", sys.stderr).encode())
    except (ValueError, TypeError):
        fail("This is not the password, or not a key")
    if public(key) not in json.loads(SERVICE.read_text(encoding="utf-8"))["keys"]:
        print("Note: the apps do not know this key yet, its public half is not in design/service.json", file=sys.stderr)
    return key


def sign(key, purpose: str, message: dict) -> str:
    """The line that asterleo.signed() reads"""
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec, utils
    text = json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode()
    mark = key.sign(f"asterleo/{purpose}/1\n".encode() + text, ec.ECDSA(hashes.SHA256(), deterministic_signing=True))
    r, s = utils.decode_dss_signature(mark)
    return f"{asterleo._url(text)}.{asterleo._url(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = p.add_subparsers(dest="command", required=True)
    commands.add_parser("key").add_argument("key", type=Path)
    a = commands.add_parser("moved")
    a.add_argument("key", type=Path)
    a.add_argument("--number", type=int, required=True, help="one more than the last time: an app follows a number only once")
    a.add_argument("--from", dest="old", action="append", required=True, help="an address that the service has had; name all of them")
    a.add_argument("--to", required=True)
    a = commands.add_parser("update")
    a.add_argument("key", type=Path)
    a.add_argument("--version", required=True)
    a.add_argument("--address", required=True, help="where the program can be loaded from")
    a.add_argument("program", type=Path)
    commands.add_parser("read").add_argument("file", type=Path)
    o = p.parse_args()
    if o.command == "key":
        make(o.key)
    elif o.command == "moved":
        for address in [o.to, *o.old]:
            if not re.fullmatch(asterleo.ADDRESS, address):
                fail(f"{address} is not like https://api.example.com")
        if o.number < 1:
            fail("The first number is 1")
        print(sign(load(o.key), "moved", {"number": o.number, "server": o.to, "from": o.old}))
    elif o.command == "update":
        data = o.program.read_bytes()
        if not re.fullmatch(r"\d+\.\d+\.\d+", o.version) or not o.address.startswith("https://"):
            fail("The version is like 1.4.0, and the address begins with https://")
        print(sign(load(o.key), "update", {"version": o.version, "address": o.address, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}))
    else:
        line, keys = o.file.read_text(encoding="utf-8"), json.loads(SERVICE.read_text(encoding="utf-8"))["keys"]
        found = {purpose: m for purpose in ("moved", "update") if (m := asterleo.signed(purpose, line, keys))}
        print(json.dumps(found, ensure_ascii=False, indent=1) if found else "The apps do not believe this: it is not signed with a key from design/service.json")


if __name__ == "__main__":
    main()
