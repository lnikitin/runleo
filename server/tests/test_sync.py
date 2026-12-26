"""Encryption, versions, cursors, rows that are not accepted, waiting for changes."""

import json
import random
import time
from pathlib import Path

import pytest
from test_server import SECRET, add, device, login, status, titles
from websockets.exceptions import ConnectionClosed, InvalidStatus
from websockets.sync.client import connect

import asterleo
from asterleo import Keys, merge_rows, merge_text, read_code, recovery_code

RULES = json.loads((Path(__file__).parents[2] / "tests/rules.json").read_text(encoding="utf-8"))
KEY = Keys(SECRET)


# ---------- Keys ----------


def test_recovery_code():
    for case in RULES["codes"]:
        assert recovery_code(bytes.fromhex(case["secret"])) == case["code"]
        assert read_code(case["code"]).hex() == case["secret"]
    code = RULES["codes"][0]["code"]
    assert read_code(asterleo.QR + code.replace("-", "")) == read_code(f" {code.lower().replace('0', 'o').replace('1', 'l')}\n") == read_code(code)
    for wrong in RULES["wrong_codes"]:
        assert read_code(wrong) is None
    # One wrong character or two that have changed places are noticed.
    plain, rnd = code.replace("-", ""), random.Random(1)
    missed = 0
    for _ in range(3000):
        i = rnd.randrange(28)
        missed += read_code(plain[:i] + rnd.choice([c for c in asterleo.LETTERS if c != plain[i]]) + plain[i + 1:]) is not None
    assert missed < 10


def test_encryption():
    case = RULES["encryption"]
    keys = Keys(bytes.fromhex(case["secret"]))
    assert keys.check == case["check"]
    for row in case["rows"]:
        assert keys.name(row["table"], row["row"]["id"]) == row["name"]
        assert keys.open(row["name"], row["data"]) == (row["table"], row["row"])
    for name, data in case["foreign"]:
        assert keys.open(name, data) is None
    row = {"id": "t", "title": "Паспорт", "updated_at": 1, "rev": 7, "base": {"note": "private"}}
    sealed = [keys.seal("tasks", row) for _ in range(2)]
    assert sealed[0] != sealed[1] and len(sealed[0]) == len(keys.seal("tasks", row | {"title": "Билеты и паспорт"}))
    assert keys.open(keys.name("tasks", "t"), sealed[0]) == ("tasks", {"id": "t", "title": "Паспорт", "updated_at": 1})
    assert keys.open(keys.name("lists", "t"), sealed[0]) is None  # the server cannot pass one row off as another
    assert Keys(bytes(16)).open(keys.name("tasks", "t"), sealed[0]) is None


# ---------- Rules ----------


@pytest.mark.parametrize("case", RULES["merge"], ids=lambda c: c["name"])
def test_merge(case):
    merged = merge_rows(case["local"], case["remote"], case.get("linear", False), case.get("copied", False))
    assert merged == case["result"]


def test_addresses():
    assert all(asterleo.protected(address) == ok for address, ok in RULES["protected"])


def test_an_old_version_does_not_come_back():
    """Even a server that means harm cannot undo what a device has seen."""
    known, older = RULES["rollback"]["known"], RULES["rollback"]["older"]
    device = asterleo.Device(lambda: 1798131700000)
    reply = {"reset": False, "accepted": {}, "more": False, "copy": 0, "now": 9e18}
    device.take({"cursor": "", "sent": {}, "at": 0}, reply | {"cursor": "a", "items": [("tasks", 5, known)]})
    device.take({"cursor": "a", "sent": {}, "at": 0}, reply | {"cursor": "b", "items": [("tasks", 6, older)]})
    assert asterleo.wire(device.rows["tasks"]["r1"]) == known and device.rows["tasks"]["r1"]["rev"] == 6 and device.pending() == 1
    assert device.now() + device.ahead == asterleo.LATEST


def test_texts():
    for case in RULES["notes"]:
        merged = merge_text(case["base"], case["ours"], case["theirs"])
        assert merged == case["result"]
        assert merge_text(case["base"], merged, case["theirs"]) == merged
    for case in RULES["joined"]:
        assert asterleo.join_text(case["a"], case["b"]) == case["result"]
    for case in RULES["versions"]:
        assert asterleo.version({"note": case["note"], "updated_at": case["at"]}) == case["mark"]


# ---------- Server ----------


