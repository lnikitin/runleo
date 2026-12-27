"""Shared lists: joining, editing together, a new key when somebody goes, and what strangers and the server can do."""

import json
import os
import random
import re
import time
import uuid

import pytest
from test_server import login
from websockets.exceptions import ConnectionClosed, InvalidStatus
from websockets.sync.client import connect

import asterleo
from asterleo import App, Keys, Refused, connect as begin, link, new_pair, open_key, read_link, seal_key, wire

WEB = "https://app.example.com/"
X, Y = (str(uuid.UUID(int=n)) for n in (0xA, 0xB))


class Person:
    """A user with devices. The first one makes the key."""

    def __init__(self, c, name: str, clock=lambda: int(time.time() * 1000)):
        self.c, self.name, self.clock, self.secret = c, name, clock, name.encode().ljust(16)[:16]
        if name != "lev" or not c.db:
            c.manage("adduser", name, keys="correct horse\n")
        self.trouble = lambda: ""
        self.server_time = None  # another clock than the real one

    def device(self) -> App:
        h = login(self.c, self.name)

        def post(path, body, word=None):
            trouble = self.trouble()
            if trouble == "lost":
                raise ConnectionError
            r = self.c.get(f"/api/{path}", h) if body is None else self.c.post(f"/api/{path}", body, {"Authorization": f"Link {word}"} if word else h)
            if trouble == "cut":
                raise ConnectionError
            if r.status != 200:
                raise Refused(r.status)
            reply = r.json()
            if self.server_time and "now" in reply:
                reply["now"] = self.server_time()
            return reply

        app = begin(self.clock, post, self.secret)
        app.token = h
        app.sync(check=True)
        return app


def people(c, *names):
    return [Person(c, n) for n in names]


def make_list(app, id, *titles, name="Trip"):
    app.add("lists", id, name=name, position=5.0, show_completed=True, color="ocean")
    for n, title in enumerate(titles):
        app.new_task(f"t{n}", id, title=title, position=float(n), is_important=False)


def seen(app, list_id=None):
    return [t["title"] for t in app.tasks() if t["list_id"] == (list_id or X)]


def names(app):
    return [x["name"] for x in app.lists()]


def test_links():
    secret = bytes(range(16))
    text = link(WEB, X, secret)
    assert read_link(text) == read_link("asterleo://share/" + text.split("=")[1]) == read_link(f"Look: {text}\nBye") == (X, secret)
    assert len(text) == len(WEB) + 53 and secret.hex() not in text
    for wrong in ("", text[:-1], text + "x", text.replace("share=", "share=A", 1), WEB):
        assert read_link(wrong) is None


def test_envelopes():
    (a, pa), (b, pb), (m, pm), secret = new_pair(), new_pair(), new_pair(), bytes(range(16))
    check = Keys(secret).check
    sealed = seal_key(a, pb, X, secret)
    assert open_key(b, pa, X, check, sealed) == open_key(a, pb, X, check, sealed) == secret
    # Not for others, not from others, not for another list, and not another secret than the one that the server talks about
    assert open_key(m, pa, X, check, sealed) is open_key(b, pm, X, check, sealed) is open_key(b, pa, Y, check, sealed) is None
    assert open_key(b, pa, X, "0" * 32, sealed) is open_key(b, pa, X, check, "x") is open_key(b, "AAAA", X, check, sealed) is None


