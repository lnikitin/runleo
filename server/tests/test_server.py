import base64
import hashlib
import html
import json
import sqlite3
import sys
import threading
import time
from datetime import date
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils
from fastapi.testclient import TestClient

sys.path[:0] = [str(Path(__file__).parents[1]), str(Path(__file__).parents[1] / "tools")]
import fake_microsoft  # noqa: E402
import import_ms_todo as imp  # noqa: E402
import runleo  # noqa: E402
from app import auth, db, main, maintenance, sso, sync as sync_mod  # noqa: E402



@pytest.fixture
def client(tmp_path, monkeypatch):
    db.set_db_path(tmp_path / "t.db")
    monkeypatch.setenv("RUNLEO_USER", "lev")
    monkeypatch.setenv("RUNLEO_PASSWORD", "correct horse")
    main.throttle = auth.LoginThrottle()
    main.address_throttle = auth.LoginThrottle(max_failures=100)
    with TestClient(main.app) as c:
        yield c


def login(c, user="lev", password="correct horse"):
    r = c.post("/api/login", json={"username": user, "password": password})
    assert r.status_code == 200, r.text
    return {"Authorization": "Bearer " + r.json()["token"]}


SECRET = bytes(range(16))


def device(c, h, secret=SECRET):
    def post(path, body):
        r = c.post(f"/api/{path}", headers=h, json=body)
        assert r.status_code == 200, r.text
        return r.json()

    app = runleo.connect(lambda: int(time.time() * 1000), post, secret)
    app.sync(check=True)
    return app


def add(app, title="Task", id="t1"):
    app.add("tasks", id, list_id=app.home()["id"], title=title, note="", position=0.0)
    app.sync()


def titles(app):
    return [t["title"] for t in app.live("tasks")]


def status(c, h):
    return c.post("/api/sync", headers=h, json={"protocol": 3, "key": runleo.Keys(SECRET).check}).status_code


def test_auth(client):
    assert status(client, {}) == 401
    h = login(client)
    assert client.post("/api/logout", headers=h).status_code == 200
    assert status(client, h) == 401
    for _ in range(10):
        assert client.post("/api/login", json={"username": "lev", "password": "x"}).status_code == 401
    assert client.post("/api/login", json={"username": "lev", "password": "x"}).status_code == 429


def test_import(client):
    dt = lambda s: {"dateTime": s, "timeZone": "UTC"}
    t = {"id": "A", "title": "Rent", "status": "notStarted", "importance": "high", "isReminderOn": True,
         "body": {"content": " text \r\n"}, "createdDateTime": "2026-01-01T00:00:00.1234567Z",
         "lastModifiedDateTime": "2026-01-02T00:00:00Z", "dueDateTime": dt("2026-02-28T16:00:00.0000000"),
         "reminderDateTime": dt("2026-03-01T01:00:00.0000000"), "hasAttachments": True,
         "recurrence": {"pattern": {"type": "absoluteMonthly", "interval": 1, "dayOfMonth": 1}, "range": {"type": "noEnd"}},
         "checklistItems": [{"id": "s", "displayName": "step", "isChecked": True}]}
    src = [{"id": "L0", "displayName": "Tasks", "wellknownListName": "defaultList", "tasks": [t]},
           {"id": "L1", "displayName": "Home", "wellknownListName": "none", "tasks": []}]
    app = device(client, login(client))
    default = app.home()["id"]
    data, look = imp.convert(src, default, imp.ZoneInfo("Asia/Manila"))
    assert app.bring(data)["added"] == 1
    app.sync()
    other = device(client, login(client))
    got = other.live("tasks")
    assert len(got) == 1 and len(other.live("lists")) == 2 and look == {"recurrence": [], "attachments": [got[0]["id"]]}
    assert (got[0]["due_date"], got[0]["note"], got[0]["list_id"]) == ("2026-03-01", "text", default)
    assert json.loads(got[0]["recurrence"]) == {"freq": "monthly", "interval": 1, "day": 1}
    assert other.live("steps")[0]["is_completed"] is True
    # Imported again: what has been changed in RunLeo stays.
    other.edit("tasks", got[0]["id"], title="Rent and water")
    other.set_note(got[0]["id"], "text\nmore", "text")
    other.edit("lists", data["lists"][0]["id"], name="House")
    other.sync()
    before = db.connect().execute("SELECT max(rev) FROM items").fetchone()[0]
    app.sync()
    assert app.bring(data)["same"] == 1
    app.sync()
    assert (titles(app), app.live("tasks")[0]["note"]) == (["Rent and water"], "text\nmore")
    assert [x["name"] for x in app.live("lists")] == ["Tasks", "House"]
    assert db.connect().execute("SELECT max(rev) FROM items").fetchone()[0] == before


