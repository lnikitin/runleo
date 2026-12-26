import base64
import hashlib
import html
import json
import sqlite3
import sys
import threading
import time
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils
from service import Service

import fake_microsoft
import import_ms_todo as imp
import asterleo


def login(c, user="lev", password="correct horse"):
    r = c.post("/api/login", {"username": user, "password": password})
    assert r.status == 200, r.text
    return {"Authorization": "Bearer " + r.json()["token"]}


SECRET = bytes(range(16))


def device(c, h, secret=SECRET):
    def post(path, body):
        r = c.post(f"/api/{path}", body, h)
        assert r.status == 200, r.text
        return r.json()

    app = asterleo.connect(lambda: int(time.time() * 1000), post, secret)
    app.sync(check=True)
    return app


def add(app, title="Task", id="t1"):
    app.add("tasks", id, list_id=app.home()["id"], title=title, note="", position=0.0)
    app.sync()


def titles(app):
    return [t["title"] for t in app.live("tasks")]


def status(c, h):
    return c.post("/api/sync", {"protocol": 3, "key": asterleo.Keys(SECRET).check}, h).status


def test_auth(client):
    assert status(client, {}) == 401
    h = login(client)
    assert client.post("/api/logout", headers=h).status == 200
    assert status(client, h) == 401
    for _ in range(10):
        assert client.post("/api/login", {"username": "lev", "password": "x"}).status == 401
    assert client.post("/api/login", {"username": "lev", "password": "x"}).status == 429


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
    # Imported again: what has been changed in Asterleo stays.
    other.edit("tasks", got[0]["id"], title="Rent and water")
    other.set_note(got[0]["id"], "text\nmore", "text")
    other.edit("lists", data["lists"][0]["id"], name="House")
    other.sync()
    before = client.sql("SELECT max(rev) FROM items")[0][0]
    app.sync()
    assert app.bring(data)["same"] == 1
    app.sync()
    assert (titles(app), app.live("tasks")[0]["note"]) == (["Rent and water"], "text\nmore")
    assert [x["name"] for x in app.live("lists")] == ["Tasks", "House"]
    assert client.sql("SELECT max(rev) FROM items")[0][0] == before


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
PERSONAL = "9188040d-6c67-4c5b-b112-36a304b66dad"  # the tenant of all personal Microsoft accounts
VERIFIER = "v" * 50
LOOPBACK = "http://127.0.0.1:5555/"
SSO = {"ASTERLEO_PUBLIC_URL": "https://testserver", "ASTERLEO_ALLOWED": "company.com, friend@gmail.com", "GOOGLE_CLIENT_ID": "g", "GOOGLE_CLIENT_SECRET": "gs",
       "MICROSOFT_CLIENT_ID": "m", "MICROSOFT_CLIENT_SECRET": "ms", "MICROSOFT_TENANT": TENANT}
PUBLIC = SSO | {"ASTERLEO_ALLOWED": "*", "MICROSOFT_TENANT": "common", "ASTERLEO_OPERATOR": "Lev <b>", "ASTERLEO_CONTACT": "hi@example.com"}


def s256(value):
    return base64.urlsafe_b64encode(hashlib.sha256(value.encode()).digest()).decode().rstrip("=")


@pytest.fixture
def web(make, stand_in):
    return make(**SSO, ASTERLEO_TEST=stand_in.setting)


@pytest.fixture
def public(make, stand_in):
    return make(**PUBLIC, ASTERLEO_TEST=stand_in.setting)


def google(**kw):
    return {"iss": "https://accounts.google.com", "aud": "g", "sub": "42", "exp": time.time() + 60,
            "email": "anna@company.com", "email_verified": True, "hd": "company.com", **kw}


def microsoft(tid=TENANT, **kw):
    return {"iss": f"https://login.microsoftonline.com/{tid}/v2.0", "aud": "m", "tid": tid, "oid": "o1",
            "exp": time.time() + 60, "email": "anna@company.com", **kw}


