"""What somebody who means harm would try. The same for the cloud server: cloud/test/test_cloud.py."""

import http.client
import json
import threading
import time

import pytest
import uvicorn
from app import auth, db, main, maintenance, manage, sso
from test_server import SECRET, client, login  # noqa: F401
from runleo import Keys

KEY = Keys(SECRET).check


def body(**more):
    return {"protocol": 3, "key": KEY, "cursor": "", "items": []} | more


def item(n=1, data="a", rev=0):
    return {"id": f"{n:032x}", "rev": rev, "data": data}


@pytest.fixture
def live(client):  # noqa: F811
    """A real server on a port of its own, which trusts no proxy: the address of the visitor is the one of the connection."""
    server = uvicorn.Server(uvicorn.Config(main.app, port=0, log_level="error", proxy_headers=True, forwarded_allow_ips="10.0.0.0/8", ws_max_size=1024, lifespan="off"))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    while not server.started:
        time.sleep(0.01)
    yield server.servers[0].sockets[0].getsockname()[1]
    server.should_exit = True
    thread.join(5)


def guess(port, n, results, **headers):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=30)
    c.request("POST", "/api/login", json.dumps({"username": "lev", "password": f"wrong {n}"}), {"Content-Type": "application/json"} | headers)
    results.append(c.getresponse().status)