@pytest.mark.parametrize("token", ["expand", "plain"])
def test_import_reads_everything(monkeypatch, token):
    server = fake_microsoft.ThreadingHTTPServer(("127.0.0.1", 0), fake_microsoft.Microsoft)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    monkeypatch.setattr(imp, "GRAPH", f"http://127.0.0.1:{server.server_port}/v1.0/me/todo/lists")
    try:
        assert imp.download(token) == fake_microsoft.account()
    finally:
        server.shutdown()


def test_import_again(client):
    app = device(client, login(client))
    rows = imp.convert(fake_microsoft.account(), app.home()["id"], imp.ZoneInfo("Asia/Manila"))[0]
    total = len(rows["tasks"])
    assert app.bring(rows) == {"added": total, "changed": 0, "same": 0, "deleted": 0}
    app.sync()
    # Another device deletes one task and changes another one. The same import there does not undo it.
    other = device(client, login(client))
    first, second = (t["id"] for t in rows["tasks"][:2])
    other.edit("tasks", first, deleted=True)
    other.edit("tasks", second, title="Mine")
    assert other.bring(rows) == {"added": 0, "changed": 0, "same": total - 1, "deleted": 1}
    assert other.bring(rows, restore=True)["added"] == 1
    other.sync()
    app.sync(check=True)
    assert app.rows["tasks"][second]["title"] == "Mine" and app.rows["tasks"][first]["title"] == rows["tasks"][0]["title"]


# ---------- Google and Microsoft ----------

TENANT = "11111111-2222-3333-4444-555555555555"
OTHER = "99999999-2222-3333-4444-555555555555"
VERIFIER = "v" * 50
LOOPBACK = "http://127.0.0.1:5555/"


@pytest.fixture
def sso_env(monkeypatch):
    for k, v in {
        "RUNLEO_PUBLIC_URL": "https://testserver", "RUNLEO_ALLOWED": "company.com, friend@gmail.com",
        "GOOGLE_CLIENT_ID": "g", "GOOGLE_CLIENT_SECRET": "gs",
        "MICROSOFT_CLIENT_ID": "m", "MICROSOFT_CLIENT_SECRET": "ms", "MICROSOFT_TENANT": TENANT,
    }.items():
        monkeypatch.setenv(k, v)


@pytest.fixture
def web(sso_env, client):
    client.base_url = "https://testserver"
    client.follow_redirects = False
    return client


def google(**kw):
    return {"iss": "https://accounts.google.com", "aud": "g", "sub": "42", "exp": time.time() + 60,
            "email": "anna@company.com", "email_verified": True, "hd": "company.com", **kw}


def microsoft(tid=TENANT, **kw):
    return {"iss": f"https://login.microsoftonline.com/{tid}/v2.0", "aud": "m", "tid": tid, "oid": "o1",
            "exp": time.time() + 60, "email": "anna@company.com", **kw}


def begin(c, provider="google", redirect=LOOPBACK):
    r = c.get(f"/api/oauth/start/{provider}", params={
        "redirect": redirect, "state": "s" * 20, "challenge": sso.s256(VERIFIER), "lang": "ru"})
    assert r.status_code == 302, r.text
    return {k: v[0] for k, v in parse_qs(urlsplit(r.headers["location"]).query).items()}


def go(c, monkeypatch, claims, provider="google", redirect=LOOPBACK):
    """Walk through the browser part and return what the app receives."""
    sent = begin(c, provider, redirect)

    def token_endpoint(url, form):
        assert sso.s256(form["code_verifier"]) == sent["code_challenge"]
        assert form["redirect_uri"] == sent["redirect_uri"] == f"https://testserver/api/oauth/callback/{provider}"
        body = base64.urlsafe_b64encode(json.dumps({"nonce": sent["nonce"], **claims}).encode()).decode().rstrip("=")
        return {"id_token": f"h.{body}.s"}

    monkeypatch.setattr(sso, "_post_form", token_endpoint)
    r = c.get(f"/api/oauth/callback/{provider}", params={"state": sent["state"], "code": "c"})
    assert r.status_code == 302, r.text
    assert r.headers["location"].startswith(LOOPBACK)
    got = {k: v[0] for k, v in parse_qs(urlsplit(r.headers["location"]).query).items()}
    assert got.pop("state") == "s" * 20
    return got