def begin(c, provider="google", redirect=LOOPBACK):
    r = c.get(f"/api/oauth/start/{provider}", redirect=redirect, state="s" * 20, challenge=s256(VERIFIER), lang="ru")
    assert r.status == 302, r.text
    assert "HttpOnly" in r.headers["Set-Cookie"] and "Secure" in r.headers["Set-Cookie"] and r.headers["Cache-Control"] == "no-store"
    return {k: v[0] for k, v in parse_qs(urlsplit(r.headers["Location"]).query).items()}


def go(c, stand_in, claims, provider="google", redirect=LOOPBACK):
    """Walk through the browser part and return what the app receives."""
    sent = begin(c, provider, redirect)
    stand_in.claims = {"nonce": sent["nonce"], **claims}
    r = c.get(f"/api/oauth/callback/{provider}", state=sent["state"], code="c")
    assert r.status == 302, r.text
    form = stand_in.sent[-1][1]
    assert s256(form["code_verifier"]) == sent["code_challenge"] and form["client_secret"] == ("gs" if provider == "google" else "ms")
    assert form["redirect_uri"] == sent["redirect_uri"] == f"https://testserver/api/oauth/callback/{provider}"
    assert r.headers["Location"].startswith(LOOPBACK)
    got = {k: v[0] for k, v in parse_qs(urlsplit(r.headers["Location"]).query).items()}
    assert got.pop("state") == "s" * 20
    return got


def exchange(c, code, verifier=VERIFIER):
    return c.post("/api/oauth/token", {"code": code, "verifier": verifier})


def users(c):
    return c.sql("SELECT count(*) FROM users")[0][0]


def test_sso_creates_a_user_once(web, stand_in):
    assert web.get("/api/auth").json() == {"providers": ["google", "microsoft"], "apple": False, "terms": False, "todo": {"client": "m", "tenant": TENANT}}
    for _ in range(2):
        got = go(web, stand_in, google())
        r = exchange(web, got["code"]).json()
        assert r["username"] == "anna@company.com"
        assert exchange(web, got["code"]).status == 401  # the code works once
    device(web, {"Authorization": "Bearer " + r["token"]})
    # The same person through Microsoft gets the same tasks; a changed address does not break the link.
    r = exchange(web, go(web, stand_in, microsoft(), "microsoft")["code"]).json()
    assert r["username"] == "anna@company.com"
    r = exchange(web, go(web, stand_in, google(email="anna.new@company.com"))["code"]).json()
    assert r["username"] == "anna@company.com"
    assert users(web) == 2
    # There is no password to guess.
    for password in ("", "dummy"):
        assert web.post("/api/login", {"username": "anna@company.com", "password": password}).status == 401


def test_sso_refusals(web, stand_in):
    for provider, claims, error in [
        ("google", google(email="x@gmail.com", hd=None), "not_allowed"),
        ("google", google(hd=None), "not_allowed"),  # personal account with a company address
        ("google", google(email_verified=False), "no_email"),
        ("google", google(aud="other"), "failed"),
        ("google", google(iss="https://evil"), "failed"),
        ("google", google(nonce="other"), "failed"),
        ("google", google(exp=1), "failed"),
        ("microsoft", microsoft(OTHER), "not_allowed"),
        ("microsoft", microsoft(iss=f"https://login.microsoftonline.com/{OTHER}/v2.0"), "failed"),
    ]:
        assert go(web, stand_in, claims, provider) == {"error": error}, claims
        assert users(web) == 1
    assert "google sign-in refused (not_allowed): x@gmail.com is not on the ASTERLEO_ALLOWED list" in web.log("x@gmail.com")
    stand_in.server.shutdown()
    stand_in.server.server_close()
    sent = begin(web)
    assert "error=failed" in web.get("/api/oauth/callback/google", state=sent["state"], code="c").headers["Location"]


