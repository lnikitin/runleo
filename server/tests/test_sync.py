"""Protocol 2: merging, cursors, rows that are not accepted, waiting for changes."""

import json
import random
import sqlite3
import threading
import time
from pathlib import Path

import pytest
from test_server import NOW, client, login  # noqa: F401

from app import auth, db, main, sync as sync_mod
from app.merge import join_text, merge, merge_text

RULES = json.loads((Path(__file__).parents[2] / "tests/rules.json").read_text(encoding="utf-8"))


def state(row):
    values = {k: v for k, v in row.items() if k not in ("id", "updated_at", "stamps")}
    return values, {f: row.get("stamps", {}).get(f, row["updated_at"]) for f in values}


@pytest.mark.parametrize("case", RULES["merge"], ids=lambda c: c["name"])
def test_merge(case):
    a, b, result = state(case["a"]), state(case["b"]), state(case["result"])
    assert merge(a, b) == merge(b, a) == result
    assert merge(result, a) == merge(result, b) == result  # late and repeated versions change nothing


def test_merge_does_not_depend_on_the_order():
    rnd = random.Random(1)
    for _ in range(300):
        versions = [({"title": rnd.choice("abc"), "note": "", "position": float(rnd.randrange(3)), "deleted": rnd.randrange(2)},
                     {f: rnd.randrange(6) for f in ("title", "note", "position", "deleted")}) for _ in range(4)]
        results = []
        for _ in range(4):
            rnd.shuffle(versions)
            total = versions[0]
            for v in versions[1:]:
                total = merge(total, v)
            results.append(total)
        assert all(r[0] == results[0][0] for r in results)


@pytest.mark.parametrize("case", RULES["notes"])
def test_merge_text(case):
    merged = merge_text(case["base"], case["ours"], case["theirs"])
    assert merged == case["result"]
    assert merge_text(case["base"], merged, case["theirs"]) == merged  # the answer was lost and the request came again


def sync(c, h, cursor="", check=False, **changes):
    r = c.post("/api/sync", headers=h, json={"protocol": 2, "cursor": cursor, "changes": changes, "check": check})
    assert r.status_code == 200, r.text
    return r.json()


def task(id="t1", at=NOW, **kw):
    return {"id": id, "list_id": "l", "title": "Task", "note": "", "updated_at": at, **kw}


def one(reply, id="t1", table="tasks"):
    return next(r for r in reply["changes"][table] if r["id"] == id)


def test_two_devices_edit_one_task(client):  # noqa: F811
    a, b = login(client), login(client)
    first = sync(client, a, tasks=[task()])
    old = {f: NOW for f in ("title", "note", "is_important", "due_date", "deleted")}
    sync(client, a, first["cursor"], tasks=[task(at=NOW + 10, title="renamed", stamps={f: s for f, s in old.items() if f != "title"})])
    r = sync(client, b, first["cursor"], tasks=[task(at=NOW + 5, is_important=True, stamps={f: s for f, s in old.items() if f != "is_important"})])
    assert (one(r)["title"], one(r)["is_important"]) == ("renamed", True)
    again = sync(client, a, r["cursor"], tasks=[one(r)])
    assert again["cursor"] == r["cursor"]  # nothing new, the other devices are not bothered
    assert one(again) == one(r)


def test_note_edited_in_two_places(client):  # noqa: F811
    h = login(client)
    cursor = sync(client, h, tasks=[task(note="milk")])["cursor"]
    base = {"note": "milk"}
    sync(client, h, cursor, tasks=[task(at=NOW + 10, note="milk\nbread", base=base)])
    late = task(at=NOW + 5, note="milk\ntea", base=base)
    for _ in range(3):  # the answers were lost
        r = sync(client, h, cursor, tasks=[late])
    assert one(r)["note"] == "milk\nbread\ntea"
    r = sync(client, h, r["cursor"], tasks=[task(at=NOW + 50, note="", base={"note": "milk\nbread\ntea"})])
    assert one(r)["note"] == ""
    # An older edit of a text that has become the same again is still an edit.
    r = sync(client, h, r["cursor"], tasks=[task(at=NOW + 20, note="eggs", base={"note": ""})])
    assert one(r)["note"] == "eggs" and one(r)["updated_at"] > NOW + 50