def test_a_list_for_several_people(client):
    lev, anna, oleg = people(client, "lev", "anna", "oleg")
    a, a2, b, c = lev.device(), lev.device(), anna.device(), oleg.device()
    make_list(a, X, "Tickets", "Hotel")
    a.new_step("s1", "t0", title="Dates", position=0.0)
    a.change("tasks", "t0", my_day="2027-01-05", is_important=True, reminder_at=5)
    a.sync()
    a2.sync()
    a.share(X, "Lev")
    text = a.link(X, WEB)
    assert b.join("nonsense", "Anna") is None and b.join(text, "Anna") == c.join(text, "Oleg") == X
    for d in (a, a2, b):
        d.sync()
    for d in (a, a2, b, c):
        assert (names(d), seen(d), [s["title"] for s in d.steps()], sorted(d.people(X).values())) == (["Tasks", "Trip"], ["Tickets", "Hotel"], ["Dates"], ["Anna", "Lev", "Oleg"])
    # What everybody decides alone
    first = lambda d: next(t for t in d.tasks() if t["id"] == "t0")
    assert all((first(d)["is_important"], first(d)["my_day"], first(d)["reminder_at"]) == (True, "2027-01-05", 5) for d in (a, a2))
    assert all((first(d)["is_important"], first(d)["my_day"], first(d)["reminder_at"]) == (False, None, None) for d in (b, c))
    b.change("tasks", "t0", is_important=True, title="Tickets for four", due_date="2027-01-09")
    b.note("t0", "tea", "")
    c.note("t0", "milk", "")
    c.change("lists", X, name="Island", color="space", position=-1.0)
    c.new_task("t9", X, title="Boat", is_important=True)
    c.finish("t1")
    for d in (b, c, b, a, a2):
        d.sync()
    assert all((names(d), seen(d), sorted(first(d)["note"].split("\n"))) == (["Tasks", "Island"] if d is not c else ["Island", "Tasks"], ["Tickets for four", "Boat", "Hotel"], ["milk", "tea"]) for d in (a, a2, b, c))
    assert [next(t for t in d.tasks() if t["id"] == "t9")["is_important"] for d in (a, b, c)] == [False, False, True]
    assert a.people(X)[next(t for t in a.tasks() if t["id"] == "t1")["completed_by"]] == "Oleg"
    assert next(x["color"] for x in a.lists() if x["id"] == X) == "ocean"  # a theme is a matter of taste
    # Nothing of the list is left among the rows of the account.
    assert not a.live("steps") and not a.live("tasks") and [x["name"] for x in a.live("lists")] == ["Tasks"]


def test_the_server_learns_nothing_but_the_members(client):
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X, "Паспорт")
    a.share(X, "Лев")
    b.join(a.link(X, WEB), "Анна")
    s = a.shared[X].keys
    client.stop()
    stored = b"".join(f.read_bytes() for f in client.db.parent.rglob("*") if f.is_file())
    for text in ("Паспорт", "Лев", "Анна", "Trip", s.secret.hex(), s.word, a.rows["spaces"][X]["private"], a.rows["spaces"][X]["public"]):
        assert text.encode() not in stored, text
    assert X.encode() in stored and s.check.encode() in stored


def test_somebody_is_removed(client):
    lev, anna, oleg, eve = people(client, "lev", "anna", "oleg", "eve")
    a, b, b2, c, e = lev.device(), anna.device(), anna.device(), oleg.device(), eve.device()
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    old = a.link(X, WEB)
    for d, name in ((b, "Anna"), (c, "Oleg"), (e, "Eve")):
        d.join(old, name)
    b2.sync()
    a.sync()
    info = a.members(X)
    assert sorted(info["names"].values()) == ["Anna", "Eve", "Lev", "Oleg"] and info["owner"] == info["member"]
    who = {n: m for m, n in info["names"].items()}
    with pytest.raises(Refused) as x:
        b.remove(X, who["Eve"])  # only the owner may do that
    assert x.value.status == 403
    before = a.shared[X].keys.secret
    b.change("tasks", "t0", title="Tickets and visas")  # not sent yet
    a.remove(X, who["Eve"])
    e.new_task("t5", X, title="Spam")
    e.sync()
    assert names(e) == ["Tasks"] and not seen(e) and not e.shared
    for d in (b, b2, c, a, b):
        d.sync()
    assert all(seen(d) == ["Tickets and visas"] and d.shared[X].keys.secret != before and sorted(d.people(X).values()) == ["Anna", "Lev", "Oleg"] for d in (a, b, b2, c))
    # The old link leads nowhere, and what Eve knows does not help her.
    with pytest.raises(Refused) as x:
        e.join(old, "Eve")
    assert x.value.status == 403
    known = Keys(before)
    assert not client.db or all(known.open(id, data) is None for id, data in client.sql("SELECT id, data FROM items"))
    # With a new link she can come back.
    e.join(a.link(X, WEB), "Eve")
    assert seen(e) == ["Tickets and visas"]