def test_sso_microsoft_multitenant(make, stand_in):
    web = make(**SSO | {"MICROSOFT_TENANT": "common"}, ASTERLEO_TEST=stand_in.setting)
    # Another organization can claim any address, ours included.
    assert go(web, stand_in, microsoft(OTHER), "microsoft") == {"error": "no_email"}
    assert "code" in go(web, stand_in, microsoft(OTHER, xms_edov=True), "microsoft")
    # A personal account may carry a company address, so only an exact rule lets it in.
    assert go(web, stand_in, microsoft(PERSONAL), "microsoft") == {"error": "not_allowed"}
    assert "code" in go(web, stand_in, microsoft(PERSONAL, email="Friend@gmail.com"), "microsoft")


def test_sso_flow_protection(web, stand_in):
    bad = {"state": "s" * 20, "challenge": s256(VERIFIER)}
    for redirect in ["https://evil.com/", "http://127.0.0.1:80@evil.com/", "http://127.0.0.1:5555/x", "javascript:1"]:
        assert web.get("/api/oauth/start/google", **bad, redirect=redirect).status == 400
    assert web.get("/api/oauth/start/github", **bad, redirect=LOOPBACK).status == 404
    sent = begin(web)
    web.cookies.clear()  # someone else's browser
    r = web.get("/api/oauth/callback/google", {"Accept-Language": "ru-RU,ru;q=0.9"}, state=sent["state"], code="c")
    assert r.status == 400 and "Ссылка для входа устарела" in r.text
    assert web.get("/api/oauth/callback/google", state="x", code="c").status == 400
    sent = begin(web)
    assert web.get("/api/oauth/callback/microsoft", state=sent["state"], code="c").status == 400  # begun with another one
    got = go(web, stand_in, google())
    assert exchange(web, got["code"], "w" * 50).status == 401  # intercepted code without the secret
    sent = begin(web)
    r = web.get("/api/oauth/callback/google", state=sent["state"], error="access_denied")
    assert "error=cancelled" in r.headers["Location"] and not web.cookies.keys() & {f"asterleo_{sent['state'][:16]}"}
    # Android gets a page with a button.
    sent = begin(web, redirect="asterleo://auth")
    r = web.get("/api/oauth/callback/google", state=sent["state"], error="access_denied")
    assert r.status == 200 and "asterleo://auth?error=cancelled&amp;state=" in r.text and "Открыть Asterleo" in r.text


def test_sso_links_existing_user_and_disable(web, stand_in):
    h = login(web)
    add(device(web, h))
    web.manage("adduser", "boris", keys="correct horse\n")
    web.manage("email", "lev", "Anna@Company.com")
    with pytest.raises(RuntimeError, match="Another user"):
        web.manage("email", "boris", "anna@company.com")
    r = exchange(web, go(web, stand_in, google())["code"]).json()
    assert r["username"] == "lev"
    h2 = {"Authorization": "Bearer " + r["token"]}
    assert titles(device(web, h2)) == ["Task"]
    web.manage("disable", "LEV")
    assert status(web, h2) == 401
    assert web.post("/api/login", {"username": "lev", "password": "correct horse"}).status == 401
    assert go(web, stand_in, google()) == {"error": "disabled"}
    assert "lev  email: anna@company.com  sign-in: password, google  last seen: never  DISABLED" in web.manage("list")
    web.manage("enable", "lev")
    assert "code" in go(web, stand_in, google()) and titles(device(web, login(web))) == ["Task"]


def test_a_wrong_setting_stops_the_start(tmp_path):
    for name, value, why in [("ASTERLEO_ALLOWED", "", "Set ASTERLEO_ALLOWED"), ("ASTERLEO_ALLOWED", "*", "Open registration needs"), ("ASTERLEO_PASSWORD", "short", "at least 8 characters")]:
        with pytest.raises(RuntimeError, match=why):
            Service(tmp_path, **SSO | {name: value}).start()


def test_throttle_is_per_user(client):
    for _ in range(10):
        client.post("/api/login", {"username": "other", "password": "x"})
    login(client)


