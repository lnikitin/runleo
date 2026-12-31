"""Writes the parts of tests/rules.json that tools/asterleo.py computes: keys, encryption, joined rows and notes.

Run it after a change of the rules, read the difference, and only then change the apps:  python tests/make_rules.py
"""

import base64
import hashlib
import json
import os
import random
import sys
from pathlib import Path

sys.path[:0] = [str(Path(__file__).parents[1] / "tools"), str(Path(__file__).parents[1])]

import import_ms_todo  # noqa: E402
import asterleo  # noqa: E402
import marks  # noqa: E402
import sign  # noqa: E402
from fake_microsoft import account  # noqa: E402
from asterleo import Keys, merge_rows  # noqa: E402

FILE = Path(__file__).parents[2] / "tests/rules.json"


def note(text: str, at: int) -> str:
    return asterleo.version({"note": text, "updated_at": at})


def row(updated: int, rev: int = 0, stamps: dict | None = None, **fields) -> dict:
    return {"id": "t", "updated_at": updated} | ({"stamps": stamps} if stamps else {}) | ({"rev": rev} if rev else {}) | fields


ALIVE = {"title": "x", "note": "a", "deleted": False}
MERGE = [
    ("different fields", {"linear": True},
     row(20, 1, {"note": 5, "due_date": 5, "deleted": 5}, title="new", note="", due_date=None, deleted=False),
     row(30, 2, {"note": 5, "title": 5, "deleted": 5}, title="old", note="", due_date="2026-12-25", deleted=False)),
    ("the later value of one field wins", {"linear": True},
     row(20, 1, {"deleted": 5}, title="first", deleted=False), row(21, 2, {"deleted": 5}, title="second", deleted=False)),
    ("at the same moment the server wins", {"linear": True}, row(20, 1, title="here", deleted=False), row(20, 2, title="there", deleted=False)),
    ("a deletion after an edit", {"linear": True},
     row(20, 1, {"note": 5, "deleted": 5}, title="edited", note="", deleted=False), row(30, 2, {"note": 5, "title": 5}, deleted=True)),
    ("an edit after a deletion brings the task back with its texts", {"linear": True},
     row(40, 1, {"note": 5, "title": 5, "deleted": 5, "position": 5}, title="x", note="text", is_important=True, position=1.5, deleted=False),
     row(30, 2, {"note": 5, "title": 8, "is_important": 5, "position": 5}, is_important=False, position=1.5, deleted=True)),
    ("moving a task does not bring it back", {"linear": True},
     row(40, 1, {"title": 5, "deleted": 5}, title="x", position=2.5, deleted=False), row(30, 2, {"title": 5, "position": 5}, position=1.5, deleted=True)),
    ("the default list is not deleted", {"linear": True},
     row(40, 1, {"name": 5, "is_default": 5}, name="Tasks", is_default=True, deleted=True), row(30, 2, {"is_default": 5, "deleted": 5}, name="Tasks 2", is_default=True, deleted=False)),
    ("a shared list that was left does not come back when the server has heard of it", {"linear": True},
     row(40, 1, {"secret": 5, "deleted": 30}, secret="ab", deleted=True, done=True), row(30, 2, {"secret": 5}, secret="ab", deleted=True, done=False)),
    ("nor by a new key or another order", {"linear": True},
     row(40, 1, {"deleted": 5, "done": 5}, secret="cd", sort_by="due", deleted=False, done=False), row(30, 2, {"secret": 5}, secret="ab", deleted=True, done=False)),
    ("only by joining it again", {"linear": True},
     row(40, 1, secret="cd", deleted=False, done=False), row(30, 2, {"secret": 5}, secret="ab", deleted=True, done=True)),
    ("both added a file, and one was removed", {"linear": True},
     row(40, 1, {"title": 5, "deleted": 5, "file/a": 5, "file/c": 5}, title="x", deleted=False, **{"file/a": {"name": "a"}, "file/b": {"name": "b"}, "file/c": {"name": "c"}}),
     row(41, 2, {"title": 5, "deleted": 5, "file/a": 5, "file/c": 30}, title="x", deleted=False, **{"file/a": {"name": "a"}, "file/d": {"name": "d"}, "file/c": None})),
    ("a file that is added after the deletion brings the task back", {"linear": True},
     row(40, 1, {"title": 5, "deleted": 5}, title="x", deleted=False, **{"file/a": {"name": "a"}}), row(30, 2, {"title": 5}, deleted=True)),
    ("a file that was added before the deletion does not", {"linear": True},
     row(20, 1, {"title": 5, "deleted": 5}, title="x", deleted=False, **{"file/a": {"name": "a"}}), row(30, 2, {"title": 5}, deleted=True)),
    ("both added a line to the note", {"linear": True},
     row(40, 1, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nb"}, was=[note("a", 5)], base={"note": "a", "at": 5}),
     row(41, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nc"}, was=[note("a", 5)])),
    ("the server has an earlier version of our own note: the answer was lost", {"linear": True},
     row(40, 1, {"title": 5, "deleted": 5}, **ALIVE | {"note": "abc"}, was=[note("", 5), note("ab", 30)], base={"note": "", "at": 5}),
     row(30, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "ab"}, was=[note("", 5)])),
    ("the note has not been edited here", {"linear": True},
     row(40, 1, {"note": 5, "deleted": 5}, **ALIVE), row(30, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nb"})),
    ("the merged note is the one of the server, but the edit was later", {"linear": True},
     row(40, 1, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a"}, was=[note("a\nb", 5)], base={"note": "a\nb", "at": 5}),
     row(30, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a"}, was=[note("a\nb", 5)])),
    ("after a restore: the server has an older version", {"copied": True},
     row(40, -1, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nb"}), row(20, 2, {"title": 5, "deleted": 5}, **ALIVE)),
    ("after a restore: the server has a newer version", {"copied": True},
     row(20, -1, {"title": 5, "deleted": 5}, **ALIVE), row(40, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nb"})),
    ("after a restore: the note was edited here from a version that is older than the copy", {"copied": True},
     row(50, -1, {"title": 5, "deleted": 5}, **ALIVE | {"note": "b"}, was=[note("a\nb", 20)], base={"note": "a\nb", "at": 20}),
     row(40, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nb\nc"})),
    ("after a restore: both have changed the note since the copy, and nobody knows it", {},
     row(40, -1, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nb"}), row(41, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "a\nc"})),
    ("the version here is an earlier one of the server", {},
     row(20, -1, {"title": 5, "deleted": 5}, **ALIVE), row(41, 2, {"title": 5, "deleted": 5}, **ALIVE | {"note": "c"}, was=[note("a", 20), note("b", 30)])),
    ("the same version", {}, row(40, -1, {"title": 5}, **ALIVE), row(40, 2, {"title": 5}, **ALIVE)),
]
NOTES = [
    ("a\nb\nc", "a\nb\nc\nours", "a\ntheirs\nc"), ("a\nb", "a\nb\nours", "a\nb\ntheirs"), ("", "ours", "theirs"), ("", "ours\ntheirs", "theirs"),
    ("a\nb\nc", "a\nc", "a\nb\nc\nd"), ("a\nb\nc", "a\nc", "a\nB\nc"), ("a", "a\nx\ny", "a\ny"), ("one", "two", "two"),
    ("a\nb\nc\nd\ne", "A\nb\nc\nd\ne", "a\nb\nc\nd\nE"),
    ("milk\n\nbread\n\ntea", "milk\n\nbread\n\n\ntea\ncoffee", "\nmilk\n\nrye bread\n\ntea"), ("x\nx\nx\ny\nx", "x\nx\ny\nx\nx", "x\nx\nx\nx\ny"),
]
JOINED = [("a\nb\nc", "a\nx\nc\nd"), ("", "a"), ("a\nb", "a\nb"), ("x\nx\ny", "y\nx\nx"), ("one\ntwo", "three")]
SECRETS = [bytes(range(16)), bytes(16), bytes([255] * 16), bytes.fromhex("5b0f9c3a77e1420d8c6612ab90fe34d1")]


def files() -> dict:
    """How files are sealed, which names they get, and what of a row is a file"""
    key, id, nonce = bytes(range(100, 132)), "0123456789abcdef" * 2, bytes(range(12))
    content = lambda size: bytes(i * i % 251 for i in range(size))
    parts = []
    for size, n in ((0, 0), (5, 0), (1 << 14, 0), (asterleo.PART + 5, 0), (asterleo.PART + 5, 1)):
        sealed = asterleo.seal_part(key, id, content(size), n, nonce)
        parts.append({"size": size, "part": n, "length": asterleo.file_length(size), "sealed": len(sealed), "sha256": hashlib.sha256(sealed).hexdigest()})
    good = {"name": "a/b.pdf", "size": 1, "key": "A" * 43, "at": 5}
    field = lambda c: asterleo.FILE + c * 32
    row = {"id": "t", field("a"): good, field("b"): None, asterleo.FILE + "x": good, field("c"): good | {"size": -1}, field("d"): good | {"key": "?"}, field("e"): "a", field("f"): good | {"at": None}, field("0"): good | {"size": "1"},
           field("A"): good, "title": "t", "files": good}
    names = ["Счёт № 5.pdf", "../../etc/passwd", "a/b\\c:d.txt", " .bashrc ", "CON", "nul.txt", "Com1", "console.log", "invoice\u202efdp.exe", "", "...", "a\nb\0.txt", "x" * 300 + ".jpeg", "ж" * 101, "trailing. . ", "😀.png", "a.b.c",
             "no extension but.a very long ending here", ".", "x.", "a\u0085b", "tab\there"]
    sizes = (0, 1, 1024, 1025, 999 * 1024, 999 * 1024 + 1, 1 << 20, 1258291, (10 << 20) - 1, 10 << 20, 50 << 20, (105 << 20) // 2)
    imported = [{"secret": s.hex(), "source": x, "id": Keys(s).file(x)[0], "key": Keys(s).file(x)[1]} for s in SECRETS for x in ("AAMkADliMm=", "счёт/1")]
    return {"imported": imported, "key": key.hex(), "id": id, "nonce": nonce.hex(), "parts": parts, "row": row, "files": asterleo.files(row), "needed": asterleo.needed(row), "wire": [asterleo.wire(row | {"deleted": True}), asterleo.wire(row)],
            "names": [[n, asterleo.file_name(n)] for n in names], "sizes": [[n, *asterleo.size_text(n)] for n in sizes]}


def signed() -> dict:
    """What the operator signs: where the server is now, and a new version for Windows"""
    from cryptography.hazmat.primitives.asymmetric import ec
    own, spare, stranger = (ec.derive_private_key(int.from_bytes(bytes([n]) * 32, "big"), ec.SECP256R1()) for n in (11, 12, 13))
    keys = [sign.public(own), sign.public(spare)]
    old, older, new = "https://api.old.example", "https://api.older.example", "https://api.new.example"
    move = {"number": 4, "server": new, "from": [older, old]}
    line = sign.sign(own, "moved", move)
    text, mark = line.split(".")
    make = lambda **fields: sign.sign(own, "moved", move | fields)
    lines = [line, sign.sign(spare, "moved", move), f"{sign.sign(stranger, 'moved', move)}.{mark}", f" {line}\n", sign.sign(stranger, "moved", move), sign.sign(own, "update", move),
             asterleo._url(json.dumps(move | {"server": "https://evil.example"}, separators=(",", ":")).encode()) + "." + mark, text, f"{text}.", f"{text}.{mark[:-4]}", f"{text}.{mark}x", f"{text}.{'A' * 86}", "", ".", "x.y", f"{text}..{mark}",
             *(make(server=x) for x in ("http://api.new.example", "https://api.new.example/", "https://api.new.example/x", "https://me@api.new.example", "https://API.new.example", "https://api.new.example:8443", "", None)),
             make(number="5"), make(number=4.5), make(number=2**31), make(number=True), {**move}, make(**{"from": old}), make(**{"from": []}), make(more=[1])]
    lines = [x for x in lines if isinstance(x, str)] + [sign.sign(own, "moved", [move]), sign.sign(own, "moved", {})]
    moves = [{"line": x, "here": old, "number": 0} for x in lines] + [{"line": line, "here": h, "number": n} for h, n in ((older, 3), (new, 3), (new, 4), (old, 4), (old, 5), ("https://todo.example.com", 0), ("", 0))]
    found = {"version": "1.10.0", "address": "https://github.com/x/Asterleo-Setup.exe", "size": 5_000_000, "sha256": "ab" * 32}
    offer = lambda **fields: sign.sign(own, "update", found | fields)
    updates = [(offer(), v) for v in ("1.9.9", "1.10.0", "1.11.0", "2.0.0", "0.0.1")] + [
        (x, "1.0.0") for x in (offer(version="1.4"), offer(version="1.4.0-beta"), offer(version=2), offer(address="http://github.com/x"), offer(size=0), offer(size=200 << 20), offer(size="5"), offer(sha256="AB" * 32), offer(sha256="ab"),
                                sign.sign(own, "moved", found), sign.sign(stranger, "update", found), offer(more=1))]
    return {"keys": keys, "moved": [x | {"result": (r := asterleo.moved(x["line"], keys, x["here"], x["number"])) and list(r)} for x in moves],
            "updates": [{"line": x, "version": v, "result": asterleo.update(x, keys, v)} for x, v in updates]}


def todo() -> dict:
    """The import from Microsoft To Do and what happens when it is repeated."""
    lists = [x for x in account() if x["id"] in ("AAA=", "BBB+/=", "CCC", "MAIL")]
    rows, look = import_ms_todo.convert(lists, "home", import_ms_todo.ZoneInfo("Asia/Manila"))
    before = next(t for t in rows["tasks"] if t["title"] == "Оплатить аренду")
    old = {"deleted": False, "todo": asterleo.import_marks("tasks", before)} | before
    at = before["updated_at"]
    later = at + 5000
    here = lambda time=at + 1000, **fields: asterleo.edited(old, fields, time)
    there = lambda **fields: before | {"updated_at": later} | fields
    cases = [
        ("nothing new", old, before),
        ("a new time says nothing", old, there()),
        ("changed there", old, there(title="Аренда", due_date="2026-04-01", is_completed=True, completed_at=later)),
        ("changed here", here(title="Аренда и вода", note="Моё"), there()),
        ("different parts", here(title="Аренда и вода"), there(is_important=False)),
        ("the same part, here later", here(later + 1000, title="Здесь"), there(title="Там")),
        ("the same part, there later", here(title="Здесь"), there(title="Там")),
        ("both changed the note", here(later + 1000, note=before["note"] + "\nздесь"), there(note=before["note"] + "\nтам")),
        ("the recurrence goes with the date", here(due_date=None, recurrence=None), there(recurrence='{"freq":"daily","interval":1}')),
        ("another category there", old, there(categories=["Дом"])),
        ("a task without marks", {k: v for k, v in here(later + 1000, title="Здесь").items() if k != "todo"}, there(reminder_at=None)),
    ]
    return {"home": "home", "zone": "Asia/Manila", "lists": lists, "rows": rows, "look": look, "marks": old["todo"],
            "again": [{"name": n, "old": o, "new": new, "fields": asterleo.imported("tasks", o, new)} for n, o, new in cases]}


ADDRESSES = [
    "https://todo.example.com", "https://8.8.8.8", "http://todo.example.com", "http://8.8.8.8:8080", "http://192.168.1.10:8080", "http://10.0.0.5", "http://172.16.0.1", "http://172.32.0.1",
    "http://127.0.0.1:8080", "http://169.254.1.1", "http://100.64.1.2:8080", "http://100.128.1.2", "http://[::1]:8080", "http://[fd7a:115c:a1e0::1]:8080", "http://[fe80::1]", "http://[2001:db8::1]",
    "http://server:8080", "http://nas.local", "http://nas.lan:8080", "http://nas.tail1234.ts.net", "http://localhost:8080", "http://10.evil.com", "http://192.168.1.10.evil.com", "http://evil.com/.local",
    "http://3232235786", "http://nas.local@evil.com", "http://local", "ftp://nas.local", "http://", "https://", "",
]
ROLLBACK = (
    {"id": "r1", "updated_at": 1798131600000, "stamps": {"title": 1798131500000, "deleted": 1798131500000, "note": 1798131550000}, "was": ["AAECAwQF"],
     "title": "Купить билеты", "note": "Паспорт", "is_completed": True, "deleted": False},
    {"id": "r1", "updated_at": 1798131400000, "title": "Купить", "note": "", "is_completed": False, "deleted": False},
)


PEOPLE = ["Анна Петрова", "Lev", "Петя", "anna"]
MENTIONS = ["Купить краску @ан", "Купить краску @", "@", "@Петрова", "Краска  @Пет", "Lunch @AN", "Краска @Анна П", "Краска @анна петрова ", "Краска @ан сегодня", "lev@l", "Краска", "", "a@b @l", "Краска\n@l", "@ан @", "Краска @ ан", "Обед @нна"]
MEMBERS = [["a1", "09", "11"], ["07ab", "0f", "17", "1f"], [f"{i:02x}" for i in range(0, 200, 9)], [f"{i:02x}8" for i in range(0, 88, 8)], ["m1", "m2", "0"], ["ff"], []]


def main() -> None:
    rules = json.loads(FILE.read_text(encoding="utf-8"))
    keys = Keys(SECRETS[0])
    codes = [{"secret": s.hex(), "code": asterleo.recovery_code(s)} for s in SECRETS]
    task = {"id": "d076ef4e-375b-5577-99c7-945e7fe00ab3", "updated_at": 1798131600000, "stamps": {"title": 1798131500000}, "was": ["AAECAwQF"],
            "title": "Купить билеты 🎫", "note": "Паспорт\n\"кавычки\"", "is_completed": False, "due_date": None, "position": -1.5, "deleted": False}
    rows = [("tasks", task), ("lists", {"id": "l", "updated_at": 1, "deleted": True}), ("tasks", {"id": "long", "updated_at": 2, "note": "много строк\n" * 90, "deleted": False})]
    sealed = [{"table": t, "row": r, "name": keys.name(t, r["id"]), "data": keys.seal(t, r, bytes([i + 1] * 12))} for i, (t, r) in enumerate(rows)]
    name, data = sealed[0]["name"], sealed[0]["data"]
    raw = base64.b64decode(data)
    foreign = [[sealed[1]["name"], data], [name, "x"], [name, ""], [name, base64.b64encode(raw[:-1]).decode()], [name, base64.b64encode(b"\2" + raw[1:]).decode()],
               [name, Keys(SECRETS[1]).seal("tasks", task)]]
    if "encryption" in rules:
        foreign[-1] = rules["encryption"]["foreign"][-1]
    merge = [{"name": n, **how, "local": a, "remote": b, "result": merge_rows(a, b, how.get("linear", False), how.get("copied", False))} for n, how, a, b in MERGE]
    items = [{"id": keys.name("tasks", i), "rev": r} for i, r in (("t1", 1), ("t2", 2), ("t3", 1234567))]
    rules = {k: rules[k] for k in ("about", "identifiers", "recurrence")} | {
        "codes": codes, "wrong_codes": ["", codes[0]["code"][:-1], codes[0]["code"][:-1] + "0", codes[0]["code"] + "0", codes[0]["code"].replace("4", "U"), "ASTERLEO"],
        "encryption": {"secret": SECRETS[0].hex(), "check": keys.check, "rows": sealed, "foreign": foreign},
        "merge": merge,
        "notes": [{"base": b, "ours": o, "theirs": t, "result": asterleo.merge_text(b, o, t)} for b, o, t in NOTES],
        "joined": [{"a": a, "b": b, "result": asterleo.join_text(a, b)} for a, b in JOINED],
        "versions": [{"note": n, "at": at, "mark": note(n, at)} for n, at in (("", 0), ("a\nб", 1798131600000))],
        "mentions": [{"text": t, "result": asterleo.mention(t, PEOPLE)} for t in MENTIONS],
        "tones": [{"members": m, "result": asterleo.tones(m)} for m in MEMBERS],
        "files": files(),
        "marks": formatted(),
        "newer": [[x, asterleo.is_newer(x)] for x in (data, base64.b64encode(b"\2" + raw[1:]).decode(), "Ag==", "AQ==", "AA==", "", "x", "*", "AgI")],
        "signed": signed(),
        "digest": {"items": items, "sum": _digest(items)},
        "todo": todo(),
        "protected": [[a, asterleo.protected(a)] for a in ADDRESSES],
        # A device that knows the first version gets the second one from the server as a newer one.
        "shared": shared(),
        "activity": activity(),
        "rollback": {"known": ROLLBACK[0], "older": ROLLBACK[1]},
    }
    text = json.dumps(rules, ensure_ascii=False, indent=1)
    FILE.write_text(text + "\n", encoding="utf-8")


def formatted() -> dict:
    """Notes with formatting"""
    r, j = random.Random(7), marks.JOINER
    bits = ["a", "б", "1", " ", " ", "*", "**", "_", "__", "[", "]", "(", ")", "](", "# ", "- ", "1. ", "https://a.b", "www.a.b", "http", ".", ":", "\\", "🙂", "中", "\t", "•", j, "\u00a0"]
    tags = ["<b>", "</b>", "<i>", "</i>", "<u>", "</u>", "<a href='https://a.b'>", "</a>", "<ul>", "</ul>", "<ol start=3>", "</ol>", "<li>", "</li>", "<p>", "</p>", "<div>", "</div>", "<br>", "<h1>", "</h3>", "x", "y ", " ", "*", "&amp;", "&#1078;",
            "<", ">", "\n", "<pre>", "</pre>", '<span style="font-weight: bold">', '<span style="FONT-WEIGHT:normal;text-decoration:underline">', "</span>", "<!--", "-->", "- "]
    notes = ["", "Plain\nтекст", "# A\n### B\n #c\n- d\n  * e\n\t\t• f\n   3. g\n12345. h\n-i", "**a** *b* __c__ ***d*** **e *f***", "2*3*4 a * b **** ____ snake_case C:\\*.txt \\\\server", "[a **b**](https://c.d/e) [x](javascript:y) [](z) [a [b](mailto:c@d.e)",
             "See https://a.b/c_(d). Or (www.e.f/g), **https://h.i** xhttps://j.k http:// https:///", f"{j}# a {j}*b{j}* {j}https://a.b", "**a", "🙂**🙂** *中*"]
    notes += ["".join(r.choices(bits, k=r.randint(1, 12))) for _ in range(60)]
    lines = [[marks.line(r.choice(marks.KINDS), [marks.span("".join(r.choices(bits, k=r.randint(0, 5))), "".join(c for c in "biu" if r.random() < .25), r.choice(["", "", "https://a.b", "mailto:x@y.z", "https://c.d/(e)*f_", "x:y"]))
                                               for _ in range(r.randint(0, 4))], r.randint(0, 6), r.randint(0, 12000))] for _ in range(60)]
    pages = ["<html><head><meta charset=x>\r\n<style>b{}</style></head>\r\n<body>\r\n<div>One &amp; two</div>\r\n<div><br></div>\r\n<div><b>Bold</b> and&nbsp;<i>more</i></div></body></html>", "one\r\ntwo", "<b", "",
             '<p>See <a href="https://x.y/?a=1&amp;b=2">the page</a>, <A HREF=https://x.y>https://x.y</a> <a href="javascript:x">z</a></p>', "<ul><li>d<ul><li>e</li></ul></li><li><p>f</p></li><li><br></li></ul>"]
    pages.append("<p>https://a.b/c, www.d.e. xhttps://f <b>https://g.h</b></p>")
    pages += ["".join(r.choices(tags, k=r.randint(1, 16))) for _ in range(80)]
    return {"read": [{"note": n, "lines": marks.read(n), "plain": marks.plain(n), "again": marks.write(marks.read(n))} for n in notes],
            "write": [{"lines": x, "note": marks.write(x)} for x in lines], "pages": [{"page": p, "note": marks.write(marks.from_html(p))} for p in pages],
            "received": [{"given": g, "result": marks.received(*g)} for g in (["", "Buy milk", ""], ["", "One\r\ntwo\n\nthree ", ""], ["A page", "https://a.b/c", ""], ["A page", "Look: https://a.b/c", "https://a.b/c"], ["A\npage", "", "https://a.b/c"],
                                                                                 ["", "https://a.b/c", ""], ["", "", "https://a.b/c"], ["", "https://a.b/c", "https://a.b/c"], ["Same", "Same", ""], ["", "", ""])],
            "edited": [{"note": n, "lines": x, "result": marks.edited(n, x)} for n, x in ((notes[2], marks.read(notes[2])), ("* a\n\t- b\nc", [*marks.read("* a\n\t- b"), marks.line("h1", [marks.span("d")])]))]}


def activity() -> dict:
    """What another member has done, and what is worth telling the others"""
    r = random.Random(11)

    def row() -> dict:
        x = {"id": "t", "title": "Paint", "created_at": 100, "updated_at": r.choice((100, 200, 300)), "is_completed": r.random() < .4, "deleted": r.random() < .1}
        for f in ("assigned_to", "completed_by", "created_by", "assigned_by"):
            if r.random() < .8:
                x[f] = r.choice(("me", "me", "anna", "anna", "boris", None))
        if r.random() < .15:
            x["from"] = "s"
        if r.random() < .7:
            x["stamps"] = {f: r.choice((50, 100, 150, 250)) for f in ("is_completed", "assigned_to", "created_at") if r.random() < .6}
        return x

    news = [(None if r.random() < .3 else row(), row(), r.choice((0, 99, 100, 180))) for _ in range(160)]
    tells = [(row(), r.choice((0, 99, 100, 180, 260))) for _ in range(80)]
    return {"happened": [{"old": o, "new": n, "since": s, "result": asterleo.happened(o, n, "me", s)} for o, n, s in news],
            "worth": [{"row": x, "told": t, "result": asterleo.worth_telling(x, "me", t)} for x, t in tells]}


def shared() -> dict:
    """Links to shared lists and envelopes with their secrets"""
    a, b = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d", "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4e"
    web = "https://app.example.com/"
    links = [{"web": w, "id": i, "secret": s.hex(), "link": asterleo.link(w, i, s)} for w, i, s in ((web, a, SECRETS[0]), ("", b, SECRETS[1]))]
    text = links[0]["link"]
    (one, public_one), (two, public_two), (other, public_other) = (asterleo.new_pair(bytes([n]) * 32) for n in (1, 2, 3))
    secret, check = SECRETS[1], Keys(SECRETS[1]).check
    sealed = asterleo.seal_key(one, public_two, a, secret, bytes(range(12)))
    raw = base64.b64decode(sealed)
    cases = [(two, public_one, a, check, sealed), (one, public_two, a, check, sealed), (two, public_other, a, check, sealed), (other, public_one, a, check, sealed), (two, public_one, b, check, sealed),
             (two, public_one, a, Keys(SECRETS[0]).check, sealed), (two, public_one, a, check, base64.b64encode(raw[:-1] + bytes([raw[-1] ^ 1])).decode()), (two, public_one, a, check, "x"), (two, public_one, a, check, ""),
             (two, "", a, check, sealed), (two, "AAAA", a, check, sealed), (two, public_one[:-2] + "AA", a, check, sealed)]
    opened = [asterleo.open_key(*c) for c in cases]
    own = {one: public_one, two: public_two, other: public_other}
    return {"words": [{"secret": s.hex(), "word": Keys(s).word} for s in SECRETS], "links": links,
            "found": [[t, bool(asterleo.read_link(t))] for t in (text, f"Look: {text}\nBye", text.replace(f"{web}#share=", "asterleo://share/"), "", web, text[:-1], text + "x", text.replace("share=", "share=A"), text.replace("share", "chare"), text[:-4] + "AAAA")],
            "envelopes": [dict(zip(("private", "public", "list", "check", "envelope", "secret"), (*c, o and o.hex()))) | {"own": own[c[0]]} for c, o in zip(cases, opened)],
            "names": [{"table": t, "id": "x", "name": Keys(SECRETS[0]).name(t, "x")} for t in ("spaces", "own", "people")]}


def _digest(items: list[dict]) -> str:
    app = asterleo.App(lambda: 0, Keys(SECRETS[0]), None)
    app.others = {x["id"]: x["rev"] for x in items}
    return app.digest()


if __name__ == "__main__":
    if os.environ.get("PYTHONHASHSEED") != "0":  # the fields of a row stand in the same order every time
        os.execve(sys.executable, [sys.executable, *sys.argv], os.environ | {"PYTHONHASHSEED": "0"})
    main()
