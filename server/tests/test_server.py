import base64
import hashlib
import html
import json
import sqlite3
import sys
import time
from datetime import date
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils
from fastapi.testclient import TestClient

sys.path[:0] = [str(Path(__file__).parents[1]), str(Path(__file__).parents[1] / "tools")]
import import_ms_todo as imp  # noqa: E402
from app import auth, db, main, maintenance, sso, sync as sync_mod  # noqa: E402

NOW = int(time.time() * 1000)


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


def sync(c, h, since=0, **changes):
    r = c.post("/api/sync", headers=h, json={"since": since, "changes": changes})
    assert r.status_code == 200, r.text
    return r.json()


def task(id="t1", at=NOW, **kw):
    return {"id": id, "list_id": "l", "title": "Task", "updated_at": at, **kw}


def test_auth(client):
    assert client.post("/api/sync", json={"since": 0}).status_code == 401
    h = login(client)
    assert client.post("/api/logout", headers=h).status_code == 200
    assert client.post("/api/sync", headers=h, json={"since": 0}).status_code == 401
    for _ in range(10):
        assert client.post("/api/login", json={"username": "lev", "password": "x"}).status_code == 401
    assert client.post("/api/login", json={"username": "lev", "password": "x"}).status_code == 429


def test_view_themes(client):
    a, b = login(client), login(client)
    sync(client, a, views=[{"id": "v", "kind": "myday", "color": "uzbekistan", "updated_at": NOW}])
    view = sync(client, b)["changes"]["views"][0]
    assert (view["kind"], view["color"]) == ("myday", "uzbekistan")


def test_two_devices(client):
    a, b = login(client), login(client)
    first = sync(client, a)
    assert [x["name"] for x in first["changes"]["lists"]] == ["Задачи"]
    sync(client, a, first["rev"], tasks=[task(note="a note", is_important=True)])
    got = sync(client, b, first["rev"])
    assert got["changes"]["tasks"][0]["note"] == "a note" and got["changes"]["tasks"][0]["is_important"] is True
    assert sync(client, b, got["rev"])["changes"]["tasks"] == []
    sync(client, b, got["rev"], tasks=[task(at=NOW + 5, deleted=True)])
    assert sync(client, a, got["rev"])["changes"]["tasks"][0]["deleted"] is True


def test_last_write_wins_and_loser_gets_winner(client):
    h = login(client)
    rev = sync(client, h, tasks=[task(at=NOW, title="new")])["rev"]
    r = sync(client, h, rev, tasks=[task(at=NOW - 100, title="old")])
    assert r["changes"]["tasks"][0]["title"] == "new"


def test_future_clock_is_clamped(client):
    h = login(client)
    r = sync(client, h, tasks=[task(at=NOW + 10**10)])
    assert r["changes"]["tasks"][0]["updated_at"] < NOW + 10**6


def test_default_list_survives(client):
    h = login(client)
    d = sync(client, h)["changes"]["lists"][0]
    r = sync(client, h, lists=[{**d, "deleted": True, "is_default": False, "updated_at": NOW + 1000}])
    assert r["changes"]["lists"][0]["is_default"] and not r["changes"]["lists"][0]["deleted"]


def test_isolation_and_validation(client):
    h = login(client)
    sync(client, h, tasks=[task()])
    conn = db.connect()
    auth.create_user(conn, "other", "password2")
    h2 = login(client, "other", "password2")
    assert sync(client, h2)["changes"]["tasks"] == []
    bad = lambda t: client.post("/api/sync", headers=h2, json={"since": 0, "changes": {"tasks": [t]}}).status_code
    assert bad(task(at=NOW + 9)) == 422
    assert bad(task("z", title=5)) == 422