def test_leaving_and_stopping(client):
    lev, anna, oleg = people(client, "lev", "anna", "oleg")
    a, a2, b, b2, c = lev.device(), lev.device(), anna.device(), anna.device(), oleg.device()
    make_list(a, X, "Tickets", "Hotel")
    a.share(X, "Lev")
    text = a.link(X, WEB)
    b.join(text, "Anna")
    c.join(text, "Oleg")
    b2.sync()
    b.leave(X)
    b2.sync()
    a.sync()
    assert not b.shared and not b2.shared and names(b2) == ["Tasks"] and sorted(a.people(X).values()) == ["Lev", "Oleg"]
    assert len(a.members(X)["members"]) == 2
    c.change("tasks", "t1", title="Hotel on the beach", is_important=True)
    c.sync()
    a2.sync()
    a2.change("tasks", "t1", is_important=True)
    a2.sync()
    a.sync()
    a.leave(X)
    for d in (a2, c, a):
        d.sync()
    for d in (a, a2):
        assert names(d) == ["Tasks", "Trip"] and seen(d) == ["Tickets", "Hotel on the beach"] and not d.shared
        assert [t["is_important"] for t in d.live("tasks")] == [False, True] and not d.live("own") and d.live("lists")[1]["color"] == "ocean"
    assert names(c) == ["Tasks"] and not c.shared and not c.live("own")
    assert not client.db or client.sql("SELECT count(*) FROM items WHERE store = (SELECT store FROM spaces)") == [(0,)]
    # Shared once more
    a.share(X, "Lev")
    with pytest.raises(Refused):
        c.join(text, "Oleg")
    c.join(a.link(X, WEB), "Oleg")
    a2.sync()
    assert seen(c) == seen(a2) == ["Tickets", "Hotel on the beach"] and X in a2.shared


def test_moving_tasks(client):
    lev, anna = people(client, "lev", "anna")
    a, a2, b = lev.device(), lev.device(), anna.device()
    home = a.home()["id"]
    make_list(a, X, "Tickets")
    a.new_task("m1", home, title="Call the bank", is_important=True, note="number")
    a.new_step("s1", "m1", title="Find it")
    a.share(X, "Lev")
    a2.sync()
    b.join(a.link(X, WEB), "Anna")
    a.change("tasks", "m1", list_id=X, title="Call the bank today")
    for d in (a, a2, b):
        d.sync()
    assert all(sorted(seen(d)) == ["Call the bank today", "Tickets"] and [s["title"] for s in d.steps()] == ["Find it"] for d in (a, a2, b))
    assert [next(t for t in d.tasks() if t["id"] == "m1")["is_important"] for d in (a, a2, b)] == [True, True, False]
    b.note("m1", "number\n555", "number")
    b.sync()
    a.sync()
    a.change("tasks", "m1", list_id=home)
    for d in (a, a2, b):
        d.sync()
    assert seen(b) == ["Tickets"] and not [s for s in b.steps()]
    assert all(seen(d, home) == ["Call the bank today"] and d.live("tasks")[0]["note"] == "number\n555" and d.live("tasks")[0]["is_important"] and len(d.live("steps")) == 1 for d in (a, a2))


def test_edits_from_before_the_sharing_follow(client):
    """Another device of the same user was offline, and does not know yet that the list is shared."""
    lev, anna = people(client, "lev", "anna")
    a, late, b = lev.device(), lev.device(), anna.device()
    make_list(a, X, "Tickets", "Hotel", "Boat")
    a.note("t0", "one\ntwo", "")
    a.new_step("s1", "t1", title="Beach")
    a.sync()
    late.sync()
    late.change("tasks", "t0", title="Tickets for four", is_important=True)
    late.note("t0", "one\ntwo\nthree", "one\ntwo")
    late.new_task("t7", X, title="Diving")
    late.new_step("s2", "t1", title="Breakfast")
    late.change("lists", X, name="Island")
    a.note("t0", "zero\none\ntwo", "one\ntwo")
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    b.change("tasks", "t0", due_date="2027-01-09")
    b.sync()
    time.sleep(0.002)
    late.change("tasks", "t2", title="Boat with a skipper")  # later than the sharing: it would bring the task back
    late.sync()
    for d in (a, b, late):
        d.sync()
    for d in (a, b, late):
        t = {t["id"]: t for t in d.tasks()}
        assert sorted(x["title"] for x in t.values()) == ["Boat with a skipper", "Diving", "Hotel", "Tickets for four"], [x["title"] for x in t.values()]
        assert {x["list_id"] for x in t.values()} == {X} and (t["t0"]["note"], t["t0"]["due_date"]) == ("zero\none\ntwo\nthree", "2027-01-09")
        assert sorted(s["title"] for s in d.steps()) == ["Beach", "Breakfast"] and names(d) == ["Tasks", "Island"]
    assert not late.live("tasks") and not late.moving and next(t for t in a.tasks() if t["id"] == "t0")["is_important"]


def test_repeating_tasks_keep_the_reminders_of_everybody(client):
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X)
    day = 86_400_000
    a.new_task("r", X, title="Water", due_date="2027-01-04", recurrence="{}", reminder_at=5 * day)
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    b.change("tasks", "r", reminder_at=7 * day, is_important=True)
    b.sync()
    a.finish("r", "r+", due_date="2027-01-11", is_completed=False)
    for d in (a, b, a):
        d.sync()
    new = [next(t for t in d.tasks() if t["id"] == "r+") for d in (a, b)]
    assert [(t["reminder_at"], t["is_important"], t["recurrence"], t["completed_by"]) for t in new] == [(12 * day, False, "{}", None), (14 * day, True, "{}", None)]