def test_next_task_made_on_two_devices(client):  # noqa: F811
    h = login(client)
    sync(client, h, tasks=[task(note="milk", base={"own": True})])
    r = sync(client, h, tasks=[task(at=NOW - 9, note="milk\nbread", base={"own": True})])
    assert one(r)["note"] == "milk\nbread"
    assert join_text("a\nb\nc", "a\nx\nc\nd") == "a\nb\nx\nc\nd"
    assert join_text("", "a") == join_text("a", "") == "a"


def test_notes_after_a_restore(client):  # noqa: F811
    """Every device brings back the lines that the restored server lacks, whichever of them comes first."""
    a, b = login(client), login(client)
    old = sync(client, a, tasks=[task("t1", note="milk"), task("t2", note="one\ntwo")])["cursor"]
    copy = sqlite3.connect(":memory:")
    conn = db.connect()
    db.copy_to(conn, copy)
    cursor = sync(client, a, old, tasks=[task("t1", NOW + 10, note="milk\nbread", base={"note": "milk"})])["cursor"]
    sync(client, b, old, tasks=[task("t1", NOW + 20, note="milk\ntea", base={"note": "milk"})])  # the answer gets lost
    copy.backup(conn)
    db._migrate(conn)
    r = sync(client, b, old, tasks=[task("t1", NOW + 20, note="milk\ntea", base={"note": "milk"})])
    assert not r["reset"] and one(r)["note"] == "milk\ntea"
    r = sync(client, a, cursor)
    assert r["reset"]
    r = sync(client, a, r["cursor"], tasks=[task("t1", NOW + 10, note="milk\nbread", base={"lost": True}),
                                            task("t2", NOW - 5, note="one", base={"lost": True})])
    assert one(r)["note"] == "milk\ntea\nbread"
    assert one(r, "t2")["note"] == "one\ntwo"  # older than the copy


def test_bad_rows_do_not_stop_the_others(client, monkeypatch):  # noqa: F811
    h = login(client)
    r = sync(client, h, tasks=[task("ok"), task("bad", title=5), {"id": 7}, "?", task("ok2")])
    assert {t["id"] for t in r["changes"]["tasks"]} == {"ok", "ok2"}
    assert [x["id"] for x in r["rejected"]] == ["bad", 7, None]
    monkeypatch.setattr(sync_mod, "MAX_ITEMS", 3)
    r = sync(client, h, tasks=[task("more"), task("ok", NOW + 1, title="edited"), task("ok2", NOW + 1, deleted=True), task("now fits")])
    assert [(x["id"], x["reason"]) for x in r["rejected"]] == [("more", "limit")]
    assert one(r, "ok")["title"] == "edited" and one(r, "now fits")
    conn = db.connect()
    auth.create_user(conn, "other", "password2")
    r = sync(client, login(client, "other", "password2"), tasks=[task("ok", NOW + 9)])
    assert r["rejected"][0]["id"] == "ok" and r["changes"]["tasks"] == []


def test_pages(client, monkeypatch):  # noqa: F811
    monkeypatch.setattr(sync_mod, "PAGE", 10)
    a, b = login(client), login(client)
    sync(client, a, tasks=[task(f"t{i}") for i in range(35)])
    seen, cursor, pages = set(), "", 0
    while True:
        r = sync(client, b, cursor)
        seen |= {t["id"] for t in r["changes"]["tasks"]}
        cursor, pages = r["cursor"], pages + 1
        if not r["more"]:
            break
        assert not r["reset"]
    assert len(seen) == 35 and pages == 4