def exchange(c, code, verifier=VERIFIER):
    return c.post("/api/oauth/token", json={"code": code, "verifier": verifier})


def test_sso_creates_a_user_once(web, monkeypatch):
    assert web.get("/api/auth").json() == {"providers": ["google", "microsoft"], "apple": False, "terms": False,
                                           "todo": {"client": "m", "tenant": TENANT}}
    for _ in range(2):
        got = go(web, monkeypatch, google())
        r = exchange(web, got["code"]).json()
        assert r["username"] == "anna@company.com"
        assert exchange(web, got["code"]).status_code == 401  # the code works once
    device(web, {"Authorization": "Bearer " + r["token"]})
    # The same person through Microsoft gets the same tasks; a changed address does not break the link.
    r = exchange(web, go(web, monkeypatch, microsoft(), "microsoft")["code"]).json()
    assert r["username"] == "anna@company.com"
    r = exchange(web, go(web, monkeypatch, google(email="anna.new@company.com"))["code"]).json()
    assert r["username"] == "anna@company.com"
    assert db.connect().execute("SELECT count(*) FROM users").fetchone()[0] == 2
    # There is no password to guess.
    assert web.post("/api/login", json={"username": "anna@company.com", "password": ""}).status_code == 401
    assert web.post("/api/login", json={"username": "anna@company.com", "password": "dummy"}).status_code == 401


@pytest.mark.parametrize("provider, claims, error", [
    ("google", google(email="x@gmail.com", hd=None), "not_allowed"),
    ("google", google(hd=None), "not_allowed"),  # personal account with a company address
    ("google", google(email_verified=False), "no_email"),
    ("google", google(aud="other"), "failed"),
    ("google", google(iss="https://evil"), "failed"),
    ("google", google(nonce="other"), "failed"),
    ("google", google(exp=1), "failed"),
    ("microsoft", microsoft(OTHER), "not_allowed"),
    ("microsoft", microsoft(iss=f"https://login.microsoftonline.com/{OTHER}/v2.0"), "failed"),
])
def test_sso_refusals(web, monkeypatch, provider, claims, error):
    assert go(web, monkeypatch, claims, provider) == {"error": error}
    assert db.connect().execute("SELECT count(*) FROM users").fetchone()[0] == 1


def test_sso_microsoft_multitenant(web, monkeypatch):
    monkeypatch.setenv("MICROSOFT_TENANT", "common")
    # Another organization can claim any address, ours included.
    assert go(web, monkeypatch, microsoft(OTHER), "microsoft") == {"error": "no_email"}
    assert "code" in go(web, monkeypatch, microsoft(OTHER, xms_edov=True), "microsoft")
    # A personal account may carry a company address, so only an exact rule lets it in.
    assert go(web, monkeypatch, microsoft(sso.PERSONAL_TENANT), "microsoft") == {"error": "not_allowed"}
    assert "code" in go(web, monkeypatch, microsoft(sso.PERSONAL_TENANT, email="Friend@gmail.com"), "microsoft")


def test_sso_flow_protection(web, monkeypatch):
    bad = {"state": "s" * 20, "challenge": sso.s256(VERIFIER)}
    for redirect in ["https://evil.com/", "http://127.0.0.1:80@evil.com/", "http://127.0.0.1:5555/x", "javascript:1"]:
        assert web.get("/api/oauth/start/google", params={**bad, "redirect": redirect}).status_code == 400
    sent = begin(web)
    web.cookies.clear()  # someone else's browser
    assert web.get("/api/oauth/callback/google", params={"state": sent["state"], "code": "c"}).status_code == 400
    assert web.get("/api/oauth/callback/google", params={"state": "x", "code": "c"}).status_code == 400
    got = go(web, monkeypatch, google())
    assert exchange(web, got["code"], "w" * 50).status_code == 401  # intercepted code without the secret
    sent = begin(web)
    r = web.get("/api/oauth/callback/google", params={"state": sent["state"], "error": "access_denied"})
    assert "error=cancelled" in r.headers["location"]
    # Android gets a page with a button.
    sent = begin(web, redirect="runleo://auth")
    r = web.get("/api/oauth/callback/google", params={"state": sent["state"], "error": "access_denied"})
    assert r.status_code == 200 and "runleo://auth?error=cancelled&amp;state=" in r.text and "Открыть RunLeo" in r.text


