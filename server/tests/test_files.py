"""Files of tasks: sending them in parts, who may read them, how much room they take, and when they are erased."""

import os
import random
import uuid

import pytest
from test_server import login
from test_spaces import WEB, X, Y, make_list, seen

import asterleo
import test_spaces
from asterleo import FILE, PART, Refused, file_length, file_name, files, open_part, seal_part, size_text

SEAL = 29
MB = 1 << 20


class Person(test_spaces.Person):
    """A user whose devices can also send and get parts of files."""

    def device(self):
        app = super().device()
        post, self.puts = app.post, 0

        def extended(path, body, word=None):
            if not path.startswith("files"):
                return post(path, body, word)
            h = {"Authorization": f"Link {word}"} if word else app.token
            if self.trouble() == "lost":
                raise ConnectionError
            if isinstance(body, bytes):
                self.puts += 1
            r = self.c.post(f"/api/{path}", body, h) if isinstance(body, dict) else self.c.request("GET" if body is None else "PUT", f"/api/{path}", body, h)
            if r.status != 200:
                raise Refused(r.status)
            return r.json() if r.headers["Content-Type"].startswith("application/json") else r.content

        app.post = extended
        for s in app.shared.values():
            s.post = extended
        return app


def people(c, *names):
    return [Person(c, n) for n in names]


def send(app):
    app.send_files()
    app.sync()


def room(app):
    r = app.post("files", None)
    return r["used"], r["limit"]


def refusal(call):
    """The status, or None if the server has hung up without waiting for the rest of a large request."""
    with pytest.raises((Refused, BrokenPipeError, ConnectionResetError)) as e:
        call()
    return getattr(e.value, "status", None)


def test_parts():
    key, id, data = bytes(range(32)), "ab" * 16, os.urandom(PART + 5)
    parts = [seal_part(key, id, data, n) for n in (0, 1)]
    assert [len(p) for p in parts] == [PART + SEAL, (1 << 14) + SEAL]
    assert b"".join(open_part(key, id, len(data), n, p) for n, p in enumerate(parts)) == data
    # Not in another place, not in another file, not with another length, not with another key, and not changed
    assert open_part(key, id, len(data), 1, parts[0]) is open_part(key, "cd" * 16, len(data), 0, parts[0]) is open_part(key, id, 5, 0, parts[0]) is open_part(bytes(32), id, len(data), 0, parts[0]) is None
    assert open_part(key, id, len(data), 0, parts[0][:-1] + bytes([parts[0][-1] ^ 1])) is open_part(key, id, len(data), 0, b"") is None
    assert [file_length(n) for n in (0, 1, 1 << 14, (1 << 14) + 1, 50 * MB)] == [1 << 14, 1 << 14, 1 << 14, 1 << 15, 50 * MB]