def test_reset_after_restore(client):
    assert sync(client, login(client), 999)["reset"] is True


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
    h = login(client)
    default = sync(client, h)["changes"]["lists"][0]["id"]
    data, warnings = imp.convert(src, default, imp.ZoneInfo("Asia/Manila"))
    for _ in range(2):
        r = sync(client, h, **data)
    got = r["changes"]["tasks"]
    assert len(got) == 1 and len(r["changes"]["lists"]) == 2 and len(warnings) == 1
    assert (got[0]["due_date"], got[0]["note"], got[0]["list_id"]) == ("2026-03-01", "text", default)
    assert json.loads(got[0]["recurrence"]) == {"freq": "monthly", "interval": 1, "day": 1}
    assert r["changes"]["steps"][0]["is_completed"] is True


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
    assert web.get("/api/auth").json() == {"providers": ["google", "microsoft"], "apple": False, "terms": False}
    for _ in range(2):
        got = go(web, monkeypatch, google())
        r = exchange(web, got["code"]).json()
        assert r["username"] == "anna@company.com"
        assert exchange(web, got["code"]).status_code == 401  # the code works once
    h = {"Authorization": "Bearer " + r["token"]}
    assert len(sync(web, h)["changes"]["lists"]) == 1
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
    sync(web, h, tasks=[task()])
    conn = db.connect()
    conn.execute("UPDATE users SET email = 'anna@company.com' WHERE username = 'lev'")
    r = exchange(web, go(web, monkeypatch, google())["code"]).json()
    assert r["username"] == "lev"
    h2 = {"Authorization": "Bearer " + r["token"]}
    assert len(sync(web, h2)["changes"]["tasks"]) == 1
    auth.set_disabled(conn, auth.find_user(conn, "lev")["id"], True)
    assert web.post("/api/sync", headers=h2, json={"since": 0}).status_code == 401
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
    old.commit()
    old.close()
    db.set_db_path(path)
    row = db.connect().execute("SELECT * FROM users").fetchone()
    assert (row["username"], row["email"], row["disabled"]) == ("lev", None, 0)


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
    sync(client, a, tasks=[task()], steps=[{"id": "s", "task_id": "t1", "title": "x", "updated_at": NOW}],
         views=[{"id": "v", "kind": "myday", "color": "russia", "updated_at": NOW}])
    assert client.post("/api/logout/all", headers=a).status_code == 200
    assert client.post("/api/sync", headers=b, json={"since": 0}).status_code == 401
    h = login(client)
    assert client.post("/api/account/delete", headers=h).status_code == 200
    assert client.post("/api/sync", headers=h, json={"since": 0}).status_code == 401
    for table in ["users", "tokens", "identities", "groups", "lists", "tasks", "steps", "views"]:
        assert db.connect().execute(f"SELECT count(*) FROM {table}").fetchone()[0] == 0


def test_limits(client, monkeypatch):
    main.sync_limit = auth.RateLimit(120, 60)
    h = login(client)
    monkeypatch.setattr(sync_mod, "MAX_ITEMS", 4)  # the default list is one of them
    post = lambda **c: client.post("/api/sync", headers=h, json={"since": 0, "changes": c}).status_code
    assert post(tasks=[task(f"t{i}") for i in range(3)]) == 200
    assert post(tasks=[task("t9")]) == 413
    assert len(sync(client, h)["changes"]["tasks"]) == 3  # nothing was half saved
    assert post(tasks=[task("t0", NOW + 1, title="edited")]) == 200
    r = sync(client, h, tasks=[task("t1", NOW + 1, deleted=True, note="secret"), task("t9")])
    gone = next(t for t in r["changes"]["tasks"] if t["id"] == "t1")
    assert gone["deleted"] and gone["title"] == gone["note"] == ""
    assert len(sync(client, h, tasks=[task("t0", NOW + 2, title="x" * 5000)])["changes"]["tasks"][0]["title"]) <= 1000
    big = client.post("/api/sync", headers={**h, "content-length": str(10**9)}, content=b"{}")
    assert big.status_code == 413
    main.sync_limit = auth.RateLimit(2, 60)
    assert [post(), post(), post()] == [200, 200, 429]
    main.sync_limit = auth.RateLimit(120, 60)


def test_backups(client, monkeypatch):
    h = login(client)
    sync(client, h, tasks=[task()])
    monkeypatch.setenv("RUNLEO_BACKUPS", "2")
    for day in range(1, 5):
        maintenance.run_once(date(2099, 1, day))
    files = sorted((db.DB_PATH.parent / "backups").glob("*"))
    assert [f.name for f in files] == ["runleo-2099-01-03.db", "runleo-2099-01-04.db"]
    assert sqlite3.connect(files[1]).execute("SELECT title FROM tasks").fetchone()[0] == "Task"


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
    assert c.get("/api/auth").json() == {"providers": ["google", "microsoft", "apple"], "apple": True, "terms": True}
    nonce = "n" * 32
    claims["nonce"] = hashlib.sha256(nonce.encode()).hexdigest()
    r = c.post("/api/oauth/apple", json={"code": "c1", "nonce": nonce, "device_name": "iPhone"}).json()
    assert r["username"] == "x1@privaterelay.appleid.com"
    assert sent[0][1]["client_id"] == sso.APPLE_APP and "redirect_uri" not in sent[0][1]
    assert c.post("/api/oauth/apple", json={"code": "c1", "nonce": "o" * 32}).json() == {"detail": "failed"}
    h = {"Authorization": "Bearer " + r["token"]}
    assert len(sync(c, h)["changes"]["lists"]) == 1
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