def sync(c, h, cursor="", items=(), check=False, key=KEY.check):
    r = c.post("/api/sync", {"protocol": 3, "key": key, "cursor": cursor, "check": check, "items": [{"id": f"{i:032x}", "rev": rev, "data": data} for i, rev, data in items]}, h)
    assert r.status == 200, r.text
    return r.json()


def start(c):
    h = login(c)
    assert c.post("/api/key", {"check": KEY.check}, h).json() == {"check": KEY.check}
    return h


def names(reply):
    return [int(x["id"], 16) for x in reply["items"]]


def test_nobody_overwrites_what_they_have_not_seen(client):
    h = start(client)
    first = sync(client, h, items=[(1, 0, "a")])
    rev = first["accepted"][f"{1:032x}"]
    assert sync(client, h, items=[(1, 0, "a")])["accepted"] == first["accepted"]  # the same request again
    second = sync(client, h, first["cursor"], [(1, rev, "b")])
    assert second["accepted"] and not second["items"]
    late = sync(client, h, first["cursor"], [(1, rev, "c")])
    assert not late["accepted"] and late["items"] == [{"id": f"{1:032x}", "rev": rev + 1, "data": "b"}]
    late = sync(client, h, second["cursor"], [(1, 0, "c")])  # it comes back even if the cursor is newer
    assert late["items"][0]["data"] == "b"
    assert sync(client, h, second["cursor"])["items"] == []


def test_the_server_cannot_read_anything(client):
    app = device(client, login(client))
    add(app, "Паспорт", "passport-task")
    app.set_note("passport-task", "серия 1234", "")
    app.edit("tasks", "passport-task", due_date="2027-01-09")
    app.sync()
    assert titles(device(client, login(client))) == ["Паспорт"]
    client.stop()  # everything is in the file then
    stored = b"".join(f.read_bytes() for f in client.db.parent.rglob("*") if f.is_file())
    for text in ("Паспорт", "серия", "2027-01-09", "passport-task", "tasks", SECRET.hex(), recovery_code(SECRET)):
        assert text.encode() not in stored
    assert KEY.check.encode() in stored


def test_wrong_key_and_starting_over(client):
    a = device(client, login(client))
    add(a)
    h = login(client)
    post = lambda path, **body: client.post(f"/api/{path}", body, h)
    lost = Keys(bytes(16))
    assert post("key").json() == post("key", check=lost.check).json() == {"check": KEY.check}  # there is a key already
    assert asterleo.connect(lambda: 0, lambda p, b: post(p, **b).json(), bytes(16)) is None
    assert post("sync", protocol=3, key=lost.check).status == 409
    assert post("key", check=lost.check, replaces="0" * 32).json() == {"check": KEY.check}
    # The user has lost the code and starts over. The old data is gone, and the other devices ask for the new code.
    assert post("key", check=lost.check, replaces=KEY.check).json() == {"check": lost.check}
    assert client.sql("SELECT count(*) FROM items") == [(0,)] and client.sql("SELECT row_count, byte_count FROM stores") == [(0, 0)]
    assert status(client, h) == 409
    b = device(client, h, bytes(16))
    assert titles(b) == []
    # A device that still has the tasks brings them along.
    a.keys = lost
    a.start_over()
    a.sync()
    b.sync()
    assert titles(b) == ["Task"] and len(b.live("lists")) == 1


def test_old_apps_are_asked_to_update(client):
    h = start(client)
    for old in ({"protocol": 2, "cursor": "", "changes": {}}, {"protocol": 2, "items": {"tasks": []}}, {"cursor": 5}):
        assert client.post("/api/sync", old, h).status == 426


def test_two_devices(client):
    a, b = (device(client, login(client)) for _ in range(2))
    assert a.live("lists") == b.live("lists") and a.home()["name"] == "Tasks"
    add(a)
    b.sync()
    a.edit("tasks", "t1", title="renamed")
    a.set_note("t1", "milk", "")
    b.edit("tasks", "t1", is_important=True)
    b.set_note("t1", "tea", "")
    for d in (a, b, a):
        d.sync(check=True)
    for d in (a, b):
        t = d.live("tasks")[0]
        assert (t["title"], t["is_important"], t["note"]) == ("renamed", True, "milk\ntea")