def test_names():
    for name, wanted in {
        "Счёт № 5.pdf": "Счёт № 5.pdf", "../../etc/passwd": "_._etc_passwd", "a/b\\c:d.txt": "a_b_c_d.txt", " .bashrc ": "bashrc", "CON": "_CON", "nul.txt": "_nul.txt", "console.log": "console.log",
        "invoice\u202efdp.exe": "invoicefdp.exe", "": "file", "...": "file", "a\nb\0.txt": "ab.txt", "x" * 300 + ".jpeg": "x" * 180 + ".jpeg", "ж" * 100: "ж" * 90, "no extension but.a very long ending here": "no extension but.a very long ending here",
        "trailing. . ": "trailing", "😀.png": "😀.png",
    }.items():
        assert file_name(name) == wanted
        assert file_name(wanted) == wanted
    assert [" ".join(size_text(n)) for n in (0, 1, 1024, 1025, 999 * 1024, 999 * 1024 + 1, MB, 1258291, 10 * MB - 1, 10 * MB, 50 * MB, 52 * MB + MB // 2)] == [
        "1 KB", "1 KB", "1 KB", "2 KB", "999 KB", "1.0 MB", "1.0 MB", "1.2 MB", "10 MB", "10 MB", "50 MB", "53 MB"]


def test_only_files_count():
    good = {"name": "a", "size": 1, "key": "A" * 43, "at": 5}
    row = {FILE + "a" * 32: good, FILE + "b" * 32: None, FILE + "x": good, FILE + "c" * 32: good | {"size": -1}, FILE + "d" * 32: good | {"key": "?"}, FILE + "e" * 32: "a", FILE + "f" * 32: good | {"at": None}, "title": "t"}
    assert [f["id"] for f in files(row)] == ["f" * 32, "a" * 32]
    assert asterleo.needed(row | {"deleted": True}) == [] and asterleo.wire(row | {"deleted": True}) == {"deleted": True}


def test_a_file_reaches_the_other_devices(client):
    lev, = people(client, "lev")
    a, b = lev.device(), lev.device()
    make_list(a, X, "Taxes", "Rent")
    a.sync()
    data = os.urandom(2 * PART + 100)
    id = a.attach("t0", "Return 2026.pdf", data)
    empty = a.attach("t0", "empty.txt", b"")
    b.sync()
    assert b.files_of("t0") == []  # not before it has arrived
    send(a)
    b.sync()
    assert [(f["name"], f["size"]) for f in b.files_of("t0")] == [("Return 2026.pdf", len(data)), ("empty.txt", 0)] and b.files_of("t1") == []
    assert (b.fetch_file("t0", id), b.fetch_file("t0", empty)) == (data, b"")
    assert room(a) == room(b) == (file_length(len(data)) + file_length(0), 250 * MB)
    # The server knows neither the name nor the content.
    if client.db:
        everything = b"".join(p.read_bytes() for p in client.db.parent.rglob("*") if p.is_file())
        assert id.encode() in everything and b"Return" not in everything and data[:16] not in everything and data[-16:] not in everything


def test_an_upload_goes_on_where_it_was_broken_off(client):
    lev, = people(client, "lev")
    a = lev.device()
    make_list(a, X, "Taxes")
    a.sync()
    data = os.urandom(3 * PART)
    id = a.attach("t0", "a.bin", data)
    lev.trouble = lambda: "lost" if lev.puts == 2 else ""
    with pytest.raises(ConnectionError):
        a.send_files()
    assert a.files_of("t0") == [] and lev.puts == 2
    lev.trouble, lev.puts = lambda: "", 0
    assert a.post(f"files/{id}", {"size": 3 * PART}) == {"have": "110"}
    send(a)
    assert lev.puts == 1 and a.fetch_file("t0", id) == data
    # A part may come twice, and only as it was announced.
    a.post(f"files/{id}/1", seal_part(bytes(32), id, data, 1))
    assert a.post(f"files/{id}", {"size": 3 * PART}) == {"have": "111"}
    for part, body in ((0, b"x"), (3, bytes(PART + SEAL)), (1, bytes(PART))):
        assert refusal(lambda: a.post(f"files/{id}/{part}", body)) in (404, 413, 422, None)
    assert refusal(lambda: a.post(f"files/{id}", {"size": 5})) == 409


def test_room(make):
    c = make(ASTERLEO_MAX_FILES_MB="3", ASTERLEO_MAX_FILE_MB="2")
    lev, = people(c, "lev")
    a = lev.device()
    make_list(a, X, "Taxes")
    a.sync()
    assert a.post("files", None) == {"used": 0, "limit": 3 * MB, "file": 2 * MB, "task": 2 * MB}
    a.attach("t0", "large", bytes(2 * MB + 1))
    assert refusal(a.send_files) == 413
    a.uploads.clear()
    one = a.attach("t0", "one", bytes(2 * MB))
    send(a)
    two = a.attach("t0", "two", bytes(MB + 1))
    assert refusal(a.send_files) == 507
    # Whoever pays for more has more.
    c.manage("storage", "lev", "10")
    send(a)
    assert room(a) == (2 * MB + file_length(MB + 1), 10 * MB)
    c.manage("storage", "lev", "-")
    assert room(a) == (2 * MB + file_length(MB + 1), 3 * MB)  # what is there stays
    a.detach("t0", one)
    a.sync()
    assert room(a)[0] == file_length(MB + 1) and [f["id"] for f in a.files_of("t0")] == [two]
    # An upload that is given up leaves nothing.
    three = a.attach("t0", "three", bytes(MB))
    a.post(f"files/{three}", {"size": MB})
    assert room(a)[0] == file_length(MB + 1) + MB
    a.detach("t0", three)
    assert room(a)[0] == file_length(MB + 1) and refusal(lambda: a.post(f"files/{two}/0", bytes(5))) == 422


def test_deleted_files_come_back_or_are_erased(make):
    c = make(ASTERLEO_TEST="keep=0")
    folder = c.db.with_name("files")
    count = lambda: len([p for p in folder.rglob("*") if p.is_file()])
    lev, = people(c, "lev")
    a, b, offline = lev.device(), lev.device(), lev.device()
    make_list(a, X, "Taxes", "Rent", "Trip")
    a.sync()
    ids = [a.attach(f"t{n}", f"{n}", os.urandom(PART + 1)) for n in range(3)]
    send(a)
    for d in (b, offline):
        d.sync()
    before = a.rows["tasks"]["t0"]
    for n in range(3):
        a.change("tasks", f"t{n}", deleted=True)
    a.sync()
    assert room(a)[0] == 0 and count() == 6
    # Undo, and an edit that another device made without knowing of the deletion
    a.write("tasks", "t0", before)
    offline.change("tasks", "t1", title="Rent for May")
    for d in (offline, a, offline, b):
        d.sync()
    assert seen(b) == ["Taxes", "Rent for May"] and room(a)[0] == 2 * file_length(PART + 1)
    c.manage("clean")
    assert [len(b.fetch_file(f"t{n}", ids[n])) for n in range(2)] == [PART + 1] * 2 and count() == 4
    assert refusal(lambda: a.post(f"files/{ids[2]}/0", None)) == 404
    # What nobody has ever needed goes, too.
    lost = a.attach("t0", "lost", bytes(5))
    a.post(f"files/{lost}", {"size": file_length(5)})
    a.post(f"files/{lost}/0", seal_part(bytes(32), lost, bytes(5), 0))
    c.manage("clean")
    assert count() == 4 and room(a)[0] == 2 * file_length(PART + 1)


def test_deleted_files_do_not_pile_up(make):
    c = make(ASTERLEO_MAX_FILES_MB="2")
    lev, = people(c, "lev")
    a = lev.device()
    make_list(a, X, "Taxes")
    a.sync()
    ids = []
    for n in range(5):
        ids.append(a.attach("t0", str(n), bytes(MB)))
        send(a)
        a.detach("t0", ids[-1])
        a.sync()
    kept = {x for x, in c.sql("SELECT id FROM files")}
    assert set(ids[-2:]) <= kept <= set(ids[-3:]) and room(a)[0] == 0


def test_a_repeating_task_keeps_its_files(client):
    lev, = people(client, "lev")
    a, b = lev.device(), lev.device()
    make_list(a, X, "Rent")
    a.change("tasks", "t0", recurrence="monthly", due_date="2027-01-05")
    a.sync()
    id = a.attach("t0", "contract.pdf", b"contract")
    send(a)
    b.sync()
    for d in (a, b):
        d.finish("t0", "t0-next", due_date="2027-02-05")
    a.sync(), b.sync(), a.sync()
    assert [f["id"] for f in b.files_of("t0-next")] == [id] == [f["id"] for f in b.files_of("t0")] and room(a)[0] == file_length(8)
    a.change("tasks", "t0", deleted=True)
    a.sync()
    assert a.fetch_file("t0-next", id) == b"contract" and room(a)[0] == file_length(8)
    a.change("tasks", "t0-next", deleted=True)
    a.sync()
    assert room(a)[0] == 0


def test_files_of_a_shared_list(client):
    lev, anna, oleg = people(client, "lev", "anna", "oleg")
    a, b, c = lev.device(), anna.device(), oleg.device()
    make_list(a, X, "Tickets", "Hotel")
    a.sync()
    one = a.attach("t0", "tickets.pdf", b"tickets")
    send(a)
    assert refusal(lambda: b.post(f"files/{one}/0", None)) == 404
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    c.join(a.link(X, WEB), "Oleg")
    assert b.fetch_file("t0", one) == b"tickets" and (room(a)[0], room(b)[0]) == (file_length(7), 0)
    two = b.attach("t1", "hotel.pdf", b"hotel")
    send(b)
    a.sync(), c.sync()
    assert a.fetch_file("t1", two) == c.fetch_file("t1", two) == b"hotel" and [room(x)[0] for x in (a, b, c)] == [file_length(7), file_length(5), 0]
    # Whoever only has the link sees the name.
    guest = asterleo.visit(a.now, lambda word: lambda path, body: b.post(path, body, word), a.link(X, WEB))
    guest.sync()
    assert files(guest.rows["tasks"]["t0"])[0]["name"] == "tickets.pdf"
    assert refusal(lambda: b.post(f"files/{one}/0", None, guest.keys.word)) == 401
    # Oleg is removed and has no access any more, not even by a row of his own that names the file. Everybody else keeps it.
    a.remove(X, next(m for m, n in a.people(X).items() if n == "Oleg"))
    known = c.rows["tasks"] | c.shared[X].rows["tasks"]
    c.sync()
    make_list(c, Y, "Mine")
    c.change("tasks", "t0", **{FILE + one: known["t0"][FILE + one]})
    c.sync()
    assert refusal(lambda: c.post(f"files/{one}/0", None)) == 404 and room(c)[0] == 0
    b.sync(), a.sync()
    assert b.fetch_file("t0", one) == b"tickets" and [room(x)[0] for x in (a, b)] == [file_length(7), file_length(5)]
    # Anna leaves. Her file stays with the list, and the owner has the room for it.
    b.leave(X)
    a.sync()
    assert a.fetch_file("t1", two) == b"hotel" and [room(x)[0] for x in (a, b)] == [2 * file_length(7), 0]
    assert refusal(lambda: b.post(f"files/{one}/0", None)) == 404


def test_files_move_with_their_task(client):
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X, "Tickets", "Hotel", "Visa")
    make_list(b, Y, name="Private")
    a.sync(), b.sync()
    ids = [a.attach(f"t{n}", f"{n}.pdf", bytes([n]) * 9) for n in range(3)]
    send(a)
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    # Anna takes a task into a list of her own, and Lev takes one back.
    b.change("tasks", "t0", list_id=Y)
    b.sync()
    a.sync()
    a.add("lists", "own", name="Own", position=9.0)
    a.change("tasks", "t1", list_id="own")
    a.sync(), b.sync()
    assert (seen(a), seen(b), seen(b, Y), seen(a, "own")) == (["Visa"], ["Visa"], ["Tickets"], ["Hotel"])
    assert (b.fetch_file("t0", ids[0]), a.fetch_file("t1", ids[1]), b.fetch_file("t2", ids[2])) == (b"\0" * 9, b"\1" * 9, b"\2" * 9)
    assert (room(a)[0], room(b)[0]) == (2 * file_length(9), file_length(9))
    assert refusal(lambda: b.post(f"files/{ids[1]}/0", None)) == 404
    # The list is not shared any more: everything is in the account again.
    a.leave(X)
    b.sync()
    assert a.fetch_file("t2", ids[2]) == b"\2" * 9 and refusal(lambda: b.post(f"files/{ids[2]}/0", None)) == 404