def test_a_database_of_the_first_server(make):
    """It was written in Python and did not count the rows of an account."""
    c = make()
    add(device(c, login(c)))
    c.stop()
    before = c.sql("SELECT row_count, byte_count FROM users")
    c.sql("ALTER TABLE users DROP COLUMN row_count")
    c.sql("ALTER TABLE users DROP COLUMN byte_count")
    c.start()
    assert c.sql("SELECT row_count, byte_count FROM users") == before and before[0][0] == 2
    assert titles(device(c, login(c))) == ["Task"]


# ---------- Administration ----------


def test_commands(client):
    client.manage("adduser", "anna", keys="correct horse\n")
    h = login(client, "anna")
    assert "Users: 2" in (stats := client.manage("stats")) and "Devices: 1" in stats and "active in 1 d: 1" in stats
    for args, keys, why in [(("adduser", "ANNA"), "correct horse\n", "already exists"), (("adduser", "x"), "short\n", "at least 8"), (("passwd", "nobody"), "", "not found"),
                            (("delete", "anna"), "no\n", "Cancelled"), (("email", "anna", "x"), "", "The Asterleo server"), (("nonsense",), "", "The Asterleo server")]:
        with pytest.raises(RuntimeError, match=why):
            client.manage(*args, keys=keys)
    client.manage("passwd", "anna", keys="another horse\n")
    assert status(client, h) == 401 and login(client, "anna", "another horse")
    client.manage("delete", "anna", keys="yes\n")
    assert users(client) == 1
    client.settings["ASTERLEO_LISTEN"] = f"127.0.0.1:{client.port}"
    client.manage("health")
    client.stop()
    with pytest.raises(RuntimeError):
        client.manage("health")


# ---------- Public service ----------


def name(c, stand_in, claims, provider="google"):
    return exchange(c, go(c, stand_in, claims, provider)["code"]).json()["username"]


def test_anyone_can_register(public, stand_in):
    assert name(public, stand_in, google(sub="41", email="new@gmail.com", hd=None)) == "new@gmail.com"
    # Same mailbox owner through both providers: one account.
    assert name(public, stand_in, microsoft(PERSONAL, email="me@outlook.com"), "microsoft") == "me@outlook.com"
    # An address the provider does not run never reaches the account of the person it names.
    owner = name(public, stand_in, google())
    assert owner == "anna@company.com"
    assert name(public, stand_in, microsoft(OTHER), "microsoft") == "anna@company.com (Microsoft)"
    assert name(public, stand_in, microsoft(OTHER, oid="o2"), "microsoft") == "anna@company.com (Microsoft) 2"
    assert name(public, stand_in, microsoft(OTHER, oid="o2"), "microsoft") == "anna@company.com (Microsoft) 2"
    assert name(public, stand_in, google(sub="7", hd=None)) == "anna@company.com (Google)"
    assert name(public, stand_in, microsoft(OTHER, oid="o3", email=""), "microsoft") == "account (Microsoft)"
    # The other way round: a squatter who came first does not receive the real owner's tasks.
    assert name(public, stand_in, microsoft(OTHER, oid="o4", email="late@gmail.com"), "microsoft") == "late@gmail.com (Microsoft)"
    assert name(public, stand_in, google(sub="8", email="late@gmail.com", hd=None)) == "late@gmail.com"


def test_public_pages(public, client):
    assert public.get("/api/auth").json()["terms"] is True and client.get("/api/auth").json()["terms"] is False
    for path in ["/", "/privacy", "/terms", "/delete-account"]:
        r = public.get(path)
        assert r.status == 200 and "Lev &lt;b&gt;" in r.text and "hi@example.com" in r.text
        assert client.get(path).status == 404


def test_delete_account_and_sign_out_everywhere(client):
    a, b = login(client), login(client)
    add(device(client, a))
    assert client.post("/api/logout/all", headers=a).status == 200
    assert status(client, b) == 401
    h = login(client)
    assert client.post("/api/account/delete", headers=h).status == 200
    assert status(client, h) == 401
    for table in ["users", "tokens", "identities", "items", "heads"]:
        assert client.sql(f"SELECT count(*) FROM {table}")[0][0] == 0