def test_leaving_is_final(client):
    """The user leaves a list while another device of theirs still works with it."""
    lev, anna = people(client, "lev", "anna")
    a, b, b2 = lev.device(), anna.device(), anna.device()
    make_list(a, X, "Tickets", "Hotel")
    a.share(X, "Lev")
    text = a.link(X, WEB)
    b.join(text, "Anna")
    b2.sync()
    b.leave(X)
    b2.change("lists", X, sort_by="due", color="pink")
    b2.change("tasks", "t0", is_important=True)
    b2.change("tasks", "t1", title="Hotel on the beach")
    for d in (b2, b, b2, a):
        d.sync()
    assert not b.shared and not b2.shared and names(b2) == ["Tasks"] and list(a.people(X).values()) == ["Lev"]
    assert len(a.members(X)["members"]) == 1
    # They may come back.
    b2.join(text, "Anna")
    for d in (b, a):
        d.sync()
    assert sorted(a.people(X).values()) == ["Anna", "Lev"] and seen(b) == ["Tickets", "Hotel"]


def test_assigning_tasks(client):
    lev, anna, oleg = people(client, "lev", "anna", "oleg")
    a, b, c = lev.device(), anna.device(), oleg.device()
    make_list(a, X, "Tickets", "Hotel")
    make_list(b, Y, name="Work")
    a.new_task("r", X, title="Water", due_date="2027-01-04", recurrence="{}")
    a.share(X, "Lev")
    b.share(Y, "Anna")
    b.join(a.link(X, WEB), "Anna")
    c.join(a.link(X, WEB), "Oleg")
    a.sync()
    me = {d: d.rows["spaces"][X]["member"] for d in (a, b, c)}
    who = lambda d, id: next((d.people(t["list_id"]).get(t.get("assigned_to")) if t["list_id"] in d.shared else None) for t in d.tasks() if t["id"] == id)
    a.change("tasks", "t0", assigned_to=me[b])
    a.change("tasks", "r", assigned_to=me[c])
    a.new_task("t5", X, title="Visa", assigned_to=me[a])
    a.sync()
    b.sync()
    b.change("tasks", "t1", assigned_to=me[b])
    c.sync()
    c.change("tasks", "t5", assigned_to=me[c])
    c.finish("r", "r+", due_date="2027-01-11", is_completed=False)
    for d in (b, c, b, a):
        d.sync()
    assert all([who(d, id) for id in ("t0", "t1", "t5", "r+")] == ["Anna", "Anna", "Oleg", "Oleg"] for d in (a, b, c))
    # Every list has its own members: in another one, and at home, the task is nobody's.
    b.change("tasks", "t0", list_id=Y)
    a.change("tasks", "t1", list_id=next(x["id"] for x in a.live("lists")))
    assert who(b, "t0") is None and who(a, "t1") is None
    # Somebody who has gone does nothing any more.
    c.leave(X)
    a.sync()
    a.remove(X)
    a.sync()
    assert who(a, "t5") is None and sorted(a.people(X).values()) == ["Anna", "Lev"]


def file(n):
    return {"name": f"{n}.pdf", "size": n, "key": asterleo._url(bytes([n]) * 32), "at": n}


