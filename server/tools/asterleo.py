"""What an app does with the data, in Python: keys, encryption, the rules for joining changes and the sync.

The import tool uses this module, the tests try the rules out on thousands of random histories, and the apps have the same
rules in their own languages: ios/Core and android/app/src/main/kotlin/…/core. tests/rules.json and tests/histories.json
check that all of them agree.

Keys. The first device of an account makes 16 random bytes, the secret. Everything else is derived from it, and it never
leaves the devices of the user: a new one gets it from a QR code or from the recovery code, which is the secret itself in
letters and digits. The server sees only `check`, which tells a right code from a wrong one.

Rows. A row is a JSON object with all its fields and
    id, t       its id and table
    updated_at  the time of its last change
    stamps      the times of the fields that were last changed earlier than that
    was         marks of the earlier versions of the note, the newest last
On the device it also has
    rev         revision of the version on the server that this one is based on; 0 if the server has never had the row, and
                -1 if it has had one and the revisions have to be found out anew
    base        the note in that version, if the note has been edited here since: {note, at}
The server gets the row encrypted, under a name from which nobody can tell the id or the table.

Shared lists. A shared list is a store of its own with a secret of its own: `lists` with one row, `tasks`, `steps` and `people`,
the members. It is synced like the rows of the account, by the same rules. The account keeps
    spaces      one row for each shared list, with its secret, so that every device of the user has it, and with what each member
                decides alone: the place of the list, its theme, its sorting
    own         what each member decides alone about a task: My Day, the star, the reminder
Files. A task has one field for each of its files, `file/ID`, with the name, the size and the key of the file; null if it has been
removed. So files that are added on two devices at once both stay, and a task that moves takes its files along. The file
itself is sealed with that key, in parts of 1 MB, and is on the server before the field is written: a device that sees the name
can also get the file. Next to an encrypted row the server is told the IDs of its files, and a deleted row has none: then
nobody needs them any more. See rust/server/src/files.rs.

What comes later. A new app has to get along with old ones that somebody has not updated. A field that an app does not know stays in
the row and goes back to the server with it. The first byte of a sealed row, of a part of a file and of an envelope is the way in
which it is sealed: 1. If an app finds another one, a newer app has made this, so it touches nothing: it keeps what it has itself, sends
none of its own changes of that row, and asks the user to update it. How the versions of the protocol get along is in
rust/server/src/sync.rs, and how an app follows a server that has moved is below, at signed().

`assigned_to`, `completed_by`, `created_by` and `assigned_by` of a task are ids of members. Each list has its own, so in another one
they mean nobody. From the last three a device sees what the others have done, and shows it as a notification: see happened(). The
server may be asked to wake up the phones of the other members. It cannot know what is worth that, so the device that sends
the rows says so, and nothing more: `tell` in the request, see worth_telling().
A member joins with a link that has the secret in its last part, which browsers do not send. When somebody is removed, the
owner makes a new secret and seals it for each of the others with a key that only the two of them can compute (ECDH on P-256
of the pairs that the devices make when they join). So neither the server nor the one who was removed learns it, and the
server cannot pass off a secret of its own as the new one.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import re
import secrets
import uuid
from difflib import SequenceMatcher
from typing import Any
from urllib.parse import urlsplit

Row = dict[str, Any]
TABLES = ("groups", "lists", "tasks", "steps", "views", "spaces", "own")
SHARED = ("lists", "tasks", "steps", "people")  # the tables of a shared list
PERSONAL = ("my_day", "is_important", "reminder_at")  # of a shared task: they are in `own`
PLACE = ("position", "group_id", "color", "sort_by", "show_completed")  # of a shared list: they are in `spaces`


def protected(server: str) -> bool:
    """Whether passwords and tokens may go to this address: over HTTPS, or without it if nobody on the internet can listen
    in, that is on this computer, in a private network and in a VPN such as Tailscale."""
    try:
        address = urlsplit(server)
        host = (address.hostname or "").rstrip(".")
    except ValueError:
        return False
    if address.scheme != "http":
        return address.scheme == "https" and host != ""
    if m := re.fullmatch(r"(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}", host, re.ASCII):
        a, b = int(m[1]), int(m[2])
        return a in (10, 127) or (a, b) in ((192, 168), (169, 254)) or a == 172 and 16 <= b < 32 or a == 100 and 64 <= b < 128
    if ":" in host:
        return host == "::1" or re.match("f[cd][0-9a-f]{2}:|fe[89ab][0-9a-f]:", host) is not None
    # A name without a dot belongs to the local network, unless it is a number in disguise.
    return re.fullmatch("[a-z][a-z0-9_-]*", host) is not None or host.endswith((".local", ".lan", ".home.arpa", ".internal", ".ts.net"))


# ---------- Keys ----------

LETTERS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"  # no I, L, O and U: they are easily misread
QR = "ASTERLEO:"


def new_secret() -> bytes:
    return secrets.token_bytes(16)


def _checksum(secret: bytes) -> int:
    return int.from_bytes(hashlib.sha256(b"asterleo code" + secret).digest()[:2], "big") >> 4


def recovery_code(secret: bytes) -> str:
    n = int.from_bytes(secret, "big") << 12 | _checksum(secret)
    code = "".join(LETTERS[n >> 5 * i & 31] for i in reversed(range(28)))
    return "-".join(code[i:i + 4] for i in range(0, 28, 4))


def read_code(text: str) -> bytes | None:
    """The secret from what the user has typed or scanned, or None if there is a mistake in it."""
    text = text.strip().upper().removeprefix(QR)
    digits = [LETTERS.find({"O": "0", "I": "1", "L": "1"}.get(c, c)) for c in text if c not in "- \t\r\n\u00a0\u2010\u2011\u2013\u2014"]
    if len(digits) != 28 or -1 in digits:
        return None
    n = 0
    for d in digits:
        n = n << 5 | d
    secret = (n >> 12).to_bytes(16, "big")
    return secret if _checksum(secret) == n & 0xfff else None


def derive(secret: bytes, purpose: str) -> bytes:
    """HKDF with SHA-256."""
    return hmac.digest(hmac.digest(b"asterleo", secret, "sha256"), purpose.encode() + b"\1", "sha256")


class Keys:
    def __init__(self, secret: bytes):
        self.secret = secret
        self._names = self._derive("ids")
        self._rows = self._derive("rows")
        self.check = self._derive("check")[:16].hex()
        self.word = self._derive("word")[:16].hex()  # for the server: whoever says it has the link to this shared list

    def _derive(self, purpose: str) -> bytes:
        return derive(self.secret, purpose)

    def name(self, table: str, id: str) -> str:
        return hmac.digest(self._names, f"{table}/{id}".encode(), "sha256")[:16].hex()

    def file(self, source: str) -> tuple[str, str]:
        """The id and the key of a file from another app. They are the same at every import and on every device, so that nothing comes twice."""
        id, key = (hmac.digest(self._names, f"{what}/{source}".encode(), "sha256") for what in ("file", "file key"))
        return id[:16].hex(), _url(key)

    def _cipher(self):
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
        return AESGCM(self._rows)

    def seal(self, table: str, row: Row, nonce: bytes | None = None) -> str:
        text = json.dumps({"t": table} | wire(row), ensure_ascii=False, separators=(",", ":")).encode()
        step = 128 if len(text) <= 1024 else 1024
        text += b" " * (-len(text) % step)  # the length of a title is nobody's business
        nonce = nonce or secrets.token_bytes(12)
        name = self.name(table, row["id"])
        return base64.b64encode(b"\1" + nonce + self._cipher().encrypt(nonce, text, f"asterleo/1/{name}".encode())).decode()

    def open(self, name: str, data: str) -> tuple[str, Row] | None:
        """The table and the row, or None if this is not something that a device with the same key has made."""
        from cryptography.exceptions import InvalidTag
        try:
            raw = base64.b64decode(data, validate=True)
            if raw[:1] != b"\1":
                return None
            row = json.loads(self._cipher().decrypt(raw[1:13], raw[13:], f"asterleo/1/{name}".encode()))
            table = row.pop("t")
            return (table, row) if table in TABLES + SHARED and self.name(table, row["id"]) == name else None
        except (InvalidTag, ValueError, KeyError):
            return None


def is_newer(data: str) -> bool:
    """Whether this is sealed in a way that only a newer app knows."""
    try:
        return base64.b64decode(data, validate=True)[:1] not in (b"", b"\1")
    except ValueError:
        return False


# ---------- What the operator has signed ----------
#
# Two things may reach an app without a new version of it: that its server has another address now, and, on Windows, that there is a new
# version. Whoever could forge them would lead the apps to a server of his own, or get his own program to run on the computer. So they
# are signed with a key that is on no server and in no build (server/tools/sign.py), and the apps know its public half
# (design/service.json). Then it does not matter where they come from: from the old server or from a page that anybody runs.


def signed(purpose: str, line: str, keys: list[str]) -> Row | None:
    """What is signed in this line for this purpose by one of these keys: TEXT.SIGNATURE, both in base64url. The signature is ECDSA with
    P-256 and SHA-256, 64 bytes. There may be several, one for each key that the operator has."""
    from cryptography.exceptions import InvalidSignature
    from cryptography.hazmat.primitives import hashes
    from cryptography.hazmat.primitives.asymmetric import ec, utils
    parts = line.strip().split(".")
    if len(line) > 10_000 or len(parts) < 2 or not all(re.fullmatch(r"[A-Za-z0-9_-]+", p) for p in parts):
        return None
    try:
        text, points = _unurl(parts[0]), [_unurl(k) for k in keys]
        marks = [_unurl(p) for p in parts[1:]]
    except ValueError:
        return None
    for point in points:
        key = ec.EllipticCurvePublicNumbers(int.from_bytes(point[:32], "big"), int.from_bytes(point[32:], "big"), ec.SECP256R1()).public_key()
        for mark in (m for m in marks if len(m) == 64):
            try:
                key.verify(utils.encode_dss_signature(int.from_bytes(mark[:32], "big"), int.from_bytes(mark[32:], "big")), f"asterleo/{purpose}/1\n".encode() + text, ec.ECDSA(hashes.SHA256()))
                found = json.loads(text)
                return found if isinstance(found, dict) else None
            except (InvalidSignature, ValueError):
                pass
    return None


ADDRESS = r"https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?"


def moved(line: str, keys: list[str], here: str, number: int) -> tuple[str, int] | None:
    """Where the server is now for an app whose server is [here], and the number of this message. [number] is that of the last one that the
    app has followed: an older message never counts again, or somebody who got hold of an abandoned address could call the apps back."""
    m = signed("moved", line, keys) or {}
    server, new, old = m.get("server"), m.get("number"), m.get("from")
    if not (isinstance(server, str) and re.fullmatch(ADDRESS, server) and type(new) is int and number < new < 2**31 and isinstance(old, list)):
        return None
    return (server, new) if here == server or here in old else None


def update(line: str, keys: list[str], version: str) -> Row | None:
    """The new version of the program for Windows, if it is newer than [version]. A signed older one is not taken: it may have a hole that
    has been closed since."""
    u = signed("update", line, keys) or {}
    number = lambda v: [int(x) for x in v.split(".")] if isinstance(v, str) and re.fullmatch(r"[0-9]{1,6}(\.[0-9]{1,6}){2}", v) else []
    good = number(u.get("version")) > number(version) and re.match(r"https://", str(u.get("address"))) and re.fullmatch(r"[0-9a-f]{64}", str(u.get("sha256"))) and type(u.get("size")) is int and 0 < u["size"] < 200 << 20
    return {k: u[k] for k in ("version", "address", "size", "sha256")} if good else None


# ---------- Links and envelopes of shared lists ----------


def _url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def _unurl(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def _link_mark(data: bytes) -> bytes:
    return hashlib.sha256(b"asterleo share" + data).digest()[:2]


def link(web: str, space: str, secret: bytes) -> str:
    """[web] is the address of the web version, as /api/auth tells it. Without one the link opens the app."""
    data = uuid.UUID(space).bytes + secret
    return (f"{web}#share=" if web else "asterleo://share/") + _url(data + _link_mark(data))


def read_link(text: str) -> tuple[str, bytes] | None:
    """The list and its secret from a link, from the address that opens the app, or from a QR code."""
    m = re.search(r"(?:#share=|asterleo://share/)([A-Za-z0-9_-]{46})(?![A-Za-z0-9_-])", text)
    data = _unurl(m[1]) if m else b""
    return (str(uuid.UUID(bytes=data[:16])), data[16:32]) if m and _link_mark(data[:32]) == data[32:] else None


def new_pair(private: bytes | None = None) -> tuple[str, str]:
    """A private and a public key on P-256: the number, and the two coordinates."""
    from cryptography.hazmat.primitives.asymmetric import ec
    key = ec.derive_private_key(int.from_bytes(private, "big"), ec.SECP256R1()) if private else ec.generate_private_key(ec.SECP256R1())
    n = key.public_key().public_numbers()
    return _url(key.private_numbers().private_value.to_bytes(32, "big")), _url(n.x.to_bytes(32, "big") + n.y.to_bytes(32, "big"))


def _between(private: str, public: str, space: str, check: str) -> bytes:
    """The same for both sides, and nobody else can compute it."""
    from cryptography.hazmat.primitives.asymmetric import ec
    point = _unurl(public)
    if len(point) != 64:
        raise ValueError
    other = ec.EllipticCurvePublicNumbers(int.from_bytes(point[:32], "big"), int.from_bytes(point[32:], "big"), ec.SECP256R1()).public_key()
    mine = ec.derive_private_key(int.from_bytes(_unurl(private), "big"), ec.SECP256R1())
    return derive(mine.exchange(ec.ECDH(), other), f"share/{space}/{check}")


def seal_key(private: str, public: str, space: str, secret: bytes, nonce: bytes | None = None) -> str:
    """The new secret of a shared list for one member, from the owner."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    nonce = nonce or secrets.token_bytes(12)
    key = _between(private, public, space, Keys(secret).check)
    return base64.b64encode(b"\1" + nonce + AESGCM(key).encrypt(nonce, secret, f"asterleo/1/{space}".encode())).decode()