def test_limits(make):
    client = make(ASTERLEO_MAX_ITEMS="3")  # the default list is one of them
    h = login(client)
    app = device(client, h)
    add(app, "one", "t1")
    add(app, "two", "t2")
    add(app, "three", "t3")
    app.edit("tasks", "t1", title="edited")
    app.sync()
    assert app.pending() == 1 and app.refused == {("tasks", "t3"): app.rows["tasks"]["t3"]["updated_at"]}
    assert sorted(titles(device(client, h))) == ["edited", "two"]
    client.restart(ASTERLEO_TEST="requests=2")
    assert [status(client, h) for _ in range(3)] == [200, 200, 429]
    assert status(client, login(client)) == 429  # it is the limit of the user, not of the device


def test_backups(make):
    client = make(ASTERLEO_BACKUPS="0")
    add(device(client, login(client)))
    folder = client.db.parent / "backups"
    assert not folder.exists()
    folder.mkdir()
    for day in range(1, 4):
        (folder / f"asterleo-2020-01-0{day}.db").write_text("old")
    (folder / "mine.db").write_text("somebody else's file")
    client.restart(ASTERLEO_BACKUPS="2")
    for _ in range(200):
        files = sorted(f.name for f in folder.glob("asterleo-*"))
        if len(files) == 2 and files[1].endswith(".db"):
            break
        time.sleep(0.02)
    assert files[0] == "asterleo-2020-01-03.db" and files[1] > "asterleo-2026" and (folder / "mine.db").exists()
    copy = sqlite3.connect(folder / files[1])
    assert copy.execute("SELECT count(*) FROM items").fetchone()[0] == 2 and copy.execute("SELECT name FROM marks").fetchall() == [("copy",)]
    copy.close()
    if sys.platform != "win32":
        assert (folder / files[1]).stat().st_mode & 0o077 == 0  # for nobody else to read


# ---------- Apple ----------


@pytest.fixture
def apple(make, stand_in):
    """A server with Apple sign-in, and everything it sends to Apple."""
    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption())
    c = make(**PUBLIC, ASTERLEO_TEST=stand_in.setting, APPLE_TEAM_ID="TEAM", APPLE_KEY_ID="KEY", APPLE_SERVICE_ID="io.example.web", APPLE_PRIVATE_KEY=pem.decode().replace("\n", "\\n"))
    stand_in.claims = {"iss": "https://appleid.apple.com", "sub": "001.a", "exp": time.time() + 60, "email": "x1@privaterelay.appleid.com", "email_verified": "true"}

    def answer(form):
        head, body, signature = form["client_secret"].split(".")
        raw = base64.urlsafe_b64decode(signature + "==")
        der = utils.encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        key.public_key().verify(der, f"{head}.{body}".encode(), ec.ECDSA(hashes.SHA256()))
        head, body = (json.loads(base64.urlsafe_b64decode(x + "==")) for x in (head, body))
        assert head == {"alg": "ES256", "kid": "KEY"} and body["iss"] == "TEAM" and body["aud"] == "https://appleid.apple.com" and body["exp"] > time.time()
        assert body["sub"] == form["client_id"]
        return {"refresh_token": f"refresh-{form['client_id']}"}

    stand_in.answer = answer
    return c


APP = "io.github.lnikitin.asterleo"


def test_apple_on_iphone(apple, stand_in):
    assert apple.get("/api/auth").json() == {"providers": ["google", "microsoft", "apple"], "apple": True, "terms": True, "todo": {"client": "m", "tenant": "common"}}
    nonce = "n" * 32
    stand_in.claims["nonce"] = hashlib.sha256(nonce.encode()).hexdigest()
    r = apple.post("/api/oauth/apple", {"code": "c1", "nonce": nonce, "device_name": "iPhone"}).json()
    assert r["username"] == "x1@privaterelay.appleid.com"
    assert stand_in.sent[0][1]["client_id"] == APP and "redirect_uri" not in stand_in.sent[0][1]
    r2 = apple.post("/api/oauth/apple", {"code": "c1", "nonce": "o" * 32})
    assert (r2.status, r2.json()) == (403, {"detail": "failed"}) and apple.post("/api/oauth/apple", {"code": "c1", "nonce": "short"}).status == 422
    h = {"Authorization": "Bearer " + r["token"]}
    device(apple, h)
    # Deleting the account withdraws the access to the Apple account.
    assert apple.post("/api/account/delete", headers=h).json() == {"ok": True}
    for _ in range(200):
        path, form = stand_in.sent[-1]
        if path.endswith("/revoke"):
            break
        time.sleep(0.01)
    assert path == "/fake/revoke" and form["token"] == f"refresh-{APP}" and form["token_type_hint"] == "refresh_token"