def test_files_go_along(client):
    """The fields of files, and what the server is told about them. The files themselves are a matter of test_files.py."""
    lev, anna = people(client, "lev", "anna")
    a, a2, b = lev.device(), lev.device(), anna.device()
    one, two, three, four = (f"{asterleo.FILE}{n}" + "a" * 31 for n in range(1, 5))
    make_list(a, X, "Tickets", "Hotel", "Visa")
    a.sync()
    a2.sync()
    a.change("tasks", "t0", **{one: file(1)})
    a2.change("tasks", "t0", **{two: file(2)})
    for d in (a, a2, a):
        d.sync()
    assert [[f["name"] for f in d.files_of("t0")] for d in (a, a2)] == [["1.pdf", "2.pdf"]] * 2
    # They go into a shared list with the task, and out of it again.
    a.share(X, "Lev")
    a2.change("tasks", "t1", **{three: file(3)})  # it does not know yet that the list is shared
    a2.sync()
    b.join(a.link(X, WEB), "Anna")
    b.change("tasks", "t2", **{four: file(4), "assigned_to": b.rows["spaces"][X]["member"]})
    b.change("tasks", "t0", **{one: None})
    b.add("lists", Y, name="Private", position=1.0)
    b.change("tasks", "t1", list_id=Y)
    for d in (b, a, a2):
        d.sync()
    assert [[f["name"] for t in ("t0", "t1", "t2") for f in d.files_of(t)] for d in (a, a2, b)] == [["2.pdf", "4.pdf"]] * 2 + [["2.pdf", "3.pdf", "4.pdf"]]
    # The next one of a repeating task has them, too. A deleted task has none, until it comes back.
    a.change("tasks", "t0", recurrence="weekly", due_date="2027-01-05")
    a.finish("t0", "t0-next", due_date="2027-01-12")
    a.change("tasks", "t2", deleted=True)
    a.sync()
    b.change("tasks", "t2", title="Visa for Lev")
    b.sync()
    for d in (a, a2):
        d.sync()
    for d in (a, a2, b):
        assert [[f["name"] for f in d.files_of(t)] for t in ("t0", "t0-next", "t2")] == [["2.pdf"], ["2.pdf"], ["4.pdf"]]
    a.leave(X)
    a.change("tasks", "t0", deleted=True)
    for d in (a, b, a2):
        d.sync()
    assert [[f["name"] for f in a2.files_of(t)] for t in ("t0", "t0-next", "t2")] == [[], ["2.pdf"], ["4.pdf"]]
    assert asterleo.FILE not in json.dumps({k: v for k, v in a2.rows["tasks"]["t0"].items() if k != "stamps"})


def test_visitors(client):
    """Whoever has the link sees the list without an account and can change nothing."""
    lev, anna = people(client, "lev", "anna")
    a = lev.device()
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    text = a.link(X, WEB)

    def guest(word):
        def post(path, body):
            r = client.post(f"/api/{path}", body, {"Authorization": f"Link {word}"})
            if r.status != 200:
                raise Refused(r.status)
            return r.json()
        return post

    v = asterleo.visit(lambda: int(time.time() * 1000), guest, text)
    v.sync()
    assert [t["title"] for t in v.live("tasks")] == ["Tickets"] and v.rows["lists"][X]["name"] == "Trip"
    word = v.keys.word
    with connect(f"ws://127.0.0.1:{client.port}/api/spaces/{X}/live", subprotocols=["asterleo", word], open_timeout=5) as ws:
        ws.recv(5)
        a.change("tasks", "t0", title="Tickets for four")
        a.sync()
        assert json.loads(ws.recv(5))["rev"] > 0
        v.sync()
        assert [t["title"] for t in v.live("tasks")] == ["Tickets for four"]
        v.write("tasks", "t0", {"title": "Spam"})
        with pytest.raises(Refused) as e:
            v.sync()
        assert e.value.status == 401
        a._space(X, "open", open=False)
        with pytest.raises(ConnectionClosed):
            while json.loads(ws.recv(5))["rev"] != 2**53 - 1:  # Cloudflare says so first and takes some seconds to close
                pass
            raise ConnectionClosed(None, None)
    v.dirty["tasks"].clear()
    with pytest.raises(Refused) as e:
        v.sync()
    assert e.value.status == 403
    b = anna.device()
    with pytest.raises(Refused) as e:
        b.join(text, "Anna")
    assert e.value.status == 403
    a._space(X, "open", open=True)
    b.join(text, "Anna")
    v.sync()
    assert seen(b) == ["Tickets for four"]
    for path, body, h, status in (
        (f"spaces/{X}/sync", {"protocol": 3, "key": v.keys.check}, {}, 401), (f"spaces/{X}/sync", {"protocol": 3, "key": v.keys.check}, {"Authorization": "Link 0"}, 403),
        ("sync", {"protocol": 3, "key": v.keys.check}, {"Authorization": f"Link {word}"}, 401), (f"spaces/{X}/leave", {}, {"Authorization": f"Link {word}"}, 401),
        (f"spaces/{Y}/sync", {"protocol": 3, "key": v.keys.check}, {"Authorization": f"Link {word}"}, 404),
    ):
        assert client.post(f"/api/{path}", body, h).status == status, path