def test_sso_links_existing_user_and_disable(web, monkeypatch):
    h = login(web)
    add(device(web, h))
    conn = db.connect()
    conn.execute("UPDATE users SET email = 'anna@company.com' WHERE username = 'lev'")
    r = exchange(web, go(web, monkeypatch, google())["code"]).json()
    assert r["username"] == "lev"
    h2 = {"Authorization": "Bearer " + r["token"]}
    assert titles(device(web, h2)) == ["Task"]
    auth.set_disabled(conn, auth.find_user(conn, "lev")["id"], True)
    assert status(web, h2) == 401
    assert web.post("/api/login", json={"username": "lev", "password": "correct horse"}).status_code == 401
    assert go(web, monkeypatch, google()) == {"error": "disabled"}


def test_sso_config(sso_env, monkeypatch):
    sso.check_config()
    for name, value in [("RUNLEO_ALLOWED", ""), ("MICROSOFT_TENANT", "company.com"), ("GOOGLE_CLIENT_SECRET", ""),
                        ("RUNLEO_PUBLIC_URL", "")]:
        with monkeypatch.context() as m:
            m.setenv(name, value)
            with pytest.raises(RuntimeError):
                sso.check_config()


def test_throttle_is_per_user(client):
    for _ in range(10):
        client.post("/api/login", json={"username": "other", "password": "x"})
    login(client)


def test_old_database_is_upgraded(tmp_path):
    path = tmp_path / "old.db"
    old = sqlite3.connect(path)
    old.execute("""CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT NOT NULL UNIQUE COLLATE NOCASE,
                   password_hash TEXT NOT NULL, created_at INTEGER NOT NULL)""")
    old.execute("INSERT INTO users (username, password_hash, created_at) VALUES ('lev', 'h', 1)")
    old.execute("CREATE TABLE tasks (id TEXT, title TEXT)")
    old.execute("INSERT INTO tasks VALUES ('t', 'Not encrypted')")
    old.commit()
    old.close()
    db.set_db_path(path)
    conn = db.connect()
    row = conn.execute("SELECT * FROM users").fetchone()
    assert (row["username"], row["email"], row["disabled"], row["key_check"]) == ("lev", None, 0, None)
    assert db.plain_rows(conn) == 1
    db.drop_plain(conn)
    assert db.plain_rows(conn) == 0 and b"Not encrypted" not in path.read_bytes()


# ---------- Public service ----------


@pytest.fixture
def public(web, monkeypatch):
    for k, v in {"RUNLEO_ALLOWED": "*", "MICROSOFT_TENANT": "common", "RUNLEO_OPERATOR": "Lev <b>",
                 "RUNLEO_CONTACT": "hi@example.com"}.items():
        monkeypatch.setenv(k, v)
    sso.check_config()
    main.sync_limit = auth.RateLimit(120, 60)
    main.start_limit = auth.RateLimit(100, 600)
    return web


def name(c, monkeypatch, claims, provider="google"):
    return exchange(c, go(c, monkeypatch, claims, provider)["code"]).json()["username"]


def test_anyone_can_register(public, monkeypatch):
    assert name(public, monkeypatch, google(sub="41", email="new@gmail.com", hd=None)) == "new@gmail.com"
    # Same mailbox owner through both providers: one account.
    assert name(public, monkeypatch, microsoft(sso.PERSONAL_TENANT, email="me@outlook.com"), "microsoft") == "me@outlook.com"
    # An address the provider does not run never reaches the account of the person it names.
    owner = name(public, monkeypatch, google())
    assert owner == "anna@company.com"
    assert name(public, monkeypatch, microsoft(OTHER), "microsoft") == "anna@company.com (Microsoft)"
    assert name(public, monkeypatch, microsoft(OTHER, oid="o2"), "microsoft") == "anna@company.com (Microsoft) 2"
    assert name(public, monkeypatch, microsoft(OTHER, oid="o2"), "microsoft") == "anna@company.com (Microsoft) 2"
    assert name(public, monkeypatch, google(sub="7", hd=None)) == "anna@company.com (Google)"
    assert name(public, monkeypatch, microsoft(OTHER, oid="o3", email=""), "microsoft") == "account (Microsoft)"
    # The other way round: a squatter who came first does not receive the real owner's tasks.
    assert name(public, monkeypatch, microsoft(OTHER, oid="o4", email="late@gmail.com"), "microsoft") == "late@gmail.com (Microsoft)"
    assert name(public, monkeypatch, google(sub="8", email="late@gmail.com", hd=None)) == "late@gmail.com"