def test_apple_in_a_browser(apple, stand_in):
    ask = begin(apple, "apple", "asterleo://auth")
    assert ask["response_mode"] == "form_post" and "code_challenge" not in ask
    stand_in.claims["nonce"] = ask["nonce"]
    form = {"Content-Type": "application/x-www-form-urlencoded"}
    r = apple.post("/api/oauth/callback/apple", content=urlencode({"state": ask["state"], "code": "c2"}), headers=form)
    code = parse_qs(html.unescape(r.text).split("asterleo://auth?")[1].split('"')[0])["code"][0]
    assert exchange(apple, code).json()["username"] == "x1@privaterelay.appleid.com"
    assert stand_in.sent[-1][1]["client_id"] == "io.example.web"
    ask = begin(apple, "apple")
    r = apple.post("/api/oauth/callback/apple", content=urlencode({"state": ask["state"], "error": "user_cancelled_authorize"}), headers=form)
    assert "error=cancelled" in r.headers["Location"]


def test_apple_is_off_by_default(client):
    assert client.post("/api/oauth/apple", {"code": "c", "nonce": "n" * 32}).status == 404


def test_web_version(make, tmp_path):
    """Its pages may talk to the server from their own site; nobody else's may."""
    page = {"Origin": "https://app.example.com"}
    c = make()
    assert "Access-Control-Allow-Origin" not in c.get("/api/health", page).headers
    c.restart(ASTERLEO_WEB_URL="https://app.example.com")
    ask = c.request("OPTIONS", "/api/sync", headers=page | {"Access-Control-Request-Method": "POST"})
    assert ask.status == 204 and "authorization" in ask.headers["Access-Control-Allow-Headers"]
    for r in (c.get("/api/health", page), c.post("/api/login", {"username": "x", "password": "y"}, page), c.post("/api/login", content="x" * 100_000, headers=page)):
        assert r.headers["Access-Control-Allow-Origin"] == "https://app.example.com"
    assert "Access-Control-Allow-Origin" not in c.get("/api/health", {"Origin": "https://evil.example.com"}).headers
    assert c.get("/app/").status == 404
    # Without a site of its own it comes from this server, if the files are there.
    (tmp_path / "web").mkdir()
    (tmp_path / "secret").write_text("no")
    for name, content in {"index.html": "<p>Asterleo", "main.js": "1", "headers.json": '{"Content-Security-Policy": "default-src \'none\'"}'}.items():
        (tmp_path / "web" / name).write_text(content)
    c = make(ASTERLEO_WEB_FILES=str(tmp_path / "web"))
    r = c.get("/app/")
    assert r.text == "<p>Asterleo" and r.headers["Content-Security-Policy"] == "default-src 'none'" and r.headers["Cache-Control"] == "no-cache"
    again = c.get("/app/", {"If-None-Match": r.headers["ETag"]})
    assert (again.status, again.text) == (304, "") and c.get("/app/", {"If-None-Match": '"other"'}).status == 200
    assert c.get("/app/main.js").headers["Content-Type"].startswith("text/javascript")
    for path in ("..%2Fsecret", "%2e%2e/secret", "headers.json", "", "nothing.js", "%00", "%2Fetc%2Fpasswd"):
        assert c.get(f"/app/{path}").status == (200 if path == "" else 404), path
    r = c.get("/app")
    assert (r.status, r.headers["Location"]) == (308, "/app/")