def test_a_file_is_added_while_the_task_moves_or_goes(client):
    lev, = people(client, "lev")
    a, b = lev.device(), lev.device()
    make_list(a, X, "Tickets", "Hotel", "Visa")
    a.sync(), b.sync()
    ids = [b.attach(f"t{n}", f"{n}.pdf", b"file") for n in range(3)]
    a.share(X, "Lev")
    a.change("tasks", "t1", deleted=True)
    a.sync()
    b.send_files()  # b knows nothing of it yet, and adding a file is an edit: it brings the task back
    b.sync(), a.sync(), b.sync()
    for d in (a, b):
        assert seen(d) == ["Tickets", "Hotel", "Visa"] and [d.fetch_file(f"t{n}", ids[n]) for n in range(3)] == [b"file"] * 3
    c = b.attach("t2", "late.pdf", b"late")
    b.change("tasks", "t2", deleted=True)
    b.sync()
    b.send_files()
    assert b.uploads == {} and refusal(lambda: b.post(f"files/{c}/0", None)) == 404


def test_the_key_is_replaced_and_the_files_stay(client):
    """Of the account that has lost its code, and of a shared list."""
    lev, = people(client, "lev")
    a = lev.device()
    make_list(a, X, "Taxes")
    a.sync()
    id = a.attach("t0", "a", b"taxes")
    send(a)
    old, a.keys = a.keys, asterleo.Keys(asterleo.new_secret())
    assert a.post("key", {"check": a.keys.check, "replaces": old.check}) == {"check": a.keys.check}
    assert room(a)[0] == 0
    a.start_over()
    a.sync()
    assert a.fetch_file("t0", id) == b"taxes" and room(a)[0] == file_length(5)
    a.share(X, "Lev")
    a.remove(X)
    assert a.fetch_file("t0", id) == b"taxes" and room(a)[0] == file_length(5)