def open_key(private: str, public: str, space: str, check: str, envelope: str) -> bytes | None:
    """None if it is not from the one whose public key this is, or not the secret that the server talks about."""
    from cryptography.exceptions import InvalidTag
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    try:
        raw = base64.b64decode(envelope, validate=True)
        secret = AESGCM(_between(private, public, space, check)).decrypt(raw[1:13], raw[13:], f"asterleo/1/{space}".encode())
        return secret if raw[:1] == b"\1" and len(secret) == 16 and Keys(secret).check == check else None
    except (InvalidTag, ValueError):
        return None


# ---------- Files ----------

FILE = "file/"  # the fields of a task with its files
PART = 1 << 20  # bytes in one part
GRAIN = 1 << 14  # the server sees the length of a file rounded up to this
FORBIDDEN = '/\\:*?"<>|'
RESERVED = {"con", "prn", "aux", "nul"} | {f"{x}{n}" for x in ("com", "lpt") for n in range(1, 10)}


def file_length(size: int) -> int:
    """How much room a file of [size] bytes takes on the server."""
    return max(-(-size // GRAIN), 1) * GRAIN


def seal_part(key: bytes, id: str, data: bytes, n: int, nonce: bytes | None = None) -> bytes:
    """Part [n] of the file [data]. Nobody can put it in another place or into another file, or cut the file off."""
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    length = file_length(len(data))
    text, nonce = data[n * PART:(n + 1) * PART], nonce or secrets.token_bytes(12)
    text += bytes(min(length - n * PART, PART) - len(text))
    return b"\1" + nonce + AESGCM(key).encrypt(nonce, text, f"asterleo/file/1/{id}/{n}/{length}".encode())


def open_part(key: bytes, id: str, size: int, n: int, sealed: bytes) -> bytes | None:
    """None if this is not part [n] of the file."""
    from cryptography.exceptions import InvalidTag
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    try:
        text = AESGCM(key).decrypt(sealed[1:13], sealed[13:], f"asterleo/file/1/{id}/{n}/{file_length(size)}".encode())
        return text[:max(size - n * PART, 0)] if sealed[:1] == b"\1" else None
    except (InvalidTag, ValueError):
        return None


def file_name(name: str) -> str:
    """A name that every system can store and that does not pretend to be of another kind."""
    name = "".join("_" if c in FORBIDDEN else c for c in name if not (c < " " or "\x7f" <= c <= "\x9f" or c in "\u200b\u200c\u200d\u200e\u200f\u2028\u2029\u202a\u202b\u202c\u202d\u202e\u2060\u2066\u2067\u2068\u2069\ufeff"))
    name = name.lstrip(" .").rstrip(" .")
    base, dot, kind = name.rpartition(".")
    if not dot or len(kind) > 16:
        base, dot, kind = name, "", ""
    while len(base.encode()) > 180:  # systems count bytes
        base = base[:-1]
    name = base.rstrip(" .") + dot + kind
    return ("_" if name.split(".")[0].lower() in RESERVED else "") + name or "file"


def size_text(size: int) -> tuple[str, str]:
    """What people read: ("1.2", "MB")"""
    if size <= 999 * 1024:
        return str(max(-(-size // 1024), 1)), "KB"
    tenths = (size * 10 + (1 << 19)) >> 20
    return (f"{tenths // 10}.{tenths % 10}" if tenths < 100 else str((size + (1 << 19)) >> 20)), "MB"


def files(row: Row) -> list[Row]:
    """The files of a task: id, name, size, key, at. Members of a shared list may write what they like, so only what can be a file
    counts."""
    found = []
    for f, v in row.items():
        if f.startswith(FILE) and re.fullmatch("[0-9a-f]{32}", f[len(FILE):]) and isinstance(v, dict):
            name, size, key, at = (v.get(x) for x in ("name", "size", "key", "at"))
            if isinstance(name, str) and isinstance(size, int) and 0 <= size < 1 << 40 and isinstance(key, str) and re.fullmatch("[A-Za-z0-9_-]{43}", key):
                found.append({"id": f[len(FILE):], "name": file_name(name), "size": size, "key": key, "at": at if isinstance(at, int) else 0})
    return sorted(found, key=lambda x: (x["at"], x["id"]))[:MANY]


def needed(row: Row) -> list[str]:
    """What the server is told: the files that this row needs."""
    return [] if row.get("deleted") else [f["id"] for f in files(row)]


# ---------- Rows ----------

LOCAL = {"rev", "base"}
SERVICE = {"id", "updated_at", "stamps", "was"} | LOCAL
# A task that was deleted on one device and edited later on another comes back. Moving it in a list is not such an edit.
SILENT = {"deleted", "position", "created_at"}
# Deleted means deleted: nothing of this is kept.
TEXTS = {"title", "name", "note", "was", "secret", "private"}
MAX_NOTE = 100_000
MANY = 100  # files of one task
LATEST = 4_102_444_800_000  # the year 2100: whatever the clock of a server says, the stamps stay numbers that every app can count with
MAX_WAS = 100


def stamp(row: Row, field: str) -> int:
    return row.get("stamps", {}).get(field, row.get("updated_at", 0))


def version(row: Row) -> str:
    """The mark of the note in this row. Two edits never have the same one, even if the text is the same."""
    return _version(row.get("note", ""), stamp(row, "note"))


def _version(note: str, at: int) -> str:
    return base64.urlsafe_b64encode(hashlib.sha256(f"{at}/{note}".encode()).digest()[:6]).decode()


def wire(row: Row) -> Row:
    """The row as the others get it."""
    return {k: v for k, v in row.items() if k not in LOCAL and not (row.get("deleted") and (k in TEXTS or k.startswith(FILE)))}


def _pack(id: str, values: Row, stamps: dict[str, int], was: list[str]) -> Row:
    updated = max(stamps.values())
    older = {f: s for f, s in stamps.items() if s != updated}
    return values | {"id": id, "updated_at": updated} | ({"stamps": older} if older else {}) | ({"was": was} if was else {})


def _newest(*marks: str) -> list[str]:
    return list(reversed(dict.fromkeys(reversed(marks))))[-MAX_WAS:]


def edited(row: Row, fields: Row, time: int) -> Row:
    """The row after an edit made at [time], which is later than all its stamps. [fields] may be a copy of a whole row."""
    fields = {k: v for k, v in fields.items() if k not in SERVICE}
    stamps = {f: stamp(row, f) for f in row if f not in SERVICE} | dict.fromkeys(fields, time)
    was = row.get("was", [])
    more = {k: row[k] for k in LOCAL if k in row}
    if "note" in fields and "note" in row:
        was = _newest(*was, version(row))
        more = {"base": {"note": row["note"], "at": stamp(row, "note")}} | more
    return _pack(row.get("id", ""), {k: v for k, v in row.items() if k not in SERVICE} | fields, stamps, was) | more


def merge_note(local: Row, remote: Row, linear: bool, copied: bool) -> Row:
    """Returns {note, at, was}. For [linear] and [copied] see merge_rows."""
    ours, theirs = ({"note": r["note"], "at": stamp(r, "note"), "was": r.get("was", [])} if "note" in r else None for r in (local, remote))
    if ours is None or theirs is None:
        return ours or theirs or {}
    later = ours if ours["at"] > theirs["at"] else theirs
    base = local.get("base")
    if ours["note"] == theirs["note"]:
        return later
    if version(remote) in ours["was"]:
        return ours
    if version(local) in theirs["was"]:
        return theirs
    if base and (linear or _version(base["note"], base["at"]) in theirs["was"] or copied and base["at"] < theirs["at"]):
        text = merge_text(base["note"], theirs["note"], ours["note"])
    elif linear:
        return theirs  # it has not been edited here
    elif copied:
        return later
    else:
        text = join_text(theirs["note"], ours["note"])
    text = text[:MAX_NOTE]
    at = max(ours["at"], theirs["at"])
    if text not in (ours["note"], theirs["note"]) or text == ours["note"] and at == theirs["at"]:
        at += 1  # a new text is a new version
    if (text, at) == (theirs["note"], theirs["at"]):
        return theirs
    return {"note": text, "at": at, "was": _newest(*theirs["was"], *ours["was"], version(remote), version(local))}


def merge_rows(local: Row, remote: Row, linear: bool, copied: bool = False) -> Row:
    """Adds unsent local edits to the version of the server. For each field the later value wins; a note is joined by lines.

    [linear]: the version of the server comes after the one that this device started from.
    [copied]: the server was restored from a copy, and the row has not changed there since then. The device has seen a
    later version of it or an earlier one. If neither is true, nobody knows what the two have in common.
    """
    values, stamps = {}, {}
    for f in (local.keys() | remote.keys()) - SERVICE - {"note"}:
        source = local if f in local and (f not in remote or stamp(local, f) > stamp(remote, f)) else remote
        values[f], stamps[f] = source[f], stamp(source, f)
    note = merge_note(local, remote, linear, copied)
    if note:
        values["note"], stamps["note"] = note["note"], note["at"]
    last = max((s for f, s in stamps.items() if f not in SILENT), default=0)
    # An edit brings a task back, but a shared list that the user has left stays away until they join it again.
    if values.get("deleted") and (last > stamps["deleted"] and "done" not in values or values.get("is_default")):
        values["deleted"], stamps["deleted"] = False, max(last, stamps["deleted"])
    merged = _pack(remote["id"], values, stamps, note.get("was", [])) | {"rev": remote["rev"]}
    if note and (note["note"], note["at"]) != (remote.get("note"), stamp(remote, "note")):
        merged["base"] = {"note": remote.get("note", ""), "at": stamp(remote, "note")}
    return merged


# ---------- Assigning by typing ----------

def mention(text: str, names: list[str]) -> tuple[str, list[str]] | None:
    """What a new task says about the member who should do it: “Buy paint @an” is “Buy paint” for Anna. The names that fit, in
    their order, with the text without them; None if nobody is meant."""
    at = text.rfind("@")
    if at < 0 or at > 0 and not text[at - 1].isspace():
        return None  # an address of a mail
    wanted = text[at + 1:].lower()
    found = [n for n in names if (lower := n.lower()).startswith(wanted) or wanted and " " + wanted in lower]
    return (text[:at].rstrip(), found) if found else None


def tones(members: list[str]) -> list[int]:
    """The colors of the members of a list, from 0 to 7. They follow from the ids, so that all devices show the same ones; up to
    eight members have different ones."""
    out: dict[str, int] = {}
    for i, m in enumerate(sorted(members)):
        taken = list(out.values())[i - i % 8:]
        try:
            tone = int(m[:2], 16)
        except ValueError:
            tone = 0
        while tone % 8 in taken:
            tone += 1
        out[m] = tone % 8
    return [out[m] for m in members]


# ---------- Import from another app ----------

# What belongs together, for each table. A repeated import looks at each of these parts on its own.
PARTS = {
    "lists": [("name",)],
    "tasks": [("title",), ("note",), ("is_completed", "completed_at"), ("is_important",), ("due_date", "recurrence"), ("reminder_at",), ("categories",)],
    "steps": [("title",), ("is_completed",)],
}


def _part_mark(row: Row, part: tuple[str, ...]) -> str:
    values = [row.get(f) for f in part if f != "completed_at"]
    text = "/".join("" if v is None else str(int(v)) if isinstance(v, (bool, int, float)) else "\n".join(v) if isinstance(v, list) else v for v in values)
    return base64.urlsafe_b64encode(hashlib.sha256(text.encode()).digest()[:3]).decode()


def import_marks(table: str, row: Row) -> str:
    """The field `todo`: four characters for each part as it was in the other app."""
    return "".join(_part_mark(row, p) for p in PARTS[table])


def imported(table: str, old: Row, new: Row) -> Row:
    """The fields that a repeated import changes in [old]. What has been changed only here stays. If a part has been
    changed in both apps, the later change wins, but of two notes nothing is lost."""
    before, now, fields = old.get("todo", ""), import_marks(table, new), {}
    for i, part in enumerate(PARTS[table]):
        was, there, here = before[i * 4:i * 4 + 4], now[i * 4:i * 4 + 4], _part_mark(old, part)
        if there in (was, here):
            continue
        if was == here or stamp(new, part[0]) > stamp(old, part[0]):
            fields |= {f: new.get(f) for f in part}
        if part == ("note",) and was != here:
            fields["note"] = join_text(old.get("note", ""), new["note"])[:MAX_NOTE]
    return fields | ({"todo": now} if now != before else {})


# ---------- Notes ----------


def happened(old: Row | None, new: Row, me: str, since: int) -> tuple[str, str] | None:
    """What another member has done with a task of a shared list after `since`: a word and the member. [old] is how the task was before
    the sync, [me] is the user in this list. The next task of a repeating one makes no news of its own: its `from` says where it is from."""
    def by(field: str, at: int) -> str | None:
        return new.get(field) if new.get(field) != me and at > since else None

    if new.get("deleted"):
        return None
    old = None if old is None or old.get("deleted") else old
    done, mine, made = bool(new.get("is_completed")), new.get("assigned_to") == me, old is None and not new.get("from")
    if mine and not done and (made or old and old.get("assigned_to") != me) and (who := by("assigned_by", stamp(new, "assigned_to"))):
        return "assigned", who
    if done and not (old and old.get("is_completed")) and (who := by("completed_by", stamp(new, "is_completed"))):
        return "completed", who
    if made and not done and (who := by("created_by", stamp(new, "created_at"))):
        return "added", who
    return None


def worth_telling(row: Row, me: str, told: int) -> bool:
    """Whether the change that this device sends is one that others want to hear of. [told] is the moment of the last request in which it
    said so for this list."""
    if row.get("deleted"):
        return False
    made = not row.get("from")
    return (made and row.get("created_by") == me and stamp(row, "created_at") > told
            or bool(row.get("is_completed")) and row.get("completed_by") == me and stamp(row, "is_completed") > told
            or made and row.get("assigned_by") == me and row.get("assigned_to") not in (None, me) and stamp(row, "assigned_to") > told)


def merge_text(base: str, ours: str, theirs: str) -> str:
    """Three-way merge by lines. Where both sides changed the same lines, both versions stay, one after the other."""
    if ours == theirs or theirs == base:
        return ours
    if ours == base:
        return theirs
    b, x, y = base.split("\n"), ours.split("\n"), theirs.split("\n")
    # Runs of lines that are the same in all three texts: (start in base, in ours, in theirs, length).
    common, left, right = [], *(list(SequenceMatcher(None, b, t, False).get_matching_blocks()) for t in (x, y))
    i = j = 0
    while i < len(left) and j < len(right):
        (b1, x1, n1), (b2, y1, n2) = left[i], right[j]
        start, end = max(b1, b2), min(b1 + n1, b2 + n2)
        if start < end:
            common.append((start, x1 + start - b1, y1 + start - b2, end - start))
        if b1 + n1 < b2 + n2:
            i += 1
        else:
            j += 1
    out: list[str] = []
    pb = px = py = 0
    for sb, sx, sy, n in [*common, (len(b), len(x), len(y), 0)]:
        old, mine, other = b[pb:sb], x[px:sx], y[py:sy]
        if other == old or _inside(other, mine):
            out += mine
        elif mine == old or _inside(mine, other):
            out += other
        else:
            out += mine + other
        out += b[sb:sb + n]
        pb, px, py = sb + n, sx + n, sy + n
    return "\n".join(out)


def join_text(a: str, b: str) -> str:
    """Two versions without a known origin: all lines of both."""
    if not a or not b:
        return a or b
    x, y = a.split("\n"), b.split("\n")
    out: list[str] = []
    i = j = 0
    for m in SequenceMatcher(None, x, y, False).get_matching_blocks():
        out += x[i:m.a] + y[j:m.b] + x[m.a:m.a + m.size]
        i, j = m.a + m.size, m.b + m.size
    return "\n".join(out)


def _inside(part: list[str], whole: list[str]) -> bool:
    """All lines of [part] are in [whole] in the same order: this version has been merged already."""
    rest = iter(whole)
    return bool(part) and all(line in rest for line in part)


# ---------- A device ----------

NAMESPACE = uuid.UUID("b3c1a7de-52a4-4c0e-8a52-3f7f5a0c9e14")


def named(name: str) -> str:
    """The same name gives the same id on every device."""
    return str(uuid.uuid5(NAMESPACE, name))


class Device:
    """The rows on a device and what it does with the answers of the server. See rust/server/src/sync.rs for the requests.

    Here `data` is still open: whoever carries the requests seals and opens it.
    """

    def __init__(self, clock, tables: tuple[str, ...] = TABLES):
        self.now, self.tables = clock, tables
        self.rows: dict[str, dict[str, Row]] = {t: {} for t in tables}
        self.dirty: dict[str, set[str]] = {t: set() for t in tables}
        self.cursor = ""
        self.difference = [0]
        self.reading = False

    @property
    def ahead(self) -> int:
        """How far the clock of the server is ahead of this device. All stores of a device know it from each other."""
        return self.difference[0]

    # Editing

    def write(self, table: str, id: str, fields: Row) -> None:
        old = self.rows[table].get(id, {})
        time = max(self.now() + self.ahead, old.get("updated_at", 0) + 1)
        self.rows[table][id] = edited(old, fields, time) | {"id": id}
        self.dirty[table].add(id)

    def live(self, table: str) -> list[Row]:
        return sorted((r for r in self.rows[table].values() if not r.get("deleted")), key=lambda r: (r.get("position", 0), r["id"]))

    def add(self, table: str, id: str, **fields) -> None:
        self.write(table, id, {"created_at": self.now(), "deleted": False} | fields)

    def edit(self, table: str, id: str, **fields) -> None:
        self.write(table, id, fields)

    def set_note(self, id: str, text: str, start: str) -> None:
        """[start] is the text that the user started from. Another one may have come since then."""
        old = self.rows["tasks"][id]["note"]
        text = merge_text(start, old, text)[:MAX_NOTE]
        if text != old:
            self.write("tasks", id, {"note": text})

    def next(self, id: str, next_id: str, **fields) -> None:
        """A repeating task has been finished: the next one gets the same id on every device and goes on with the note."""
        old = self.rows["tasks"][id]
        if next_id in self.rows["tasks"]:
            return
        self.write("tasks", next_id, old | fields)
        new = self.rows["tasks"][next_id]
        new["stamps"] = new.get("stamps", {}) | {"note": stamp(old, "note")}
        if "was" in old:
            new["was"] = old["was"]

    def home(self) -> Row | None:
        return next((r for r in self.live("lists") if r.get("is_default")), None)

    def bring(self, data: dict[str, list[Row]], restore: bool = False) -> dict[str, int]:
        """Adds what another app had. The rows of [data] have the same id at every import and the time of their last change
        there. What has been deleted here stays deleted, unless the user asks to [restore] it. Returns numbers of tasks."""
        count = {"added": 0, "changed": 0, "same": 0, "deleted": 0}
        for table in ("lists", "tasks", "steps"):
            for new in data.get(table, []):
                old = self.rows[table].get(new["id"])
                if old is None:
                    self.rows[table][new["id"]] = {"deleted": False, "todo": import_marks(table, new)} | new
                    self.dirty[table].add(new["id"])
                    result = "added"
                elif old.get("deleted") and not restore:
                    result = "deleted"
                elif old.get("deleted"):
                    self.write(table, new["id"], new | {"deleted": False, "todo": import_marks(table, new)})
                    result = "added"
                else:
                    fields = imported(table, old, new)
                    if fields:
                        self.write(table, new["id"], fields)
                    result = "changed" if fields.keys() - {"todo"} else "same"
                count[result] += table == "tasks"
        return count

    # Sync

    def request(self) -> dict[str, Any]:
        """`sent` stays here: the rows as they were when they were sent."""
        if not self.cursor:
            self.reading = True  # first find out what the server has, then send only what it lacks
        sent = {} if self.reading else {(t, i): self.rows[t][i] for t in self.tables for i in sorted(self.dirty[t])}
        return {"cursor": self.cursor, "sent": sent, "at": self.now()}

    def start_over(self) -> None:
        """Every row is compared with the server anew."""
        self.cursor = ""
        for t, rows in self.rows.items():
            self.dirty[t] |= rows.keys()
            for id in rows:
                rows[id] = rows[id] | {"rev": -1 if rows[id].get("rev") else 0}

    def take(self, request: dict[str, Any], reply: dict[str, Any]) -> None:
        """`items` are (table, revision, row), and `accepted` is {(table, id): revision}."""
        if request["cursor"] != self.cursor:
            return  # another process has synced in the meantime
        if reply["reset"]:
            self.start_over()
        for (t, id), rev in reply["accepted"].items():
            before, now = request["sent"][t, id], self.rows[t][id]
            now = {k: v for k, v in now.items() if k != "base"} | {"rev": rev}
            if now["updated_at"] == before["updated_at"]:
                self.dirty[t].discard(id)
                now = wire(now) | {"rev": rev}
            elif "note" in now and version(now) != version(before):
                # The note that has just been accepted is what the next edit started from.
                now["base"] = {"note": before.get("note", ""), "at": stamp(before, "note")}
            self.rows[t][id] = now
        for t, rev, row in reply["items"]:
            id, remote = row["id"], row | {"rev": rev}
            local = self.rows[t].get(id)
            if local and local.get("rev", 0) >= rev:
                continue
            edited = id in self.dirty[t]
            # Later versions never have earlier stamps. If this one has, the server has given out an old version as a new one.
            old = local is not None and not edited and remote["updated_at"] < local["updated_at"]
            if local and (edited or old):
                merged = merge_rows(local, remote, linear=not old and local.get("rev", 0) > 0, copied=old or local.get("rev", 0) < 0 and rev <= reply["copy"])
                if wire(merged) != wire(remote):
                    self.rows[t][id] = merged
                    self.dirty[t].add(id)
                    continue
            self.dirty[t].discard(id)
            self.rows[t][id] = remote
        self.cursor = reply["cursor"]
        self.reading = reply["more"] and (self.reading or reply["reset"])
        # The server looked at its clock at some moment between the request and the answer, and nobody knows when. So a slow
        # answer changes nothing as long as the difference known so far is possible.
        now, server = self.now(), min(reply["now"], LATEST)
        self.difference[0] = max(server - now, min(server - min(request["at"], now), self.ahead))

    def settle(self) -> None:
        """After everything has been read. Gives the same result on every device that does it."""
        home = self.home()
        if home is None:
            id = named("default list")
            self.write("lists", id, {"name": "Tasks", "is_default": True, "deleted": False, "position": 0.0, "show_completed": True, "created_at": 0})
            home = self.rows["lists"][id]
        for id, r in self.rows["tasks"].items():
            old = self.rows["lists"].get(r.get("list_id"), {"deleted": True})
            if not r.get("deleted") and old.get("deleted") and not self._awaits(r):
                # The list was deleted on one device while another one added or edited a task in it.
                stamps = {f: stamp(r, f) for f in r if f not in SERVICE}
                stamps["list_id"] = max(stamps.get("list_id", 0), old.get("updated_at", 0)) + 1
                values = {k: v for k, v in r.items() if k not in SERVICE} | {"list_id": home["id"]}
                self.rows["tasks"][id] = _pack(id, values, stamps, r.get("was", [])) | {k: r[k] for k in LOCAL if k in r}
                self.dirty["tasks"].add(id)

    def _awaits(self, task: Row) -> bool:
        return False

    def pending(self) -> int:
        return sum(len(d) for d in self.dirty.values())


class Refused(Exception):
    """The server has answered, but not with what was asked for."""

    def __init__(self, status: int):
        super().__init__(status)
        self.status = status


class Store(Device):
    """A device that syncs the rows of one secret. [post] sends a JSON body to a path of the API and returns the answer, or
    raises Refused. Without a body it only asks, and with a word it speaks as somebody who has the link to a shared list. If the
    body is not JSON but bytes, it is put there."""

    LIMIT, SIZE = 300, 1_500_000  # of one request

    def __init__(self, clock, keys: Keys, post, tables: tuple[str, ...] = TABLES, path: str = "sync"):
        super().__init__(clock, tables)
        self.keys, self.post, self.path = keys, post, path
        self.others: dict[str, int] = {}  # rows on the server that are not kept here: forgotten deletions and what cannot be read
        self.newer: dict[str, tuple[str, str] | None] = {}  # names of rows that only a newer app can read, and which of the rows here they are
        self.refused: dict[tuple[str, str], int] = {}  # not accepted; tried again after the next edit
        self.held = lambda t, id: False  # rows that have to wait

    def request(self) -> dict[str, Any]:
        request = super().request()
        waiting = [(k, r) for k, r in request["sent"].items() if self._may_go(*k)]
        # A list goes after its tasks: otherwise the other devices would think that the tasks are to be kept.
        waiting.sort(key=lambda x: (x[0][0] == "lists" and x[1].get("deleted", False), self.tables.index(x[0][0])))
        items, sent, size = [], {}, 0
        for (t, id), r in waiting[:self.LIMIT]:
            if size > self.SIZE:
                break
            item = {"id": self.keys.name(t, id), "rev": max(r.get("rev", 0), 0), "data": self.keys.seal(t, r)}
            items.append(item | ({"files": needed(r)} if t == "tasks" and needed(r) else {}))
            sent[t, id] = r
            size += len(items[-1]["data"])
        return request | {"sent": sent, "items": items, "more": len(sent) < len(waiting)}

    def start_over(self) -> None:
        super().start_over()
        self.others, self.newer = {}, {}

    def digest(self) -> str:
        total = 0
        revs = {self.keys.name(t, i): r["rev"] for t, rows in self.rows.items() for i, r in rows.items() if r.get("rev", 0) > 0} | self.others
        for name, rev in revs.items():
            total += int.from_bytes(hashlib.sha256(f"{name}/{rev}".encode()).digest()[:8], "big")
        return f"{total % 2**64:016x}"

    def sync(self, check: bool = False) -> None:
        while True:
            request = self.request()
            asking = check and not request["items"]
            reply = self.post(self.path, {"protocol": 3, "key": self.keys.check, "cursor": request["cursor"], "items": request["items"], "check": asking} | request.get("tell", {}))
            keys = {self.keys.name(*k): k for k in request["sent"]}
            for name in reply["rejected"]:
                self.refused[keys[name]] = request["sent"][keys[name]]["updated_at"]
            opened = {x["id"]: self._open(x) for x in reply["items"]}
            items = [(opened[x["id"]][0], x["rev"], opened[x["id"]][1]) for x in reply["items"] if opened[x["id"]]]
            self.take(request, reply | {"items": items, "accepted": {keys[k]: v for k, v in reply["accepted"].items()}})
            for x in reply["items"]:
                self.others.pop(x["id"], None)
                self.newer.pop(x["id"], None)
                if is_newer(x["data"]):
                    self.others[x["id"]] = x["rev"]
                    self.newer[x["id"]] = self._row_of(x["id"])
                elif not opened[x["id"]]:
                    self._damaged(x["id"], x["rev"])
            if reply["more"] or request["more"] or self.reading:
                continue
            if not self._waiting():
                self.settle()
            if not self._waiting() and (asking or not check):
                if not asking or reply["digest"] == self.digest():
                    return
                check = False
                self.start_over()

    def _open(self, x: dict[str, Any]) -> tuple[str, Row] | None:
        found = self.keys.open(x["id"], x["data"])
        return found if found and found[0] in self.tables else None

    def _may_go(self, t: str, id: str) -> bool:
        return self.refused.get((t, id)) != self.rows[t][id]["updated_at"] and not self.held(t, id) and (t, id) not in self.newer.values()

    def _waiting(self) -> bool:
        return not self.cursor or any(self._may_go(t, i) for t, ids in self.dirty.items() for i in ids)

    def _damaged(self, name: str, rev: int) -> None:
        """If the row is here, it goes to the server again."""
        if row := self._row_of(name):
            t, id = row
            self.rows[t][id] |= {"rev": rev}
            self.dirty[t].add(id)
        else:
            self.others[name] = rev

    def _row_of(self, name: str) -> tuple[str, str] | None:
        return next(((t, id) for t, rows in self.rows.items() for id in rows if self.keys.name(t, id) == name), None)


class SharedList(Store):
    """The rows of one shared list. Its id is also the id of its only row in `lists`."""

    def __init__(self, clock, id: str, secret: bytes, post):
        super().__init__(clock, Keys(secret), post, SHARED, f"spaces/{id}/sync")
        self.id = id
        self.locked = False  # there is another secret, and it could not be opened: the user needs a new link
        self.me = lambda: ""  # the user in this list
        self.told: dict[str, int] = {}  # of the device: when the others were told of something for the last time, for each list

    def request(self) -> dict[str, Any]:
        request = super().request()
        worth = any(t == "tasks" and worth_telling(r, self.me(), self.told.get(self.id, 0)) for (t, _), r in request["sent"].items())
        return request | ({"tell": {"tell": True}} if worth else {})

    def take(self, request: dict[str, Any], reply: dict[str, Any]) -> None:
        if request["cursor"] == self.cursor and "tell" in request and request["sent"].keys() <= reply["accepted"].keys():
            self.told[self.id] = request["at"]
        super().take(request, reply)

    def settle(self) -> None:
        pass  # there is one list, and its tasks belong to it whatever they say

    @property
    def ready(self) -> bool:
        return bool(self.cursor) and not self.reading


def _without(row: Row, *fields: str) -> Row:
    """The row with the stamps that it had, but not with these fields and not with what is only known on this device."""
    out = {k: v for k, v in row.items() if k not in LOCAL and k not in fields and k != "stamps"}
    stamps = {f: s for f, s in row.get("stamps", {}).items() if f not in fields}
    return out | ({"stamps": stamps} if stamps else {})


def _only(row: Row, *fields: str) -> Row:
    return _pack(row["id"], {f: row[f] for f in fields if f in row}, {f: stamp(row, f) for f in fields if f in row} or {"": 0}, [])


class App(Store):
    """All that a user has on a device: the rows of the account and the shared lists.

    What the screens show comes from tasks(), lists() and steps(), and edits go through change(): they find the right place.
    """

    def __init__(self, clock, keys: Keys, post):
        super().__init__(clock, keys, post)
        self.shared: dict[str, SharedList] = {}
        self.told: dict[str, int] = {}
        # Edits of rows that have moved into a shared list on another device in the meantime. They follow the row.
        self.moving: dict[tuple[str, str], Row] = {}
        self.held = self._still_here
        # Files that are not on the server yet: id -> task, name, size, key, at and the content
        self.uploads: dict[str, Row] = {}
        self.sent: set[str] = set()  # they have arrived, and the next sync tells that they are needed

    # What the screens show

    def _live(self, t: str, id: str) -> Row | None:
        r = self.rows[t].get(id)
        return r if r and not r.get("deleted") else None

    def place(self, table: str, id: str) -> SharedList | None:
        """The shared list where this row is; None if it is a row of the account."""
        if self._live(table, id):
            return None
        if table == "lists":
            return self.shared.get(id)  # its deletion by a member does not count: they leave it instead
        return next((s for _, s in sorted(self.shared.items()) if (r := s.rows[table].get(id)) and not r.get("deleted")), None)

    def _seen(self, space: SharedList, r: Row) -> Row:
        own = self._live("own", r["id"]) or {}
        return r | {"list_id": space.id, "my_day": own.get("my_day"), "is_important": bool(own.get("is_important")), "reminder_at": own.get("reminder_at")}

    def tasks(self) -> list[Row]:
        found = {r["id"]: r for r in self.live("tasks")}
        for _, s in sorted(self.shared.items()):
            for r in s.live("tasks"):
                found.setdefault(r["id"], self._seen(s, r))  # nobody can put a row in the place of one of ours
        return sorted(found.values(), key=lambda r: (r.get("position", 0), r["id"]))

    def steps(self) -> list[Row]:
        found = {r["id"]: r for r in self.live("steps")}
        for _, s in sorted(self.shared.items()):
            for r in s.live("steps"):
                found.setdefault(r["id"], r)
        return sorted(found.values(), key=lambda r: (r.get("position", 0), r["id"]))

    def lists(self) -> list[Row]:
        found = {r["id"]: r for r in self.live("lists")}
        for id, s in self.shared.items():
            name = s.rows["lists"].get(id, {}).get("name", "")
            found.setdefault(id, {"id": id, "name": name} | {f: self.rows["spaces"][id].get(f) for f in PLACE})
        return sorted(found.values(), key=lambda r: (r.get("position", 0), r["id"]))

    def people(self, id: str) -> dict[str, str]:
        return {r["id"]: r["name"] for r in self.shared[id].live("people")}

    # Editing

    def change(self, table: str, id: str, **fields) -> None:
        """An edit of a list, a task or a step, wherever it is."""
        if table == "tasks" and "list_id" in fields and self._is_shared(fields["list_id"]) != self.place("tasks", id):
            self.move(id, fields.pop("list_id"))
        s = self.place(table, id)
        if s is None:
            if fields:
                self.write(table, id, fields)
            return
        mine = {"tasks": PERSONAL, "lists": PLACE}.get(table, ())
        personal, common = {k: v for k, v in fields.items() if k in mine}, {k: v for k, v in fields.items() if k not in mine}
        if personal:
            self.write("own", id, personal | {"deleted": False}) if table == "tasks" else self.write("spaces", id, personal)
        if common:
            s.write(table, id, common)

    def note(self, id: str, text: str, start: str) -> None:
        (self.place("tasks", id) or self).set_note(id, text, start)

    def _is_shared(self, list_id: str) -> SharedList | None:
        return None if self._live("lists", list_id) else self.shared.get(list_id)

    def new_task(self, id: str, list_id: str, **fields) -> None:
        s = self._is_shared(list_id)
        personal = {k: fields.pop(k) for k in PERSONAL if k in fields} if s else {}
        (s or self).add("tasks", id, list_id=list_id, **{"title": "", "note": "", "position": 0.0, "is_completed": False} | fields)
        if any(personal.values()):
            self.write("own", id, personal | {"deleted": False})

    def new_step(self, id: str, task_id: str, **fields) -> None:
        (self.place("tasks", task_id) or self).add("steps", id, task_id=task_id, **fields)

    def finish(self, id: str, next_id: str = "", **fields) -> None:
        """Ticks off a task. If it repeats, the next one is [next_id] with these [fields]."""
        s = self.place("tasks", id)
        if next_id:
            # The reminder and the star of a shared task are a matter of each member, see _follow().
            more = {k: v for k, v in fields.items() if k not in PERSONAL} | {"from": id, "completed_by": None} if s else fields
            (s or self).next(id, next_id, **more)
        by = {"completed_by": self.rows["spaces"][s.id].get("member")} if s else {}
        (s or self).write("tasks", id, {"is_completed": True, "completed_at": self.now()} | ({"recurrence": None} if next_id else {}) | by)
        if s:
            self._follow(s)

    # Files

    def attach(self, task: str, name: str, content: bytes, id: str | None = None, key: bytes | None = None) -> str:
        """Adds a file to a task. The others see it when it has arrived on the server, see send_files()."""
        id = id or secrets.token_hex(16)
        before = [f["at"] for f in self.files_of(task) + [f for f in self.uploads.values() if f["task"] == task]]
        at = max(self.now(), *(x + 1 for x in before)) if before else self.now()
        self.uploads[id] = {"task": task, "name": file_name(name), "size": len(content), "key": _url(key or secrets.token_bytes(32)), "at": at, "content": content}
        return id

    def files_of(self, task: str) -> list[Row]:
        return next((files(t) for t in self.tasks() if t["id"] == task), [])

    def detach(self, task: str, id: str) -> None:
        if id in self.uploads:
            del self.uploads[id]
            self.post(f"files/{id}/delete", {})
        else:
            self.change("tasks", task, **{FILE + id: None})

    def send_files(self) -> None:
        for id, f in list(self.uploads.items()):
            there = lambda: any(t["id"] == f["task"] for t in self.tasks())
            if not there():
                self.detach(f["task"], id)  # the task is not here any more
                continue
            have = self.post(f"files/{id}", {"size": file_length(f["size"])})["have"]
            for n in (n for n, x in enumerate(have) if x == "0"):
                self.post(f"files/{id}/{n}", seal_part(_unurl(f["key"]), id, f["content"], n))
            if id in self.uploads and there():
                self.change("tasks", f["task"], **{FILE + id: {k: f[k] for k in ("name", "size", "key", "at")}})
                del self.uploads[id]
                self.sent.add(id)

    def fetch_file(self, task: str, id: str) -> bytes:
        f = next(x for x in self.files_of(task) if x["id"] == id)
        out = b""
        for n in range(-(-file_length(f["size"]) // PART)):
            part = open_part(_unurl(f["key"]), id, f["size"], n, self.post(f"files/{id}/{n}", None))
            if part is None:
                raise ValueError("the file is damaged")
            out += part
        return out

    # Moving between the account and shared lists

    def _bring_in(self, target: Store, table: str, row: Row, **fields) -> None:
        """Puts a row into another store, with the times of its fields and the history of its note."""
        row = _without(row, "moved") | {"deleted": False}
        old = target.rows[table].get(row["id"])
        if old is None:
            target.rows[table][row["id"]] = edited(row, fields | {"deleted": False}, max(target.now() + target.ahead, row["updated_at"] + 1))
            target.dirty[table].add(row["id"])
        elif not old.get("deleted"):
            self._follow_row(target, table, row)  # another device has brought it already
        else:
            target.write(table, row["id"], {k: v for k, v in row.items() if k not in SERVICE} | fields | ({"moved": None} if "moved" in old else {}))

    def _keep_own(self, row: Row) -> None:
        """My Day, the star and the reminder of a task that goes into a shared list, with the times when they were set."""
        if row["id"] in self.rows["own"]:
            self.write("own", row["id"], {f: row.get(f) for f in PERSONAL} | {"deleted": False})
        elif any(row.get(f) for f in PERSONAL):
            self.rows["own"][row["id"]] = _only(row, *PERSONAL)
            self.dirty["own"].add(row["id"])

    def move(self, id: str, list_id: str) -> None:
        """Moves a task with its steps into the list of another store."""
        source, target = self.place("tasks", id) or self, self._is_shared(list_id) or self
        row, gone = source.rows["tasks"][id], {"deleted": True} | ({"moved": target.id} if source is self else {})
        if source is self:
            self._keep_own(row)
            row = _without(row, *PERSONAL)
        elif target is self:
            row = self._seen(source, row)
            if self._live("own", id):
                self.write("own", id, {"deleted": True})
        self._bring_in(target, "tasks", row, list_id=list_id)
        source.write("tasks", id, gone)
        for step in [r for r in source.live("steps") if r.get("task_id") == id]:
            self._bring_in(target, "steps", step)
            source.write("steps", step["id"], gone)

    def _still_here(self, t: str, id: str) -> bool:
        return self._moves(self, t, id)

    def _moves(self, source: Store, t: str, id: str) -> bool:
        """A row leaves its old place only after it has arrived at the new one. Otherwise it would be nowhere if this device broke
        down in between."""
        if t not in SHARED or not source.rows[t][id].get("deleted"):
            return False
        return any(o is not source and id in o.dirty.get(t, ()) and not o.rows[t][id].get("deleted") for o in (self, *self.shared.values()))

    def take(self, request: dict[str, Any], reply: dict[str, Any]) -> None:
        # Edits that lose against the move of their row: those made here, and those that others have sent before this device sent the move.
        late = {(t, id): r for t in ("lists", "tasks", "steps") for id in self.dirty[t] if not (r := self.rows[t][id]).get("deleted")}
        late |= {(t, r["id"]): r for t, _, r in reply["items"] if t in ("lists", "tasks", "steps") and not r.get("deleted") and self.rows[t].get(r["id"], {}).get("moved")}
        super().take(request, reply)
        for (t, id), r in late.items():
            now = self.rows[t][id]
            if now.get("deleted") and now.get("moved"):
                self.moving[t, id] = merge_rows(self.moving[t, id], r | {"rev": 0}, False) if (t, id) in self.moving else r

    def _join_late(self) -> None:
        """What another device has edited or added here without knowing yet that the list is shared goes there, too."""
        for t in ("lists", "tasks", "steps"):
            for r in self.live(t):
                if r.get("moved") and r["moved"] in self.shared:  # an edit that is later than the move has brought it back
                    self.moving[t, r["id"]] = r
                    self.write(t, r["id"], {"deleted": True})
        for r in self.live("tasks"):
            s = self.shared.get(self.rows["lists"].get(r.get("list_id"), {}).get("moved"))
            if s and s.ready and not self._live("lists", r["list_id"]):
                self.move(r["id"], s.id)
        for r in self.live("steps"):
            s = self.shared.get(self.rows["tasks"].get(r.get("task_id"), {}).get("moved"))
            if s and s.ready and not self._live("tasks", r["task_id"]):
                self._bring_in(s, "steps", r)
                self.write("steps", r["id"], {"deleted": True, "moved": s.id})
        for (t, id), r in list(self.moving.items()):
            to = self.rows[t][id].get("moved")
            s = self.shared.get(to)
            if s and s.ready:
                self._follow_row(s, t, r)
            if s and s.ready or not self._live("spaces", to or ""):
                del self.moving[t, id]

    def _follow_row(self, target: Store, t: str, r: Row) -> None:
        """Joins an edit that was made in the old place with the row in the new one."""
        if t == "lists":
            r = _only(r, "name")
        there = target.rows[t].get(r["id"])
        if there is None:
            return self._bring_in(target, t, _without(r, *PERSONAL) if target is not self else r, **({"list_id": target.id} if t == "tasks" and target is not self else {}))
        if t == "tasks" and target is not self:
            own = self.rows["own"].get(r["id"])
            if own is None:
                self._keep_own(r)
            elif wire(mine := merge_rows(_only(r, *PERSONAL), own | {"rev": own.get("rev", 0)}, False)) != wire(own):
                self.rows["own"][r["id"]] = mine
                self.dirty["own"].add(r["id"])
        local = _without(r, "moved", "list_id", "deleted", "rev", *(PERSONAL if target is not self else ())) | ({"base": r["base"]} if "base" in r else {})
        merged = merge_rows(local, there | {"rev": there.get("rev", 0)}, False)
        if "base" in there:
            merged["base"] = there["base"]
        if wire(merged) != wire(there):
            target.rows[t][r["id"]] = merged
            target.dirty[t].add(r["id"])

    def _follow(self, s: SharedList) -> None:
        """When a repeating task is finished, by whomever, the star and the reminder go on with the next one."""
        for r in s.live("tasks"):
            old, mine = s.rows["tasks"].get(r.get("from")), self._live("own", r.get("from") or "")
            if old and mine and r["id"] not in self.rows["own"] and old.get("is_completed") and (mine.get("is_important") or mine.get("reminder_at")):
                at = mine.get("reminder_at")
                days = (_day(r.get("due_date")) - _day(old.get("due_date"))) if r.get("due_date") and old.get("due_date") else 0
                self.write("own", r["id"], {"my_day": None, "is_important": mine.get("is_important", False), "reminder_at": at and at + days * 86_400_000, "deleted": False})

    def settle(self) -> None:
        self._join_late()
        super().settle()

    def _awaits(self, task: Row) -> bool:
        """Its list is shared: it follows the list as soon as that is here."""
        return self._live("spaces", self.rows["lists"].get(task.get("list_id"), {}).get("moved") or "") is not None

    # Sharing. All this needs a connection.

    def _space(self, id: str, action: str, **body) -> dict[str, Any]:
        return self.post(f"spaces/{id}/{action}", body)

    def _enter(self, id: str, secret: bytes, fields: Row) -> SharedList:
        old = self.rows["spaces"].get(id)
        self.write("spaces", id, ({} if old else {"created_at": self.now()}) | {"deleted": False, "done": False, "secret": secret.hex()} | fields)
        if s := self.shared.get(id):
            s.keys, s.locked = Keys(secret), False  # with a new link: what has not been sent yet goes with the new secret
            s.start_over()
            return s
        return self._store(id, secret)

    def _store(self, id: str, secret: bytes) -> SharedList:
        s = self.shared[id] = SharedList(self.now, id, secret, self.post)
        s.held, s.difference = lambda t, i: self._moves(s, t, i), self.difference
        s.me, s.told = lambda: self.rows["spaces"].get(id, {}).get("member", ""), self.told
        return s

    def share(self, id: str, name: str, secret: bytes | None = None, member: str | None = None, pair: tuple[str, str] | None = None) -> None:
        """The list [id] is shared from now on. [name] is what the others see of the user."""
        self.sync()
        if id in self.shared:
            return  # another device of the user was faster
        secret, member, (private, public) = secret or new_secret(), member or secrets.token_hex(16), pair or new_pair()
        row, epoch = self._live("lists", id), self.rows["spaces"].get(id, {}).get("epoch", 0) + 1
        if row is None or row.get("is_default"):
            raise ValueError("only a list of one's own can be shared, and not the default one")
        keys = Keys(secret)
        row = _without(row, "is_default", "moved")
        shared, card = _without(row, *PLACE), self._card(member, name, public)
        self.post("spaces", {"id": id, "key": keys.check, "epoch": epoch, "word": keys.word, "member": member, "items": _first(keys, [card], shared)})
        s = self._enter(id, secret, {"epoch": epoch, "member": member, "private": private, "public": public, "keeper": member, "keeper_key": public, "owner": True} | {f: row.get(f) for f in PLACE})
        s.rows["people"][member] = card
        s.dirty["people"].add(member)
        self._bring_in(s, "lists", shared)
        self.write("lists", id, {"deleted": True, "moved": id})
        for t in [r["id"] for r in self.live("tasks") if r.get("list_id") == id]:
            self.move(t, id)
        self.sync()

    def link(self, id: str, web: str) -> str:
        return link(web, id, self.shared[id].keys.secret)

    def join(self, text: str, name: str, member: str | None = None, pair: tuple[str, str] | None = None) -> str | None:
        """Returns the list, or None if the text is not a link."""
        found = read_link(text)
        if found is None:
            return None
        id, secret = found
        self.sync()
        if id in self.shared and not self.shared[id].locked:
            return id
        if self._live("lists", id):
            raise ValueError("this is a list of the account")
        member, (private, public) = member or secrets.token_hex(16), pair or new_pair()
        # First only as a visitor: so the user can see what it is, and the key of the owner is known before anybody can change it.
        look = visit(self.now, lambda word: lambda path, body: self.post(path, body, word), text)
        look.sync()
        card = self._card(member, name, public)
        info = self._space(id, "join", word=Keys(secret).word, member=member, items=_first(Keys(secret), [card]))
        bottom = max([r.get("position") or 0 for r in self.lists()], default=0) + 1
        # Whose new secrets are to be trusted from now on
        keeper = {"keeper": info["owner"], "keeper_key": public if info["owner"] == member else look.rows["people"].get(info["owner"], {}).get("key", "")}
        s = self._enter(id, secret, {"epoch": info["epoch"], "member": member, "private": private, "public": public, "owner": info["owner"] == member, "position": bottom, "show_completed": True} | keeper)
        for t in SHARED:
            s.rows[t] = look.rows[t] | s.rows[t]
        s.rows["people"][member] = card
        s.dirty["people"].add(member)
        self.sync()
        return id

    def _card(self, member: str, name: str, public: str) -> Row:
        at = self.now() + self.ahead
        return {"id": member, "name": name, "key": public, "deleted": False, "created_at": at, "updated_at": at}

    def members(self, id: str) -> dict[str, Any]:
        """Who the server says has access, with the names from the list."""
        info, people = self.post(f"spaces/{id}", None), self.shared[id].rows["people"]
        return info | {"names": {m: people.get(m, {}).get("name", "") for m in info["members"]}}

    def remove(self, id: str, *who: str, secret: bytes | None = None) -> None:
        """Takes the list away from these members, and gives the others a new secret. Without a name only the link changes."""
        self.sync()
        s, mine, info = self.shared[id], self.rows["spaces"][id], self.post(f"spaces/{id}", None)
        secret = secret or new_secret()
        self._replace_key(s, info, secret, max(info["epoch"], mine["epoch"]) + 1, [m for m in info["members"] if m in who])
        self.sync()

    def _replace_key(self, s: SharedList, info: dict[str, Any], secret: bytes, epoch: int, remove: list[str]) -> None:
        mine, people, keys = self.rows["spaces"][s.id], s.rows["people"], Keys(secret)
        envelopes = {}
        for m in info["members"]:
            public = mine["public"] if m == mine["member"] else people.get(m, {}).get("key")
            if m not in remove and public:
                try:
                    envelopes[m] = seal_key(mine["private"], public, s.id, secret)
                except ValueError:
                    pass  # not a key: this member needs a new link
        items = _first(keys, [r for r in s.live("people") if r["id"] not in remove], s.rows["lists"][s.id])
        self._space(s.id, "key", key=keys.check, epoch=epoch, word=keys.word, replaces=info["key"], envelopes=envelopes, remove=remove, items=items)
        for m in remove:
            s.write("people", m, {"deleted": True})
        self._new_secret(s, secret, epoch)

    def _new_secret(self, s: SharedList, secret: bytes, epoch: int) -> None:
        if self.rows["spaces"][s.id].get("secret") != secret.hex():
            self.write("spaces", s.id, {"secret": secret.hex(), "epoch": epoch})
        s.keys, s.locked = Keys(secret), False
        s.start_over()

    def leave(self, id: str) -> None:
        """The owner stops sharing: the list is a list of the account again, and the others lose it."""
        self.sync()
        s, mine = self.shared[id], self.rows["spaces"][id]
        if mine["owner"]:
            row = s.rows["lists"][id]
            self._bring_in(self, "lists", row, **{f: mine.get(f) for f in PLACE})
            for t in [r["id"] for r in s.live("tasks")]:
                self.move(t, id)
        else:
            s.write("people", mine["member"], {"deleted": True})
            s.sync()
        self._forget(id)
        self.sync()

    def _forget(self, id: str, done: bool = False) -> None:
        for r in self.live("own"):
            if r["id"] in self.shared[id].rows["tasks"]:
                self.write("own", r["id"], {"deleted": True})
        self.write("spaces", id, {"deleted": True, "done": done})
        del self.shared[id]

    # Sync

    def sync(self, check: bool = False) -> None:
        while True:
            super().sync(check)
            self._open_spaces()
            for id, r in sorted(self.rows["spaces"].items()):
                if r.get("deleted") and not r.get("done", True):
                    self._space(id, "leave")
                    self.write("spaces", id, {"done": True})
            synced = [s for _, s in sorted(self.shared.items()) if self._sync_space(s, check)]
            for s in synced:
                self._follow(s)
            self._join_late()
            check = False
            if not self._waiting() and not any(s._waiting() for s in synced):
                break
        # Somebody has deleted the task while the file was on its way.
        for id in self.sent - {f["id"] for t in self.tasks() for f in files(t)}:
            self.post(f"files/{id}/delete", {})
        self.sent.clear()

    def _open_spaces(self) -> None:
        """Other devices of the user may have joined, left or got a new secret."""
        for id, r in sorted(self.rows["spaces"].items()):
            s = self.shared.get(id)
            if r.get("deleted"):
                if s:
                    for t in ("tasks", "steps"):
                        for i in s.dirty[t]:
                            if self._live(t, i) and not s.rows[t][i].get("deleted"):
                                self._follow_row(self, t, s.rows[t][i])  # sharing was stopped: the list is in the account again
                    del self.shared[id]
            elif s is None:
                self._store(id, bytes.fromhex(r["secret"]))
            elif s.keys.secret.hex() != r["secret"]:
                self._new_secret(s, bytes.fromhex(r["secret"]), r["epoch"])

    def _sync_space(self, s: SharedList, check: bool) -> bool:
        for _ in range(4):
            try:
                s.sync(check)
                return True
            except Refused as e:
                if e.status == 410:
                    self._forget(s.id, done=True)
                    return False
                if e.status not in (404, 409) or not self._repair(s, e.status):
                    return False
        return False

    def _repair(self, s: SharedList, status: int) -> bool:
        """The server does not know the list or the member, or it has another key. True if it is worth trying again."""
        mine = self.rows["spaces"][s.id]
        me = (s.rows["people"].get(mine["member"]) or self._card(mine["member"], "", mine["public"])) | {"deleted": False}
        shared = s.rows["lists"].get(s.id)  # without it this device has never seen the list, and another one has to make it again
        about = {"id": s.id, "member": mine["member"], "key": s.keys.check, "epoch": mine["epoch"], "word": s.keys.word}
        if status == 404:
            # It was restored from a copy that is older than the list or than the member.
            try:
                if mine["owner"] and not shared:
                    return False
                if mine["owner"]:
                    self.post("spaces", about | {"items": _first(s.keys, [me], shared)})
                else:
                    self._space(s.id, "join", word=s.keys.word, member=mine["member"], items=_first(s.keys, [me]))
            except Refused:
                return False  # the owner has to be first; until then the list stays as it is
            s.start_over()
            return True
        info = self.post(f"spaces/{s.id}", None)
        if info["key"] == s.keys.check:
            return True
        if info["epoch"] < mine["epoch"]:  # the copy is older than the present key
            if mine["owner"] and shared:
                self._replace_key(s, info, s.keys.secret, mine["epoch"], [m for m in info["members"] if s.rows["people"].get(m, {}).get("deleted")])
            return bool(mine["owner"] and shared)
        sealer = mine["keeper_key"] if info["sealer"] == mine["keeper"] else s.rows["people"].get(info["sealer"], {}).get("key", "")
        secret = info["envelope"] and open_key(mine["private"], sealer, s.id, info["key"], info["envelope"])
        if not secret:
            try:
                # Two devices of the owner have begun to share the list at the same moment, and nothing is in it yet.
                s.locked = not (mine["owner"] and shared and not info["envelope"] and self.post("spaces", about | {"items": _first(s.keys, [me], shared)}))
            except Refused:
                s.locked = True
            return not s.locked
        self._new_secret(s, secret, info["epoch"])
        return True


def _first(keys: Keys, people: list[Row], shared: Row | None = None) -> list[dict[str, Any]]:
    """The rows that go together with a request, so that nobody ever sees the list without them."""
    rows = [("people", r) for r in people] + ([("lists", shared)] if shared else [])
    return [{"id": keys.name(t, r["id"]), "rev": 0, "data": keys.seal(t, r)} for t, r in rows]


def _day(iso: str) -> int:
    from datetime import date
    return date.fromisoformat(iso).toordinal()


def visit(clock, get_and_post, text: str) -> SharedList | None:
    """Somebody who only has the link and no account: they see the list and cannot change it. Call sync() on the result."""
    found = read_link(text)
    return SharedList(clock, *found, get_and_post(Keys(found[1]).word)) if found else None


def connect(clock, post, secret: bytes | None = None) -> App | None:
    """The first device of an account makes the key; None if another one has, and [secret] is not the right one."""
    known = post("key", {})["check"]
    keys = Keys(secret or new_secret())
    if known is None:
        known = post("key", {"check": keys.check})["check"]
    return App(clock, keys, post) if known == keys.check else None
