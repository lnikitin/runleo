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
TABLES = ("groups", "lists", "tasks", "steps", "views")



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


class Keys:
    def __init__(self, secret: bytes):
        self.secret = secret
        self._names = self._derive("ids")
        self._rows = self._derive("rows")
        self.check = self._derive("check")[:16].hex()

    def _derive(self, purpose: str) -> bytes:
        """HKDF with SHA-256."""
        key = hmac.digest(b"asterleo", self.secret, "sha256")
        return hmac.digest(key, purpose.encode() + b"\1", "sha256")

    def name(self, table: str, id: str) -> str:
        return hmac.digest(self._names, f"{table}/{id}".encode(), "sha256")[:16].hex()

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
            return (table, row) if table in TABLES and self.name(table, row["id"]) == name else None
        except (InvalidTag, ValueError, KeyError):
            return None


# ---------- Rows ----------

LOCAL = {"rev", "base"}
SERVICE = {"id", "updated_at", "stamps", "was"} | LOCAL
# A task that was deleted on one device and edited later on another comes back. Moving it in a list is not such an edit.
SILENT = {"deleted", "position", "created_at"}
# Deleted means deleted: nothing of this is kept.
TEXTS = {"title", "name", "note", "was"}
MAX_NOTE = 100_000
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
    return {k: v for k, v in row.items() if k not in LOCAL and not (row.get("deleted") and k in TEXTS)}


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
    if values.get("deleted") and (last > stamps["deleted"] or values.get("is_default")):
        values["deleted"], stamps["deleted"] = False, max(last, stamps["deleted"])
    merged = _pack(remote["id"], values, stamps, note.get("was", [])) | {"rev": remote["rev"]}
    if note and (note["note"], note["at"]) != (remote.get("note"), stamp(remote, "note")):
        merged["base"] = {"note": remote.get("note", ""), "at": stamp(remote, "note")}
    return merged


# ---------- Import from another app ----------

# What belongs together, for each table. A repeated import looks at each of these parts on its own.
PARTS = {
    "lists": [("name",)],
    "tasks": [("title",), ("note",), ("is_completed", "completed_at"), ("is_important",), ("due_date", "recurrence"), ("reminder_at",)],
    "steps": [("title",), ("is_completed",)],
}


def _part_mark(row: Row, part: tuple[str, ...]) -> str:
    values = [row.get(f) for f in part if f != "completed_at"]
    text = "/".join("" if v is None else str(int(v)) if isinstance(v, (bool, int, float)) else v for v in values)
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

    def __init__(self, clock):
        self.now = clock
        self.rows: dict[str, dict[str, Row]] = {t: {} for t in TABLES}
        self.dirty: dict[str, set[str]] = {t: set() for t in TABLES}
        self.cursor = ""
        self.ahead = 0  # of the clock of the server
        self.reading = False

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
        sent = {} if self.reading else {(t, i): self.rows[t][i] for t in TABLES for i in sorted(self.dirty[t])}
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
        self.ahead = max(server - now, min(server - min(request["at"], now), self.ahead))

    def settle(self) -> None:
        """After everything has been read. Gives the same result on every device that does it."""
        home = self.home()
        if home is None:
            id = named("default list")
            self.write("lists", id, {"name": "Tasks", "is_default": True, "deleted": False, "position": 0.0, "show_completed": True, "created_at": 0})
            home = self.rows["lists"][id]
        for id, r in self.rows["tasks"].items():
            old = self.rows["lists"].get(r.get("list_id"), {"deleted": True})
            if not r.get("deleted") and old.get("deleted"):
                # The list was deleted on one device while another one added or edited a task in it.
                stamps = {f: stamp(r, f) for f in r if f not in SERVICE}
                stamps["list_id"] = max(stamps.get("list_id", 0), old.get("updated_at", 0)) + 1
                values = {k: v for k, v in r.items() if k not in SERVICE} | {"list_id": home["id"]}
                self.rows["tasks"][id] = _pack(id, values, stamps, r.get("was", [])) | {k: r[k] for k in LOCAL if k in r}
                self.dirty["tasks"].add(id)

    def pending(self) -> int:
        return sum(len(d) for d in self.dirty.values())