def test_an_account_is_deleted(client):
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X, "Tickets")
    a.add("tasks", "own", list_id="inbox", title="Own", note="")
    a.sync()
    one, two = a.attach("t0", "shared", b"shared"), a.attach("own", "own", b"own")
    send(a)
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    assert client.post("/api/account/delete", {}, a.token).status == 200
    b.sync()
    assert b.fetch_file("t0", one) == b"shared" and room(b)[0] == file_length(6)
    if client.db:
        for _ in range(100):
            if not list(client.db.parent.rglob(two)):
                break
            __import__("time").sleep(0.05)
        assert not list(client.db.parent.rglob(two)) and list(client.db.parent.rglob(one))


def test_the_server_is_restored(make, tmp_path):
    """From a copy that is older than a file: the file is still on the disk."""
    c = make()
    lev, = people(c, "lev")
    a, b = lev.device(), lev.device()
    make_list(a, X, "Taxes")
    a.sync()
    c.manage("copy", str(tmp_path / "copy.db"))
    id = a.attach("t0", "a", b"x" * (PART + 9))
    send(a)
    c.stop()
    for x in ("", "-wal", "-shm"):
        (c.db.parent / (c.db.name + x)).unlink(missing_ok=True)
    (tmp_path / "copy.db").rename(c.db)
    c.start()
    a.sync(), b.sync()
    for _ in range(100):
        if c.sql("SELECT 1 FROM needs"):
            break
        __import__("time").sleep(0.05)
    assert b.fetch_file("t0", id) == b"x" * (PART + 9) and room(b)[0] == file_length(PART + 9)


