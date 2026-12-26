"""Writes the parts of tests/rules.json that tools/runleo.py computes: keys, encryption, joined rows and notes.

Run it after a change of the rules, read the difference, and only then change the apps:  python tests/make_rules.py
"""

import base64
import json
import sys
from pathlib import Path

sys.path[:0] = [str(Path(__file__).parents[1] / "tools"), str(Path(__file__).parents[1])]

import import_ms_todo  # noqa: E402
import runleo  # noqa: E402
from fake_microsoft import account  # noqa: E402
from app import sso  # noqa: E402
from runleo import Keys, merge_rows  # noqa: E402

FILE = Path(__file__).parents[2] / "tests/rules.json"


def note(text: str, at: int) -> str:
    return runleo.version({"note": text, "updated_at": at})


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


def todo() -> dict:
    """The import from Microsoft To Do and what happens when it is repeated."""
    lists = [x for x in account() if x["id"] in ("AAA=", "BBB+/=", "CCC", "MAIL")]
    rows, look = import_ms_todo.convert(lists, "home", import_ms_todo.ZoneInfo("Asia/Manila"))
    before = next(t for t in rows["tasks"] if t["title"] == "Оплатить аренду")
    old = {"deleted": False, "todo": runleo.import_marks("tasks", before)} | before
    at = before["updated_at"]
    later = at + 5000
    here = lambda time=at + 1000, **fields: runleo.edited(old, fields, time)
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
        ("a task without marks", {k: v for k, v in here(later + 1000, title="Здесь").items() if k != "todo"}, there(reminder_at=None)),
    ]
    return {"home": "home", "zone": "Asia/Manila", "lists": lists, "rows": rows, "look": look, "marks": old["todo"],
            "again": [{"name": n, "old": o, "new": new, "fields": runleo.imported("tasks", o, new)} for n, o, new in cases]}


def identities() -> list[dict]:
    """Whose account a token of Google, Microsoft or Apple stands for, for the server in the folder cloud."""
    ours, other, oid = "11111111-2222-3333-4444-555555555555", "99999999-2222-3333-4444-555555555555", "aaaaaaaa-0000-0000-0000-000000000001"
    google = {"iss": "https://accounts.google.com", "aud": "client", "sub": "1", "exp": 4102444800, "nonce": "n", "email": "Anna@Company.com", "email_verified": True}
    apple = google | {"iss": sso.APPLE, "sub": "001.a", "email": "x@privaterelay.appleid.com", "email_verified": "true"}
    def ms(tid=ours, **more): return {"iss": f"https://login.microsoftonline.com/{tid}/v2.0", "aud": "client", "sub": "x", "tid": tid, "oid": oid, "exp": 4102444800, "nonce": "n", "email": "anna@company.com"} | more
    personal = sso.PERSONAL_TENANT
    cases = [("google", "", c) for c in (
        google, google | {"hd": "company.com"}, google | {"hd": "other.com"}, google | {"email": "a@gmail.com"}, google | {"email": "a@gmail.com", "email_verified": False},
        google | {"email": None}, google | {"iss": "https://evil.example"}, google | {"aud": "other"}, google | {"nonce": "x"}, google | {"exp": 1}, google | {"sub": ""})]
    cases += [("apple", "", c) for c in (apple, apple | {"email": "a@company.com"}, apple | {"email": ""}, apple | {"iss": "https://accounts.google.com"})]
    cases += [("microsoft", t, c) for t in (ours, "common", "consumers", "organizations") for c in (
        ms(), ms(other), ms(other, xms_edov=True), ms(personal, email="a@outlook.com"), ms(personal), ms(email=None, preferred_username="Boris@Company.com"),
        ms(other, email=None, preferred_username="anna@company.com"), ms(email="", preferred_username=""), ms(iss=f"https://login.microsoftonline.com/{other}/v2.0"), ms(oid=""))]
    out = []
    for name, tenant, claims in cases:
        case = {"provider": name, "tenant": tenant, "claims": claims}
        try:
            p = sso.identify(sso.Provider(name, "client", "", "", "", tenant), claims, "n")
            out.append(case | {"person": {"subject": p.subject, "email": p.email, "verified": p.verified, "ownsDomain": p.owns_domain, "ownsMailbox": p.owns_mailbox}})
        except sso.SsoError as e:
            out.append(case | {"error": e.code})
    return out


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


def main() -> None:
    rules = json.loads(FILE.read_text(encoding="utf-8"))
    keys = Keys(SECRETS[0])
    codes = [{"secret": s.hex(), "code": runleo.recovery_code(s)} for s in SECRETS]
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
        "codes": codes, "wrong_codes": ["", codes[0]["code"][:-1], codes[0]["code"][:-1] + "0", codes[0]["code"] + "0", codes[0]["code"].replace("4", "U"), "RUNLEO"],
        "encryption": {"secret": SECRETS[0].hex(), "check": keys.check, "rows": sealed, "foreign": foreign},
        "merge": merge,
        "notes": [{"base": b, "ours": o, "theirs": t, "result": runleo.merge_text(b, o, t)} for b, o, t in NOTES],
        "joined": [{"a": a, "b": b, "result": runleo.join_text(a, b)} for a, b in JOINED],
        "versions": [{"note": n, "at": at, "mark": note(n, at)} for n, at in (("", 0), ("a\nб", 1798131600000))],
        "digest": {"items": items, "sum": _digest(items)},
        "todo": todo(),
        "protected": [[a, runleo.protected(a)] for a in ADDRESSES],
        # A device that knows the first version gets the second one from the server as a newer one.
        "rollback": {"known": ROLLBACK[0], "older": ROLLBACK[1]},
    }
    (FILE.parent / "identities.json").write_text(json.dumps(identities(), ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    text = json.dumps(rules, ensure_ascii=False, indent=1)
    FILE.write_text(text + "\n", encoding="utf-8")


def _digest(items: list[dict]) -> str:
    app = runleo.App(lambda: 0, Keys(SECRETS[0]), None)
    app.others = {x["id"]: x["rev"] for x in items}
    return app.digest()


if __name__ == "__main__":
    main()