def test_public_pages(public, monkeypatch):
    assert public.get("/api/auth").json()["terms"] is True
    for path in ["/", "/privacy", "/terms", "/delete-account"]:
        r = public.get(path)
        assert r.status_code == 200 and "Lev &lt;b&gt;" in r.text and "hi@example.com" in r.text
    monkeypatch.setenv("RUNLEO_CONTACT", "")
    assert public.get("/privacy").status_code == 404
    with pytest.raises(RuntimeError):
        sso.check_config()


def test_delete_account_and_sign_out_everywhere(client):
    a, b = login(client), login(client)
    add(device(client, a))
    assert client.post("/api/logout/all", headers=a).status_code == 200
    assert status(client, b) == 401
    h = login(client)
    assert client.post("/api/account/delete", headers=h).status_code == 200
    assert status(client, h) == 401
    for table in ["users", "tokens", "identities", "items", "heads"]:
        assert db.connect().execute(f"SELECT count(*) FROM {table}").fetchone()[0] == 0


def test_limits(client, monkeypatch):
    main.sync_limit = auth.RateLimit(120, 60)
    h = login(client)
    app = device(client, h)
    monkeypatch.setattr(sync_mod, "MAX_ITEMS", 3)  # the default list is one of them
    add(app, "one", "t1")
    add(app, "two", "t2")
    add(app, "three", "t3")
    app.edit("tasks", "t1", title="edited")
    app.sync()
    assert app.pending() == 1 and app.refused == {("tasks", "t3"): app.rows["tasks"]["t3"]["updated_at"]}
    assert sorted(titles(device(client, h))) == ["edited", "two"]
    big = client.post("/api/sync", headers={**h, "content-length": str(10**9)}, content=b"{}")
    assert big.status_code == 413
    main.sync_limit = auth.RateLimit(2, 60)
    assert [status(client, h) for _ in range(3)] == [200, 200, 429]
    main.sync_limit = auth.RateLimit(120, 60)


def test_backups(client, monkeypatch):
    add(device(client, login(client)))
    monkeypatch.setenv("RUNLEO_BACKUPS", "2")
    for day in range(1, 5):
        maintenance.run_once(date(2099, 1, day))
    files = sorted((db.DB_PATH.parent / "backups").glob("*"))
    assert [f.name for f in files] == ["runleo-2099-01-03.db", "runleo-2099-01-04.db"]
    assert sqlite3.connect(files[1]).execute("SELECT count(*) FROM items").fetchone()[0] == 2


# ---------- Apple ----------


@pytest.fixture
def apple(sso_env, monkeypatch, client):
    """A server with Apple sign-in, and everything it sends to Apple."""
    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())
    for k, v in {"APPLE_TEAM_ID": "TEAM", "APPLE_KEY_ID": "KEY", "APPLE_SERVICE_ID": "io.example.web",
                 "APPLE_PRIVATE_KEY": pem.decode(), "RUNLEO_ALLOWED": "*", "RUNLEO_OPERATOR": "Lev",
                 "RUNLEO_CONTACT": "lev@example.com"}.items():
        monkeypatch.setenv(k, v)
    sso.check_config()
    sent = []
    claims = {"iss": sso.APPLE, "sub": "001.a", "exp": time.time() + 60, "email": "x1@privaterelay.appleid.com",
              "email_verified": "true"}

    def endpoint(url, form):
        head, body, signature = form["client_secret"].split(".")
        raw = base64.urlsafe_b64decode(signature + "==")
        der = utils.encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        key.public_key().verify(der, f"{head}.{body}".encode(), ec.ECDSA(hashes.SHA256()))
        assert json.loads(base64.urlsafe_b64decode(body + "=="))["sub"] == form["client_id"]
        sent.append((url, form))
        token = base64.urlsafe_b64encode(json.dumps({"aud": form["client_id"], **claims}).encode()).decode()
        return {"id_token": f"h.{token}.s", "refresh_token": f"refresh-{form['client_id']}"}

    monkeypatch.setattr(sso, "_post_form", endpoint)
    c = TestClient(main.app, base_url="https://testserver", follow_redirects=False)
    return c, claims, sent


