"""What somebody who means harm would try. The same for the cloud server: cloud/test/test_cloud.py."""

import http.client
import json
import os
import socket
import sys
import tempfile
import threading
import time
from pathlib import Path

import pytest
from service import Service
from test_server import SECRET, login

from asterleo import Keys

KEY = Keys(SECRET).check


def body(**more):
    return {"protocol": 3, "key": KEY, "cursor": "", "items": []} | more


def item(n=1, data="a", rev=0):
    return {"id": f"{n:032x}", "rev": rev, "data": data}


def raw(c, text: bytes, wait: float = 5) -> bytes:
    """Sends exactly this and returns what comes back until the server hangs up."""
    with socket.create_connection(("127.0.0.1", c.port), timeout=wait) as s:
        s.sendall(text)
        got = b""
        try:
            while part := s.recv(65536):
                got += part
        except TimeoutError:
            pass
        return got


def test_guessing_at_the_same_moment_and_from_forged_addresses(make):
    c = make(FORWARDED_ALLOW_IPS="10.0.0.0/8")  # it trusts no proxy here: the address of the visitor is the one of the connection
    results = []
    guess = lambda i: results.append(c.post("/api/login", {"username": "lev", "password": f"wrong {i}"}, {"X-Forwarded-For": f"203.0.113.{i}"}).status)
    threads = [threading.Thread(target=guess, args=(i,)) for i in range(60)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert results.count(401) <= 10 and results.count(401) + results.count(429) == 60


def test_guessing_from_many_addresses(client):
    """The proxy on this computer is trusted, so every address counts for itself. The name counts, too."""
    answers = [client.post("/api/login", {"username": "lev", "password": "x"}, {"X-Forwarded-For": f"6.6.6.6, 198.51.100.{i // 5}"}).status for i in range(130)]
    assert answers.count(401) == 100 and answers[-1] == 429


def test_a_stranger_does_not_learn_which_names_exist(client):
    client.manage("adduser", "anna", keys="correct horse\n")
    client.sql("UPDATE users SET password_hash = '' WHERE username = 'anna'")  # signs in with Google
    times = {}
    for name in ("lev", "anna", "nobody"):
        start = time.perf_counter()
        r = [client.post("/api/login", {"username": name, "password": "x"}) for _ in range(5)]
        times[name] = time.perf_counter() - start
        assert {(x.status, x.text) for x in r} == {(401, '{"detail":"Wrong username or password"}')}
    assert max(times.values()) < 3 * min(times.values()), times


def test_strangers_cannot_send_much(client):
    large = json.dumps(body(items=[item(data="A" * 200_000)]))
    for path in ("login", "key", "oauth/token", "oauth/apple", "logout", "account/delete"):
        assert client.post(f"/api/{path}", content=large).status == 413
    assert client.post("/api/sync", content=large).status == 401
    # The answer comes before the body has been sent.
    head = b"POST /api/sync HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer x\r\nConnection: close\r\nContent-Length: %d\r\n\r\n"
    assert b" 401 " in raw(client, head % 5_000_000).split(b"\r\n")[0]
    assert b" 413 " in raw(client, head % (8 * 2**20 + 1)).split(b"\r\n")[0] and b" 400 " in raw(client, head.replace(b"%d", b"9" * 40)).split(b"\r\n")[0]
    assert b" 411 " in raw(client, b"POST /api/sync HTTP/1.1\r\nHost: x\r\nConnection: close\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n").split(b"\r\n")[0]
    h = login(client)
    client.post("/api/key", {"check": KEY}, h)
    assert client.post("/api/sync", content=large, headers=h).status == 200
    # A device may not begin many large requests at the same time.
    begun = []
    for _ in range(3):
        s = socket.create_connection(("127.0.0.1", client.port))
        s.sendall(b"POST /api/sync HTTP/1.1\r\nHost: x\r\nAuthorization: %s\r\nContent-Length: 5000000\r\n\r\n{" % h["Authorization"].encode())
        begun.append(s)
    time.sleep(0.3)
    r = client.post("/api/sync", content=large, headers=h)
    assert (r.status, r.headers["Retry-After"]) == (429, "5") and client.post("/api/sync", body(), h).status == 200
    [s.close() for s in begun]
    time.sleep(0.3)
    assert client.post("/api/sync", content=large, headers=h).status == 200


@pytest.mark.parametrize("text", [
    "[" * 50_000, '{"username":' + "[" * 50_000, '{"username":1e999,"password":"x"}', '{"username":"\\ud800","password":"\\ud800"}', "null", "", '"x"', '{"username":{},"password":[]}', '{"protocol":3,"items":' + "[" * 50_000])
def test_broken_requests(client, text):
    r = client.post("/api/login", content=text)
    assert r.status in (400, 422)
    r = client.post("/api/sync", content=text, headers=login(client))
    assert r.status in (422, 426), r.text
    assert client.post("/api/sync", content=text, headers={"Authorization": "Bearer x"}).status == 401


def test_wrong_rows(client):
    h = login(client)
    client.post("/api/key", {"check": KEY}, h)
    for wrong in (item(data="<script>"), item(data="ж"), item(data="\0"), item(rev=-1), item(rev=2**53), item(rev=2**63), item() | {"id": "../1"}, item() | {"id": "A" * 32}):
        r = client.post("/api/sync", body(items=[item(2), wrong]), h)
        assert r.status == 422 and wrong["id"] not in r.text and "script" not in r.text
    assert client.post("/api/sync", body(items=[item(2), item(data="!")]), h).json() == {"detail": "Wrong request: items.1.data"}
    assert client.post("/api/sync", body(items=[item(n) for n in range(1001)]), h).status == 422 and client.post("/api/sync", body(key="k" * 101), h).status == 422
    assert client.sql("SELECT count(*) FROM items") == [(0,)]
    for cursor in ("1.2.' OR 1=1 --", "1.1", "1.1.x.y", "-1.1.x", "+1.1.x", "9" * 40 + ".1.x", "٣.1.x"):
        assert client.post("/api/sync", body(cursor=cursor), h).json()["reset"] is True, cursor
    assert client.post("/api/login", {"username": "lev", "password": ["secret-word"]}).json() == {"detail": "Wrong request: password"}


def test_nobody_reaches_the_rows_of_others(client):
    client.manage("adduser", "mallory", keys="correct horse\n")
    a, b = login(client), login(client, "mallory")
    client.post("/api/key", {"check": KEY}, a)
    mine = client.post("/api/sync", body(items=[item(data="secret")]), a).json()
    # Even with the same key, the same name of the row and the cursor of the other one
    client.post("/api/key", {"check": KEY}, b)
    theirs = client.post("/api/sync", body(cursor=mine["cursor"], items=[item(data="evil", rev=1)]), b).json()
    assert theirs["reset"] and "secret" not in json.dumps(theirs)
    client.post("/api/key", {"check": "f" * 32, "replaces": KEY}, b)
    client.post("/api/logout/all", headers=b)
    assert client.post("/api/sync", body(), a).json()["items"] == [item(data="secret", rev=2)]


def test_history_does_not_grow_with_the_rows(client):
    h = login(client)
    client.post("/api/key", {"check": KEY}, h)
    rev = 0
    for k in range(6):
        reply = client.post("/api/sync", body(items=[item(n, str(k), rev and rev + n) for n in range(500)]), h).json()
        rev = min(reply["accepted"].values())
    assert client.sql("SELECT count(*) FROM heads") == [(7,)]
    client.restart(ASTERLEO_TEST="heads=3")
    for _ in range(200):
        if client.sql("SELECT count(*), max(rev) FROM heads") == [(3, rev + 499)]:
            break
        time.sleep(0.02)
    else:
        raise AssertionError(client.sql("SELECT rev FROM heads"))
    assert client.post("/api/sync", body(cursor=reply["cursor"]), h).json()["reset"] is False


def test_devices_are_limited(make):
    client = make(ASTERLEO_TEST="devices=3")
    devices = [login(client) for _ in range(5)]
    assert [client.post("/api/key", {}, h).status for h in devices] == [401, 401, 200, 200, 200]


def test_headers(make):
    r = make().get("/api/health")
    assert r.headers["X-Content-Type-Options"] == "nosniff" and "default-src 'none'" in r.headers["Content-Security-Policy"] and "Strict-Transport-Security" not in r.headers
    c = make(ASTERLEO_DOMAIN="todo.example.com", ASTERLEO_OPERATOR="Lev <script>", ASTERLEO_CONTACT="a@example.com")
    r = c.get("/privacy")
    assert "<script" not in r.text and "frame-ancestors 'none'" in r.headers["Content-Security-Policy"] and r.headers["Strict-Transport-Security"]
    for path, status in (("/nothing", 404), ("/api/login", 405)):
        r = c.get(path)
        assert r.status == status and r.json().keys() == {"detail"} and r.headers["X-Content-Type-Options"] == "nosniff"


def test_the_log_tells_no_secrets(client):
    client.get("/api/oauth/callback/google", state="secret-state", code="secret-code")
    h = login(client)
    client.post("/api/sync", body(), h)
    line = client.log("/api/oauth/callback/google")
    client.log('"POST /api/sync" 409')
    everything = "".join(client.lines)
    assert "127.0.0.1" in line and "secret" not in everything and h["Authorization"].split()[1] not in everything and "correct horse" not in everything


def test_the_live_connection_takes_no_large_messages(client):
    from websockets.exceptions import ConnectionClosed
    from websockets.sync.client import connect
    h = login(client)
    client.post("/api/key", {"check": KEY}, h)
    with connect(f"ws://127.0.0.1:{client.port}/api/live?key={KEY}", additional_headers=h) as ws:
        assert json.loads(ws.recv()) == {"rev": 1}
        ws.send(b"\0\1")  # not a text
        ws.send("x" * 100_000)
        with pytest.raises(ConnectionClosed):
            ws.recv(timeout=5)
    assert client.get("/api/health").status == 200


def test_connections_that_do_nothing_do_not_stop_the_others(client):
    lazy = [socket.create_connection(("127.0.0.1", client.port)) for _ in range(300)]
    for s in lazy[:150]:
        s.sendall(b"POST /api/login HTTP/1.1\r\nHost: x\r\nContent-Length: 1000\r\n\r\n{")
    started = time.perf_counter()
    assert client.get("/api/health").status == 200 and status_of(client) == 200 and time.perf_counter() - started < 2
    [s.close() for s in lazy]
    c = http.client.HTTPConnection("127.0.0.1", client.port)  # one connection, many requests
    for _ in range(5):
        c.request("GET", "/api/health")
        assert c.getresponse().read()
    c.close()
    client.stop()  # and it comes to an end in time


def status_of(c) -> int:
    h = login(c)
    c.post("/api/key", {"check": KEY}, h)
    return c.post("/api/sync", body(), h).status


@pytest.mark.skipif(sys.platform != "linux" or os.geteuid() != 0, reason="only root can give up its rights")
def test_the_program_gives_up_the_rights_of_root():
    with tempfile.TemporaryDirectory(dir="/tmp") as folder:  # the folders of pytest are closed to other users
        os.chmod(folder, 0o755)
        c = Service(Path(folder), ASTERLEO_UID="10001").start()
        try:
            check_rights(c)
        finally:
            c.stop(hard=True)


def check_rights(c):
    status = dict(line.split(":\t") for line in open(f"/proc/{c.process.pid}/status").read().splitlines() if ":\t" in line)
    assert status["Uid"].split() == status["Gid"].split() == ["10001"] * 4 and status["Groups"].strip() == "" and int(status["CapEff"], 16) == int(status["CapPrm"], 16) == int(status["CapBnd"], 16) == 0
    assert status["NoNewPrivs"] == "1"
    # New files next to the database belong to its owner, also those of the commands.
    c.stop()
    c.settings.pop("ASTERLEO_UID")
    c.manage("adduser", "anna", keys="correct horse\n")
    c.manage("copy", str(c.db.parent / "copy.db"))
    files = list(c.db.parent.rglob("*"))
    assert len(files) >= 2 and {f.stat().st_uid for f in (c.db.parent, *files)} == {10001} and all(f.stat().st_mode & 0o077 == 0 for f in files)