def test_strangers(client):
    lev, eve = people(client, "lev", "eve")
    a, e = lev.device(), eve.device()
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    k = a.shared[X].keys
    items = [{"id": "f" * 32, "rev": 0, "data": "AAAA"}]
    me = {"key": k.check, "epoch": 1, "word": k.word, "member": "f" * 32, "items": items}
    for path, body, status in (
        (f"spaces/{X}", None, 404), (f"spaces/{X}/sync", {"protocol": 3, "key": k.check}, 404), (f"spaces/{X}/join", {"word": "0" * 32, "member": "f" * 32, "items": items}, 403), (f"spaces/{X}/join", {"word": k.word, "member": "f" * 32}, 422),
        (f"spaces/{X}/key", me | {"replaces": k.check}, 404), (f"spaces/{X}/open", {"open": True}, 404), ("spaces", me | {"id": X}, 409), ("spaces", me | {"id": "x"}, 422),
        ("spaces", me | {"id": Y, "word": "short"}, 422), ("spaces", me | {"id": Y, "epoch": 0}, 422), ("spaces", me | {"id": Y, "items": []}, 422),
    ):
        with pytest.raises(Refused) as x:
            e.post(path, body)
        assert x.value.status == status, path
    # A member may read and write rows, and nothing else.
    e.join(a.link(X, WEB), "Eve")
    for action, body in (("key", me | {"key": "1" * 32, "replaces": k.check}), ("open", {"open": False})):
        with pytest.raises(Refused) as x:
            e._space(X, action, **body)
        assert x.value.status == 403
    # A list that takes the place of one of the account is refused, and foreign rows never cover one's own.
    home = a.home()["id"]
    with pytest.raises(ValueError):
        a.join(link(WEB, home, bytes(16)), "Lev")
    a.new_task("mine", home, title="Private")
    e.new_task("mine", X, title="Spam")
    e.sync()
    a.sync()
    assert seen(a, home) == ["Private"] and "Spam" not in [t["title"] for t in a.tasks()]
    a.change("tasks", "mine", title="Still private")
    assert a.live("tasks")[0]["title"] == "Still private" and a.shared[X].rows["tasks"]["mine"]["title"] == "Spam"
    # Rows of other tables have no business in a shared list.
    e.shared[X].tables += ("spaces",)
    e.shared[X].rows["spaces"], e.shared[X].dirty["spaces"] = {}, set()
    e.shared[X].write("spaces", Y, {"secret": "00" * 16, "deleted": False})
    e.sync()
    a.sync()
    assert Y not in a.shared and len(a.shared[X].others) == 1


def test_a_forged_key_is_not_accepted(client):
    """The server gives out a key of its own as the new one."""
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    secret, (private, public) = bytes(16), new_pair()
    for sealer in (a.rows["spaces"][X]["member"], "e" * 32):
        client.sql("UPDATE members SET envelope = ?, sealer = ? WHERE NOT owner", seal_key(private, b.rows["spaces"][X]["public"], X, secret), sealer)
        client.sql("UPDATE stores SET key_check = ? WHERE id = (SELECT store FROM spaces)", Keys(secret).check)
        client.sql("UPDATE spaces SET epoch = 9")
        b.new_task("t5", X, title="Secret")
        b.sync()
        assert b.shared[X].locked and sorted(seen(b)) == ["Secret", "Tickets"] and b.shared[X].keys.secret != secret
    assert not any(Keys(secret).open(id, data) for id, data in client.sql("SELECT id, data FROM items"))
    # The owner finds out, too, and with a new link everything goes on. What has not been sent is still there.
    a.sync()
    assert a.shared[X].locked
    client.sql("UPDATE stores SET key_check = ? WHERE id = (SELECT store FROM spaces)", b.shared[X].keys.check)
    a.sync()
    b.sync()
    a.sync()
    assert sorted(seen(a)) == ["Secret", "Tickets"]


def test_a_damaged_card(client):
    """A member spoils the public key of another one, so that nobody can seal the next secret for her. She needs a new link."""
    lev, anna, eve = people(client, "lev", "anna", "eve")
    a, b, e = lev.device(), anna.device(), eve.device()
    e.unfit = True  # to be replayed
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    e.join(a.link(X, WEB), "Eve")
    e.shared[X].write("people", b.rows["spaces"][X]["member"], {"key": "AAAA"})
    e.sync()
    a.remove(X, e.rows["spaces"][X]["member"])
    b.sync()
    b.new_task("t5", X, title="Boat")
    b.sync()
    assert b.shared[X].locked and seen(b) == ["Tickets", "Boat"] and seen(a) == ["Tickets"]
    b.join(a.link(X, WEB), "Anna")
    a.sync()
    assert not b.shared[X].locked and seen(a) == seen(b) == ["Tickets", "Boat"] and len(a.members(X)["members"]) == 2
    a.remove(X)
    b.sync()
    assert not b.shared[X].locked