def test_strangers(client):
    lev, anna = people(client, "lev", "anna")
    a, b = lev.device(), anna.device()
    make_list(a, X, "Taxes")
    a.sync()
    id = a.attach("t0", "a", b"taxes")
    send(a)
    for path, body in ((f"files/{id}", {"size": file_length(5)}), (f"files/{id}/0", bytes(file_length(5) + SEAL)), (f"files/{id}/0", None)):
        assert refusal(lambda: b.post(path, body)) in (404, 409)
        r = client.request("PUT" if isinstance(body, bytes) else "GET" if body is None else "POST", f"/api/{path}", body if isinstance(body, bytes) else b"{}" if body else None, {"Content-Type": "application/json"})
        assert r.status == 401
    b.post(f"files/{id}/delete", {})
    a.post(f"files/{id}/delete", {})  # it is needed
    assert a.fetch_file("t0", id) == b"taxes"
    for wrong in ("x", "..%2f..%2fx", "A" * 32, str(uuid.uuid4())):
        assert refusal(lambda: a.post(f"files/{wrong}", {"size": 5})) in (404, 422)
    for size in (0, -1, "5", None, 1.5, 1 << 60):
        assert refusal(lambda: a.post(f"files/{'ab' * 16}", {"size": size})) in (413, 422)
    item = {"id": "ab" * 16, "rev": 0, "data": "AAAA"}
    for wrong in (["x"], "ab" * 16, [5], ["ab" * 16] * 1001):
        assert client.post("/api/sync", {"protocol": 3, "key": a.keys.check, "items": [item | {"files": wrong}]}, login(client, "lev")).status == 422