def test_restored_from_a_copy(client):  # noqa: F811
    h = login(client)
    sync(client, h, tasks=[task("before")])
    copy = db.connect()
    rows = [tuple(r) for r in copy.execute("SELECT * FROM history")]
    rev = db.current_rev(copy)
    cursor = sync(client, h, tasks=[task("after")])["cursor"]
    # What a copy does: the same numbers are given out again to other changes.
    copy.execute("DELETE FROM tasks WHERE id = 'after'")
    copy.execute("DELETE FROM history")
    copy.executemany("INSERT INTO history VALUES (?, ?, ?)", rows)
    copy.execute("UPDATE counter SET rev = ?", (rev,))
    sync(client, h, tasks=[task("x"), task("y"), task("z")])
    r = sync(client, h, cursor)
    assert r["reset"] and {t["id"] for t in r["changes"]["tasks"]} == {"before", "x", "y", "z"}
    assert sync(client, h, "nonsense")["reset"]
    assert not sync(client, h, r["cursor"])["reset"]


def test_task_added_to_a_deleted_list(client):  # noqa: F811
    a, b = login(client), login(client)
    home = sync(client, a)["changes"]["lists"][0]["id"]
    new = {"id": "l1", "name": "Trip", "updated_at": NOW}
    cursor = sync(client, a, lists=[new], tasks=[task("known", list_id="l1")])["cursor"]
    sync(client, b, cursor, tasks=[task("unknown", list_id="l1")])
    r = sync(client, a, cursor, tasks=[task("known", NOW + 9, list_id="l1", deleted=True)], lists=[{**new, "deleted": True, "updated_at": NOW + 9}])
    assert one(r, "unknown")["list_id"] == home and not one(r, "unknown")["deleted"]
    assert one(r, "known")["deleted"]


def test_digest(client):  # noqa: F811
    h = login(client)
    r = sync(client, h, check=True, tasks=[task()])
    assert len(r["digest"]) == 16
    r2 = sync(client, h, r["cursor"], check=True, tasks=[task(at=NOW + 5, stamps={"title": NOW})])
    assert r2["digest"] != r["digest"]
    conn = db.connect()
    user = auth.find_user(conn, "lev")["id"]
    for t in sync_mod.TABLES:
        conn.execute(f"DELETE FROM {t}")
    for t in ("tasks", "lists"):
        for row in RULES["digest"][t]:
            conn.execute(f"INSERT INTO {t} (id, user_id, {'list_id, ' if t == 'tasks' else ''}updated_at, stamps, deleted, rev) VALUES (?, ?, {'?, ' if t == 'tasks' else ''}?, ?, ?, 1)",
                         (row["id"], user, *(["l"] if t == "tasks" else []), row["updated_at"], json.dumps(row.get("stamps", {})), row["deleted"]))
    assert sync_mod.digest(conn, user) == RULES["digest"]["sum"]


def test_wait(client):  # noqa: F811
    a, b = login(client), login(client)
    rev = int(sync(client, a)["cursor"].split(".")[0])
    assert client.get("/api/wait", params={"rev": rev - 1}, headers=a).json() == {"rev": rev}  # at once
    assert client.get("/api/wait", params={"rev": rev}).status_code == 401
    answer = {}

    def listen():
        r = client.get("/api/wait", params={"rev": rev}, headers=a)
        answer.update(r.json(), at=time.monotonic())

    thread = threading.Thread(target=listen)
    thread.start()
    time.sleep(0.4)
    assert not answer
    sent = time.monotonic()
    sync(client, b, tasks=[task()])
    thread.join(5)
    assert answer["rev"] == rev + 1 and answer["at"] - sent < 0.5
    main.hub.notify(999)  # nobody is waiting


def test_old_apps_do_not_see_stamps(client):  # noqa: F811
    h = login(client)
    sync(client, h, tasks=[task(at=NOW + 5, stamps={"note": NOW})])
    old = client.post("/api/sync", headers=h, json={"since": 0}).json()["changes"]["tasks"][0]
    assert "stamps" not in old
    client.post("/api/sync", headers=h, json={"since": 0, "changes": {"tasks": [{**old, "note": "typed in the old app", "updated_at": NOW + 9}]}})
    assert one(sync(client, h))["note"] == "typed in the old app"