def test_an_account_is_deleted(client):
    lev, anna, oleg = people(client, "lev", "anna", "oleg")
    a, b, c = lev.device(), anna.device(), oleg.device()
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    text = a.link(X, WEB)
    b.join(text, "Anna")
    c.join(text, "Oleg")
    a.post("account/delete", {})
    info = b.members(X)
    assert info["owner"] == info["member"] and len(info["members"]) == 2
    b.rows["spaces"][X]["owner"] = False  # it does not know yet
    b.sync()
    b.remove(X)  # the new owner can change the key
    for d in (c, b):
        d.sync()
    assert seen(b) == seen(c) == ["Tickets"] and c.shared[X].keys.secret == b.shared[X].keys.secret and not c.shared[X].locked
    for d in (c, b):
        d.post("account/delete", {})
    assert not client.db or client.sql("SELECT (SELECT count(*) FROM spaces), (SELECT count(*) FROM members), (SELECT count(*) FROM items), (SELECT count(*) FROM stores)") == [(0, 0, 0, 0)]


def test_open_devices_hear_of_shared_lists(client):
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X, "Tickets")
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    with connect(f"ws://127.0.0.1:{client.port}/api/live?key={b.keys.check}", additional_headers=b.token, open_timeout=5) as ws:
        first = json.loads(ws.recv(5))
        assert first["spaces"].keys() == {X}
        a.change("tasks", "t0", title="Tickets for four")
        sent = time.monotonic()
        a.sync()
        while (news := json.loads(ws.recv(5))).get("spaces", {}).get(X, 0) <= first["spaces"][X]:
            pass
        assert time.monotonic() - sent < 0.5 and news["rev"] == first["rev"]
        a.remove(X, b.rows["spaces"][X]["member"])
        while json.loads(ws.recv(5)).get("spaces", {}).get(X) == news["spaces"][X]:
            pass
    b.sync()
    assert not b.shared


def test_the_server_is_restored(client):
    """Whatever the copy does not know yet comes back, and whoever was removed stays removed."""
    lev, anna, eve = people(client, "lev", "anna", "eve")
    a, b, e = lev.device(), anna.device(), eve.device()
    make_list(a, X, "Tickets")
    make_list(a, Y, name="Work")
    a.share(X, "Lev")
    e.join(a.link(X, WEB), "Eve")
    client.manage("copy", str(client.folder / "copy.db"))
    b.join(a.link(X, WEB), "Anna")
    a.sync()
    a.remove(X, e.rows["spaces"][X]["member"])
    a.share(Y, "Lev")
    b.sync()
    b.join(a.link(Y, WEB), "Anna")
    b.new_task("w", Y, title="Report")
    b.change("tasks", "t0", title="Tickets for four")
    b.sync()
    client.stop(hard=True)
    for f in client.db.parent.glob("asterleo.db*"):
        f.unlink()
    client.db.write_bytes((client.folder / "copy.db").read_bytes())
    client.start()
    for d in (a, b, e):
        d.token |= login(client, {id(a): "lev", id(b): "anna", id(e): "eve"}[id(d)])
    b.sync()  # before the owner: nothing can be done yet, and nothing is lost
    assert seen(b) == ["Tickets for four"] and seen(b, Y) == ["Report"]
    for _ in range(3):
        for d in (a, b, e):
            d.sync()
    for d in (a, b):
        assert seen(d) == ["Tickets for four"] and seen(d, Y) == ["Report"] and names(d) == ["Tasks", "Trip", "Work"]
    assert names(e) == ["Tasks"] and len(a.members(X)["members"]) == 2


FIRST, RUNS = int(os.environ.get("ASTERLEO_TEST_SEED") or 1), int(os.environ.get("ASTERLEO_TEST_RUNS") or 25)