@pytest.mark.parametrize("seed", range(5))
def test_many_random_moves(client, seed):
    """Whatever happens: every device can open every file that it shows, and everybody has as much room as they should."""
    rng = random.Random(seed)
    lev, anna = people(client, "lev", "anna")
    a, a2, b = lev.device(), lev.device(), anna.device()
    make_list(a, X, "0", "1", "2", "3")
    a.add("lists", "own", name="Own", position=9.0)
    make_list(b, Y, name="Private")
    a.sync(), b.sync()
    a.share(X, "Lev")
    b.join(a.link(X, WEB), "Anna")
    a2.sync()
    content = {}
    for _ in range(120):
        d = rng.choice((a, a2, b))
        tasks = [t["id"] for t in d.tasks()]
        t = rng.choice(tasks) if tasks else None
        what = rng.choice(("attach", "attach", "send", "sync", "sync", "move", "delete", "detach", "undo", "new"))
        if what == "new" or t is None:
            d.new_task(f"n{rng.random()}", rng.choice([X, Y if d is b else "own"]), title="n")
        elif what == "attach":
            data = rng.randbytes(rng.randrange(50))
            content[d.attach(t, "x", data)] = data
        elif what == "send":
            d.send_files()
        elif what == "sync":
            d.sync()
        elif what == "move":
            d.change("tasks", t, list_id=rng.choice([X, Y if d is b else "own"]))
        elif what == "delete":
            d.gone = next(x for x in d.tasks() if x["id"] == t)
            d.change("tasks", t, deleted=True)
        elif what == "undo" and hasattr(d, "gone"):
            row = d.gone
            s = d._is_shared(row["list_id"])
            if d.place("tasks", row["id"]) is None and not d._live("tasks", row["id"]):
                (s or d).write("tasks", row["id"], {k: v for k, v in row.items() if not s or k not in asterleo.PERSONAL} | {"deleted": False})
        elif files_here := d.files_of(t):
            d.detach(t, rng.choice(files_here)["id"])
    for _ in range(3):
        for d in (a, a2, b):
            send(d)
    # The list is the same everywhere. If one device has taken a task out of it while another one has brought it back there, it is in
    # both places, and whoever has it in the account sees it there.
    assert a.shared[X].rows == a2.shared[X].rows == b.shared[X].rows
    shown = 0
    for d in (a, a2, b):
        for t in d.tasks():
            for f in files(t):
                assert d.fetch_file(t["id"], f["id"]) == content[f["id"]]
                shown += 1
    own = [{f["id"] for t in d.live("tasks") for f in files(t)} for d in (a, b)]
    shared = {f["id"] for t in a.shared[X].live("tasks") for f in files(t)}
    used = (room(a)[0] + room(b)[0]) // file_length(1) - len(own[0]) - len(own[1])
    assert len(shared - own[0] - own[1]) <= used <= len(shared) and room(a) == room(a2) and shown > 3