def test_guessing_at_the_same_moment_and_from_forged_addresses(live):
    results = []
    threads = [threading.Thread(target=guess, args=(live, i, results), kwargs={"X-Forwarded-For": f"203.0.113.{i}"}) for i in range(60)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert results.count(401) <= 10 and results.count(401) + results.count(429) == 60


def test_guessing_from_many_addresses(client, monkeypatch):  # noqa: F811
    monkeypatch.setattr(main, "name_throttle", auth.LoginThrottle(max_failures=100, window_s=3600))
    addresses = iter(f"198.51.{i // 5 // 250}.{i // 5 % 250}" for i in range(1000))
    monkeypatch.setattr(main, "client_address", lambda _: next(addresses))
    monkeypatch.setattr(auth, "verify_password", lambda *_: False)
    answers = [client.post("/api/login", json={"username": "lev", "password": "x"}).status_code for _ in range(300)]
    assert answers.count(401) == 100 and answers[-1] == 429


def test_a_success_forgets_failures():
    throttle = auth.LoginThrottle(3)
    assert throttle.attempt("a") and throttle.attempt("a")
    throttle.succeeded("a")
    assert throttle.attempt("a") and throttle.attempt("a") and not throttle.attempt("a")
    throttle.succeeded("a", forget=True)
    assert throttle.attempt("a") and throttle._attempts.keys() == {"a"}


def test_strangers_cannot_send_much(client):  # noqa: F811
    large = json.dumps(body(items=[item(data="A" * 200_000)]))
    h = {"Content-Type": "application/json"}
    for path in ("login", "key", "oauth/token", "oauth/apple", "logout", "account/delete"):
        assert client.post(f"/api/{path}", content=large, headers=h).status_code == 413
    assert client.post("/api/sync", content=large, headers=h).status_code == 401
    assert client.post("/api/sync", content=b"{", headers=h | {"Content-Length": "9" * 40}).status_code == 413
    signed_in = h | login(client)
    client.post("/api/key", headers=signed_in, json={"check": KEY})
    assert client.post("/api/sync", content=large, headers=signed_in).status_code == 200
    user = db.connect().execute("SELECT id FROM users").fetchone()[0]
    main._large[user] = main.MAX_LARGE
    r = client.post("/api/sync", content=large, headers=signed_in)
    assert (r.status_code, r.headers["retry-after"]) == (429, "5") and client.post("/api/sync", json=body(), headers=signed_in).status_code == 200
    del main._large[user]


@pytest.mark.parametrize("text", [
    "[" * 50_000, '{"username":' + "[" * 50_000, '{"username":1e999,"password":"x"}', '{"username":"\\ud800","password":"\\ud800"}', "null", "", '"x"', '{"username":{},"password":[]}'])
def test_broken_requests(client, text):  # noqa: F811
    h = {"Content-Type": "application/json"}
    r = client.post("/api/login", content=text, headers=h)
    assert r.status_code in (400, 422)
    r = client.post("/api/sync", content=text, headers=h | login(client))
    assert r.status_code in (422, 426), r.text


def test_wrong_rows(client):  # noqa: F811
    h = login(client)
    client.post("/api/key", headers=h, json={"check": KEY})
    for wrong in (item(data="<script>"), item(data="ж"), item(data="\0"), item(rev=-1), item(rev=2**63), item() | {"id": "../1"}, item() | {"id": "A" * 32}):
        r = client.post("/api/sync", headers=h, json=body(items=[wrong]))
        assert r.status_code == 422 and wrong["id"] not in r.text and "script" not in r.text
    assert client.post("/api/sync", headers=h, json=body(cursor="1.2.' OR 1=1 --")).json()["reset"] is True
    assert client.post("/api/login", json={"username": "lev", "password": ["secret-word"]}).json() == {"detail": "Wrong request: password"}


def test_nobody_reaches_the_rows_of_others(client):  # noqa: F811
    conn = db.connect()
    auth.create_user(conn, "mallory", "correct horse")
    a, b = login(client), login(client, "mallory")
    client.post("/api/key", headers=a, json={"check": KEY})
    mine = client.post("/api/sync", headers=a, json=body(items=[item(data="secret")])).json()
    # Even with the same key, the same name of the row and the cursor of the other one
    client.post("/api/key", headers=b, json={"check": KEY})
    theirs = client.post("/api/sync", headers=b, json=body(cursor=mine["cursor"], items=[item(data="evil", rev=1)])).json()
    assert theirs["reset"] and "secret" not in json.dumps(theirs)
    client.post("/api/key", headers=b, json={"check": "f" * 32, "replaces": KEY})
    client.post("/api/logout/all", headers=b)
    assert client.post("/api/sync", headers=a, json=body()).json()["items"] == [item(data="secret", rev=2)]


def test_history_does_not_grow_with_the_rows(client, monkeypatch):  # noqa: F811
    h = login(client)
    client.post("/api/key", headers=h, json={"check": KEY})
    rev, conn = 0, db.connect()
    for k in range(6):
        reply = client.post("/api/sync", headers=h, json=body(items=[item(n, str(k), rev and rev + n) for n in range(500)])).json()
        rev = min(reply["accepted"].values())
    assert conn.execute("SELECT count(*) FROM heads").fetchone()[0] == 7
    monkeypatch.setattr(maintenance, "MAX_HEADS", 3)
    maintenance.run_once()
    assert conn.execute("SELECT count(*), max(rev) FROM heads").fetchone()[:] == (3, rev + 499)
    assert client.post("/api/sync", headers=h, json=body(cursor=reply["cursor"])).json()["reset"] is False


def test_devices_are_limited(client, monkeypatch):  # noqa: F811
    monkeypatch.setattr(auth, "MAX_DEVICES", 3)
    devices = [login(client) for _ in range(5)]
    assert [client.post("/api/key", headers=h, json={}).status_code for h in devices] == [401, 401, 200, 200, 200]


def test_headers(client, monkeypatch):  # noqa: F811
    r = client.get("/api/health")
    assert r.headers["x-content-type-options"] == "nosniff" and "default-src 'none'" in r.headers["content-security-policy"] and "strict-transport-security" not in r.headers
    monkeypatch.setenv("RUNLEO_DOMAIN", "todo.example.com")
    monkeypatch.setenv("RUNLEO_OPERATOR", "Lev <script>")
    monkeypatch.setenv("RUNLEO_CONTACT", "a@example.com")
    r = client.get("/privacy")
    assert "<script" not in r.text and "frame-ancestors 'none'" in r.headers["content-security-policy"] and r.headers["strict-transport-security"]


def test_many_unfinished_sign_ins(monkeypatch):
    monkeypatch.setattr(sso, "MAX_PENDING", 100)
    once = sso.Once(60)
    keys = [once.put(i) for i in range(150)]
    assert once.take(keys[0]) is None and once.take(keys[-1]) == 149 and once.take(keys[-1]) is None and len(once._items) == 99
    once.ttl = -1
    once.put(1)
    once.ttl = 60
    assert once.take(once.put(2)) == 2


def test_the_live_connection_takes_no_large_messages(live, client):  # noqa: F811
    from websockets.exceptions import ConnectionClosed
    from websockets.sync.client import connect
    h = login(client)
    client.post("/api/key", headers=h, json={"check": KEY})
    with connect(f"ws://127.0.0.1:{live}/api/live?key={KEY}", additional_headers=h) as ws:
        assert json.loads(ws.recv()) == {"rev": 1}
        ws.send(b"\0\1")  # not a text
        ws.send("x" * 100_000)
        with pytest.raises(ConnectionClosed):
            ws.recv(timeout=5)
    assert client.get("/api/health").status_code == 200


def test_administration_runs_as_the_owner_of_the_data(tmp_path, monkeypatch):
    db.set_db_path(tmp_path / "t.db")
    done = []
    monkeypatch.setattr(manage.os, "getuid", lambda: 0)
    monkeypatch.setattr(manage.Path if hasattr(manage, "Path") else type(tmp_path), "stat", lambda _s, **_k: type("S", (), {"st_uid": 10001, "st_gid": 10002, "st_mode": 0o40755}))
    for name in ("setgroups", "setgid", "setuid"):
        monkeypatch.setattr(manage.os, name, lambda x, name=name: done.append((name, x)))
    manage.become_owner()
    assert done == [("setgroups", []), ("setgid", 10002), ("setuid", 10001)]