class App(Device):
    """A device that talks to a server. [post] sends a JSON body to a path of the API and returns the answer."""

    LIMIT, SIZE = 300, 1_500_000  # of one request

    def __init__(self, clock, keys: Keys, post):
        super().__init__(clock)
        self.keys, self.post = keys, post
        self.others: dict[str, int] = {}  # rows on the server that are not kept here: forgotten deletions and what cannot be read
        self.refused: dict[tuple[str, str], int] = {}  # not accepted; tried again after the next edit

    def request(self) -> dict[str, Any]:
        request = super().request()
        waiting = [(k, r) for k, r in request["sent"].items() if self.refused.get(k) != r["updated_at"]]
        # A list goes after its tasks: otherwise the other devices would think that the tasks are to be kept.
        waiting.sort(key=lambda x: (x[0][0] == "lists" and x[1].get("deleted", False), TABLES.index(x[0][0])))
        items, sent, size = [], {}, 0
        for (t, id), r in waiting[:self.LIMIT]:
            if size > self.SIZE:
                break
            items.append({"id": self.keys.name(t, id), "rev": max(r.get("rev", 0), 0), "data": self.keys.seal(t, r)})
            sent[t, id] = r
            size += len(items[-1]["data"])
        return request | {"sent": sent, "items": items, "more": len(sent) < len(waiting)}

    def start_over(self) -> None:
        super().start_over()
        self.others = {}

    def digest(self) -> str:
        total = 0
        revs = self.others | {self.keys.name(t, i): r["rev"] for t, rows in self.rows.items() for i, r in rows.items() if r.get("rev", 0) > 0}
        for name, rev in revs.items():
            total += int.from_bytes(hashlib.sha256(f"{name}/{rev}".encode()).digest()[:8], "big")
        return f"{total % 2**64:016x}"

    def sync(self, check: bool = False) -> None:
        while True:
            request = self.request()
            asking = check and not request["items"]
            reply = self.post("sync", {"protocol": 3, "key": self.keys.check, "cursor": request["cursor"], "items": request["items"], "check": asking})
            keys = {self.keys.name(*k): k for k in request["sent"]}
            for name in reply["rejected"]:
                self.refused[keys[name]] = request["sent"][keys[name]]["updated_at"]
            opened = {x["id"]: self.keys.open(x["id"], x["data"]) for x in reply["items"]}
            items = [(*opened[x["id"]][:1], x["rev"], opened[x["id"]][1]) for x in reply["items"] if opened[x["id"]]]
            self.take(request, reply | {"items": items, "accepted": {keys[k]: v for k, v in reply["accepted"].items()}})
            for x in reply["items"]:
                self.others.pop(x["id"], None)
                if not opened[x["id"]]:
                    self._damaged(x["id"], x["rev"])
            if reply["more"] or request["more"] or self.reading:
                continue
            if not self._waiting():
                self.settle()
            if not self._waiting():
                if not asking or reply["digest"] == self.digest():
                    return
                check = False
                self.start_over()

    def _waiting(self) -> bool:
        return not self.cursor or any(self.refused.get((t, i)) != self.rows[t][i]["updated_at"] for t, ids in self.dirty.items() for i in ids)

    def _damaged(self, name: str, rev: int) -> None:
        """If the row is here, it goes to the server again."""
        for t, rows in self.rows.items():
            for id, r in rows.items():
                if self.keys.name(t, id) == name:
                    rows[id] = r | {"rev": rev}
                    self.dirty[t].add(id)
                    return
        self.others[name] = rev


def connect(clock, post, secret: bytes | None = None) -> App | None:
    """The first device of an account makes the key; None if another one has, and [secret] is not the right one."""
    known = post("key", {})["check"]
    keys = Keys(secret or new_secret())
    if known is None:
        known = post("key", {"check": keys.check})["check"]
    return App(clock, keys, post) if known == keys.check else None