def test_damaged_rows(client):
    """A row that cannot be read does not stop anything, and a device that has it mends it."""
    a = device(client, login(client))
    add(a, "one", "t1")
    add(a, "two", "t2")
    client.sql("UPDATE items SET data = 'x', rev = 100 WHERE id = ?", KEY.name("tasks", "t1"))
    client.sql("UPDATE stores SET rev = 101")
    b = device(client, login(client))
    assert titles(b) == ["two"] and list(b.others.values()) == [100]
    a.sync(check=True)
    b.sync(check=True)
    assert sorted(titles(b)) == ["one", "two"] and not b.others


def test_too_large_and_too_many(make):
    client = make(ASTERLEO_TEST="data=10 bytes=12")
    h = start(client)
    r = sync(client, h, items=[(1, 0, "x" * 11), (2, 0, "x" * 10), (3, 0, "xxx"), (4, 0, "xx")])
    assert [r["rejected"][f"{i:032x}"] for i in (1, 3)] == ["too large", "limit"] and len(r["accepted"]) == 2
    rev = r["accepted"][f"{2:032x}"]
    assert sync(client, h, r["cursor"], [(2, rev, "short"), (3, 0, "xxx")])["rejected"] == {}  # smaller is always possible
    assert client.sql("SELECT row_count, byte_count FROM stores") == client.sql("SELECT count(*), sum(length(data)) FROM items") == [(3, 10)]
    for bad in ({"id": "t1", "rev": 0, "data": "x"}, {"id": "0" * 32, "rev": -1, "data": "x"}, {"id": "0" * 32, "rev": 0}):
        assert client.post("/api/sync", {"protocol": 3, "key": KEY.check, "items": [bad]}, h).status == 422


def test_pages(make):
    client = make(ASTERLEO_TEST="page=10")
    h = start(client)
    sync(client, h, items=[(i, 0, "x") for i in range(35)])
    seen, cursor, pages = [], "", 0
    while True:
        r = sync(client, h, cursor)
        seen += names(r)
        cursor, pages = r["cursor"], pages + 1
        if not r["more"]:
            break
        assert not r["reset"]
    assert sorted(seen) == list(range(35)) and pages == 4


def test_restored_from_a_copy(client):
    h = start(client)
    sync(client, h, items=[(1, 0, "a")])
    copy = client.folder / "copy.db"
    client.manage("copy", str(copy))
    r = sync(client, h, items=[(2, 0, "b"), (1, 2, "a2")])
    client.stop(hard=True)
    for f in client.db.parent.glob("asterleo.db*"):
        f.unlink()
    client.db.write_bytes(copy.read_bytes())
    client.start()
    # The same numbers are given out again to other changes.
    sync(client, h, items=[(3, 0, "c"), (4, 0, "d")])
    again = sync(client, h, r["cursor"], [(1, 3, "a3")])
    assert again["reset"] and not again["accepted"] and names(again) == [1, 3, 4]
    assert [x["rev"] <= again["copy"] for x in again["items"]] == [True, False, False]
    assert not sync(client, h, again["cursor"])["reset"]
    assert sync(client, h, "nonsense")["reset"]


def test_an_accepted_change_survives_a_crash(client):
    h, rev = start(client), 0
    for n in range(5):
        rev = sync(client, h, items=[(1, rev, f"x{n}")])["accepted"][f"{1:032x}"]
        client.stop(hard=True)
        client.start()
        assert sync(client, h)["items"] == [{"id": f"{1:032x}", "rev": rev, "data": f"x{n}"}]


def test_copy_made_by_other_means(client):
    h = start(client)
    sync(client, h, items=[(1, 0, "a")])
    client.sql("UPDATE heads SET tag = 'other'")
    assert sync(client, h, "1.1.12345678")["copy"] == 0
    # A device that has not been here for half a year is not a reason to think so.
    client.sql("UPDATE stores SET copy = NULL")
    client.sql("DELETE FROM heads WHERE rev = 1")
    r = sync(client, h, "1.1.12345678")
    assert r["reset"] and r["copy"] == 2 and client.sql("SELECT copy FROM stores") == [(None,)]


def test_digest(client):
    case = RULES["digest"]
    h = start(client)
    for x in case["items"]:
        client.sql("INSERT INTO items (store, id, rev, data) VALUES (1, ?, ?, '')", x["id"], x["rev"])
    assert sync(client, h, check=True)["digest"] == case["sum"]
    # A device that has missed something finds out and reads everything again.
    client.sql("DELETE FROM items")
    app = device(client, h)
    add(app)
    del app.rows["tasks"]["t1"]
    app.sync()
    assert titles(app) == []
    app.sync(check=True)
    assert titles(app) == ["Task"]