def test_apple_on_iphone(apple):
    c, claims, sent = apple
    assert c.get("/api/auth").json() == {"providers": ["google", "microsoft", "apple"], "apple": True, "terms": True,
                                         "todo": {"client": "m", "tenant": TENANT}}
    nonce = "n" * 32
    claims["nonce"] = hashlib.sha256(nonce.encode()).hexdigest()
    r = c.post("/api/oauth/apple", json={"code": "c1", "nonce": nonce, "device_name": "iPhone"}).json()
    assert r["username"] == "x1@privaterelay.appleid.com"
    assert sent[0][1]["client_id"] == sso.APPLE_APP and "redirect_uri" not in sent[0][1]
    assert c.post("/api/oauth/apple", json={"code": "c1", "nonce": "o" * 32}).json() == {"detail": "failed"}
    h = {"Authorization": "Bearer " + r["token"]}
    device(c, h)
    # Deleting the account withdraws the access to the Apple account.
    assert c.post("/api/account/delete", headers=h).json() == {"ok": True}
    url, form = sent[-1]
    assert url == "https://appleid.apple.com/auth/revoke" and form["token"] == f"refresh-{sso.APPLE_APP}"


def test_apple_in_a_browser(apple):
    c, claims, sent = apple
    ask = begin(c, "apple", "runleo://auth")
    assert ask["response_mode"] == "form_post" and "code_challenge" not in ask
    claims["nonce"] = ask["nonce"]
    r = c.post("/api/oauth/callback/apple", data={"state": ask["state"], "code": "c2"})
    code = parse_qs(html.unescape(r.text).split("runleo://auth?")[1].split('"')[0])["code"][0]
    assert exchange(c, code).json()["username"] == "x1@privaterelay.appleid.com"
    assert sent[-1][1]["client_id"] == "io.example.web"
    ask = begin(c, "apple")
    r = c.post("/api/oauth/callback/apple", data={"state": ask["state"], "error": "user_cancelled_authorize"})
    assert "error=cancelled" in r.headers["location"]


def test_apple_is_off_by_default(client):
    assert client.post("/api/oauth/apple", json={"code": "c", "nonce": "n" * 32}).status_code == 404


def test_web_version(client, monkeypatch, tmp_path):
    """Its pages may talk to the server from their own site; nobody else's may."""
    page = {"Origin": "https://app.example.com"}
    assert "access-control-allow-origin" not in client.get("/api/health", headers=page).headers
    monkeypatch.setenv("RUNLEO_WEB_URL", "https://app.example.com")
    ask = client.options("/api/sync", headers=page | {"Access-Control-Request-Method": "POST"})
    assert ask.status_code == 204 and "authorization" in ask.headers["access-control-allow-headers"]
    for r in (client.get("/api/health", headers=page), client.post("/api/login", headers=page, json={"username": "x", "password": "y"})):
        assert r.headers["access-control-allow-origin"] == "https://app.example.com"
    assert "access-control-allow-origin" not in client.get("/api/health", headers={"Origin": "https://evil.example.com"}).headers
    # Without a site of its own it comes from this server, if the files are there.
    monkeypatch.delenv("RUNLEO_WEB_URL")
    monkeypatch.setenv("RUNLEO_WEB_FILES", str(tmp_path / "web"))
    assert client.get("/app/").status_code == 404
    (tmp_path / "web").mkdir()
    (tmp_path / "secret").write_text("no")
    for name, content in {"index.html": "<p>RunLeo", "main.js": "1", "headers.json": '{"Content-Security-Policy": "default-src \'none\'"}'}.items():
        (tmp_path / "web" / name).write_text(content)
    assert client.get("/app/").text == "<p>RunLeo" and client.get("/app/").headers["content-security-policy"] == "default-src 'none'"
    assert client.get("/app/main.js").headers["content-type"].startswith("text/javascript")
    assert client.get("/app/..%2Fsecret").status_code == client.get("/app/headers.json").status_code == 404