def run(c, seed: int, steps: int = 90) -> None:
    """Three people with two devices each edit two lists, share and move, with requests and answers that get lost."""
    rnd, now = random.Random(seed), [1_800_000_000_000]
    crowd = [Person(c, f"p{seed}-{n}", lambda skew=skew: now[0] + skew) for n, skew in enumerate((0, 40 * 60_000, -3_600_000))]
    for p in crowd:
        p.server_time = lambda: now[0]
    devices = [(p, p.device()) for p in crowd for _ in range(2)]
    ids = [str(uuid.UUID(int=rnd.getrandbits(128))) for _ in range(2)]
    first = devices[0][1]
    for n, id in enumerate(ids):
        first.add("lists", id, name=f"List {n}", position=float(n))
    first.sync()
    devices[1][1].sync()
    rate, story, titles, gone, shared, lines = rnd.choice((0, 0.1, 0.3)), [], {}, set(), {}, {}
    for p in crowd:
        p.trouble = lambda: rnd.choice(("lost", "cut")) if rnd.random() < rate else ""

    def online(d, what):
        try:
            what()
            return True
        except (ConnectionError, Refused) as e:
            story.append(f"   {type(e).__name__} {e}")
            return False

    for n in range(steps):
        now[0] += rnd.choice((1, 20, 3000, 60_000))
        i = rnd.randrange(6)
        p, d = devices[i]
        kind = rnd.choice(("new", "new", "title", "title", "note", "note", "step", "star", "move", "delete", "finish", "share", "key", "sync", "sync", "sync", "sync"))
        tasks = d.tasks()
        t = rnd.choice(tasks) if tasks else None
        if kind == "new":
            to = rnd.choice(d.lists())["id"]
            d.new_task(f"{seed}.{n}", to, title=f"new {n}", note="")
            titles[f"{seed}.{n}"] = [(now[0], f"new {n}")]
            story.append(f"{i} new {n} in {to[:4]}")
        elif kind == "title" and t:
            d.change("tasks", t["id"], title=f"title {n}")
            titles[t["id"]].append((now[0], f"title {n}"))
            story.append(f"{i} {t['id']} title {n}")
        elif kind == "note" and t:
            d.note(t["id"], (t["note"] + f"\nline {n}").strip(), t["note"])
            lines.setdefault(t["id"], set()).add(f"line {n}")
            story.append(f"{i} {t['id']} note {n}")
        elif kind == "step" and t:
            d.new_step(f"s{seed}.{n}", t["id"], title=f"step {n}")
        elif kind == "star" and t:
            d.change("tasks", t["id"], is_important=not t.get("is_important"), my_day=f"{n}")
        elif kind == "move" and t and rnd.random() < .5:
            to = rnd.choice(d.lists())["id"]
            if to != t["list_id"]:
                d.change("tasks", t["id"], list_id=to)
                gone.add(t["id"])  # an edit of somebody else may stay behind
                story.append(f"{i} {t['id']} from {t['list_id'][:4]} to {to[:4]}")
        elif kind == "delete" and t and rnd.random() < .3:
            d.change("tasks", t["id"], deleted=True)
            gone.add(t["id"])
            story.append(f"{i} {t['id']} deleted")
        elif kind == "finish" and t:
            d.finish(t["id"])
        elif kind == "share" and i < 2:
            id = rnd.choice(ids)
            if d._live("lists", id) and id not in shared and online(d, lambda: d.share(id, p.name)):
                shared[id] = d
                story.append(f"{i} shares {id[:4]}")
        elif kind == "share" and shared:
            id = rnd.choice(list(shared))
            if id in shared[id].shared and id not in d.shared and online(d, lambda: d.join(shared[id].link(id, WEB), p.name)):
                story.append(f"{i} joins {id[:4]}")
        elif kind == "key" and shared and rnd.random() < .5:
            id = rnd.choice(list(shared))
            if online(shared[id], lambda: shared[id].remove(id)):
                story.append(f"new key for {id[:4]}")
        elif kind == "sync":
            story.append(f"{i} sync")
            online(d, d.sync)
    for p in crowd:
        p.trouble = lambda: ""
    for _ in range(4):
        for _, d in devices:
            d.sync(check=True)
    text = f"seed {seed}\n" + "\n".join(story)
    for (_, d), (_, twin) in zip(devices[::2], devices[1::2]):
        assert d.tasks() == twin.tasks() and d.lists() == twin.lists() and d.steps() == twin.steps(), text
        assert not any(x.pending() for y in (d, twin) for x in (y, *y.shared.values())) and not d.moving, text
    for id in ids:
        have = [d.shared[id] for _, d in devices if id in d.shared]
        assert all([wire(r) for r in s.live("tasks")] == [wire(r) for r in have[0].live("tasks")] and s.rows["lists"].get(id, {}).get("name") for s in have), text
    everywhere: dict[str, list] = {}
    for _, d in devices:
        lists = {x["id"] for x in d.lists()}
        for t in d.tasks():
            assert t["list_id"] in lists and t["title"], text
            everywhere.setdefault(t["id"], []).append(t)
    for id, writes in titles.items():
        if id not in gone:
            assert id in everywhere, f"{id} is lost\n{text}"
            possible = [x for at, x in writes if at >= writes[-1][0] - 1500]
            assert all(t["title"] in possible for t in everywhere[id]), f"{id} {everywhere[id][0]['title']}\n{text}"
            assert all(lines.get(id, set()) <= set(t["note"].split("\n")) for t in everywhere[id]), f"{id} {everywhere[id][0]['note']!r}\n{text}"


def test_nothing_is_lost_between_people(client):
    for seed in range(FIRST, FIRST + RUNS):
        run(client, seed)