def live(c, h=None, key=KEY.check, **more):
    return connect(f"ws://127.0.0.1:{c.port}/api/live?key={key}", additional_headers=h or {}, open_timeout=5, **more)


def test_open_devices_hear_of_a_change_at_once(client):
    a, b = start(client), login(client)
    rev = int(sync(client, a)["cursor"].split(".")[0])
    with live(client, b) as ws:
        assert json.loads(ws.recv(5)) == {"rev": rev}
        ws.send("ping")
        assert ws.recv(5) == "pong"
        sent = time.monotonic()
        new = int(sync(client, a, items=[(1, 0, "a")])["cursor"].split(".")[0])
        assert json.loads(ws.recv(5)) == {"rev": new} and time.monotonic() - sent < 0.5
        client.post("/api/logout/all", headers=a)
        with pytest.raises(ConnectionClosed) as e:
            ws.recv(5)
        assert e.value.rcvd.code == 4401
    # A browser sends the token in another way.
    a, b = login(client), login(client)
    with live(client, subprotocols=["asterleo", b["Authorization"].split()[1]]) as ws, live(client, a) as other:
        assert ws.subprotocol == "asterleo" and json.loads(ws.recv(5)) == json.loads(other.recv(5)) == {"rev": new}
        client.post("/api/logout", headers=a)
        with pytest.raises(ConnectionClosed):
            other.recv(5)
        sync(client, b, items=[(2, 0, "a")])  # the others stay
        assert json.loads(ws.recv(5))["rev"] >= new
    for h, key, status in ((None, KEY.check, 401), ({"Authorization": "Bearer x"}, KEY.check, 401), (b, "0" * 32, 409)):
        with pytest.raises(InvalidStatus) as e:
            live(client, h, key)
        assert e.value.response.status_code == status


def test_a_change_during_the_connecting_is_not_missed(client):
    """Whatever happens first: whoever is connected at the end has heard of the last change."""
    from concurrent.futures import ThreadPoolExecutor
    h = start(client)
    rnd, delay = random.Random(1), 0.0
    with ThreadPoolExecutor(1) as pool:
        for n in range(300):
            def change():
                time.sleep(delay)
                return sync(client, h, items=[(n, 0, "a")])["accepted"][f"{n:032x}"]
            sending = pool.submit(change)
            started = time.perf_counter()
            with live(client, h) as ws:
                took = time.perf_counter() - started
                rev = sending.result()
                while (heard := json.loads(ws.recv(2))["rev"]) < rev:
                    pass
                assert heard == rev
            delay = rnd.random() * took * 1.5


def test_starting_over_closes_the_live_connections(client):
    a, b = start(client), login(client)
    with live(client, b) as ws:
        ws.recv(5)
        assert client.post("/api/key", {"check": "f" * 32, "replaces": KEY.check}, a).status == 200
        with pytest.raises(ConnectionClosed):
            ws.recv(5)


def test_a_closed_connection_is_forgotten(make):
    client = make(ASTERLEO_TEST="connections=2")
    h = start(client)
    for _ in range(3):
        with live(client, h) as one, live(client, h) as two:
            assert one.recv(5) == two.recv(5)
            with pytest.raises(InvalidStatus) as e:
                live(client, h)
            assert e.value.response.status_code == 429
        time.sleep(0.2)


def test_many_changes_at_the_same_time(client):
    """Several devices send as fast as they can: every change gets a number of its own, and all of them arrive."""
    from concurrent.futures import ThreadPoolExecutor
    start(client)
    devices = [login(client) for _ in range(4)]
    with live(client, devices[0]) as ws, ThreadPoolExecutor(8) as pool:
        replies = list(pool.map(lambda n: sync(client, devices[n % 4], items=[(n, 0, "x" * (n % 7 + 1))]), range(200)))
        revs = [rev for r in replies for rev in r["accepted"].values()]
        assert sorted(revs) == list(range(2, 202))
        while json.loads(ws.recv(5))["rev"] < 201:
            pass
    assert client.sql("SELECT rev, row_count, byte_count FROM stores") == [(201, 200, sum(n % 7 + 1 for n in range(200)))]
    assert sorted(names(sync(client, devices[1]))) == list(range(200))
