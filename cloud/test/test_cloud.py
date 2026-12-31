"""Tests of the cloud server, run by wrangler on this computer.

    npm ci && pip install pytest websockets cryptography && python -m pytest test

The apps test the rest against it: server/tests/chaos.py PORT cloud.
"""

import asyncio
import base64
import contextlib
import hashlib
import json
import os
import re
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
import uuid
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qsl, quote, urlencode, urlsplit

import pytest
import websockets

ROOT = Path(__file__).parents[2]
sys.path[:0] = [str(ROOT / "server/tools"), str(ROOT / "server/tests")]
import asterleo  # noqa: E402
import test_files  # noqa: E402
import test_spaces  # noqa: E402
from asterleo import Keys, new_secret  # noqa: E402

ADMIN = "only-for-the-tests-0123456789"
person = {}


class Google(BaseHTTPRequestHandler):
    """Signs in `person` at once."""
    nonces: dict[str, str] = {}

    def log_message(self, *_):
        pass

    def do_GET(self):
        q = dict(parse_qsl(urlsplit(self.path).query))
        Google.nonces[q["code_challenge"]] = q["nonce"]
        self.send_response(302)
        self.send_header("Location", f"{q['redirect_uri']}?" + urlencode({"state": q["state"], "code": "c"}))
        self.end_headers()

    def do_POST(self):
        form = dict(parse_qsl(self.rfile.read(int(self.headers["Content-Length"])).decode()))
        assert form["client_secret"] == "gs"
        challenge = base64.urlsafe_b64encode(hashlib.sha256(form["code_verifier"].encode()).digest()).decode().rstrip("=")
        claims = {"iss": "https://accounts.google.com", "aud": "g", "exp": time.time() + 300, "nonce": Google.nonces.pop(challenge), "email_verified": True} | person
        data = json.dumps({"id_token": "x." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".x"}).encode()
        self.send_response(200)
        self.end_headers()
        self.wfile.write(data)


class Push(BaseHTTPRequestHandler):
    """Stands in for the notifications of Apple and Google."""
    heard: list[tuple[str, dict, dict]] = []
    gone: set[str] = set()

    def log_message(self, *_):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        answer, status = {}, 200
        if self.path == "/token":
            answer = {"access_token": "g-token", "expires_in": 3600}
            Push.assertion = dict(parse_qsl(body))["assertion"]
        else:
            body = json.loads(body)
            Push.heard.append((self.path, dict(self.headers), body))
            token = self.path.split("/")[-1] if self.path.startswith("/3/") else body["message"]["fid"]
            if token in Push.gone:
                status, answer = (410, {"reason": "Unregistered"}) if self.path.startswith("/3/") else (404, {"error": {"status": "NOT_FOUND"}})
        data = json.dumps(answer).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@contextlib.contextmanager
def running(**more):
    google = ThreadingHTTPServer(("127.0.0.1", 0), Google)
    threading.Thread(target=google.serve_forever, daemon=True).start()
    port = free_port()
    settings = {"ADMIN_TOKEN": ADMIN, "GOOGLE_CLIENT_ID": "g", "GOOGLE_CLIENT_SECRET": "gs", "TEST_GOOGLE": f"http://127.0.0.1:{google.server_port}", "ASTERLEO_ALLOWED": "*",
                "ASTERLEO_MAX_ITEMS": "2500", "MICROSOFT_IMPORT_CLIENT_ID": "m", "ASTERLEO_WEB_URL": "https://app.example.com",
                "TEST_KEEP": "15000"} | more
    command = ["npx", "wrangler", "dev", "--ip", "127.0.0.1", "--port", str(port), "--inspector-port", str(free_port()), "--persist-to", tempfile.mkdtemp(), "--log-level", "warn",
               "--show-interactive-dev-session", "false", *(x for k, v in settings.items() for x in ("--var", f"{k}:{v}"))]
    (ROOT / "cloud/public").mkdir(exist_ok=True)
    process = subprocess.Popen(command, cwd=ROOT / "cloud", env={**os.environ, "WRANGLER_SEND_METRICS": "false", "CI": "1"}, start_new_session=True)
    try:
        for _ in range(300):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{port}/api/health")
                break
            except OSError:
                time.sleep(0.1)
        yield f"http://127.0.0.1:{port}"
    finally:
        os.killpg(process.pid, signal.SIGKILL)
        google.shutdown()


@pytest.fixture(scope="module")
def base():
    with running() as address:
        yield address


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


opener = urllib.request.build_opener(NoRedirect)


def address():
    """Every test comes from its own network, as the sign-ins of one are limited."""
    return f"2001:db8:0:{zlib.crc32(os.environ['PYTEST_CURRENT_TEST'].split()[0].encode()) & 0xffff:x}::1"


def call(url, body=None, token="", **headers):
    """Returns status, headers and text."""
    data = None if body is None else body if isinstance(body, bytes) else json.dumps(body).encode()
    try:
        with opener.open(urllib.request.Request(url, data, {"Content-Type": "application/json", "Authorization": f"Bearer {token}", "CF-Connecting-IP": address()} | {k.replace("_", "-"): v for k, v in headers.items()}), timeout=30) as r:
            return r.status, r.headers, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode()


def admin(base, token=ADMIN, **body):
    status, _, text = call(f"{base}/api/admin", body, token)
    return status, json.loads(text)


@pytest.fixture
def user(base):
    name = f"u{secrets.token_hex(4)}"
    assert admin(base, action="add", name=name, password="correct horse") == (200, {"ok": True})
    return name


def login(base, user, password="correct horse"):
    status, _, text = call(f"{base}/api/login", {"username": user, "password": password, "device_name": "test"})
    return json.loads(text)["token"] if status == 200 else status


def poster(base, token):
    def post(path, body):
        status, _, text = call(f"{base}/api/{path}", body, token)
        assert status == 200, text
        return json.loads(text)
    return post


def sync(base, token, keys, cursor="", items=(), **more):
    status, _, text = call(f"{base}/api/sync", {"protocol": 3, "key": keys.check, "cursor": cursor, "items": [{"id": f"{i:032x}", "rev": r, "data": d} for i, r, d in items]} | more, token)
    return json.loads(text) if status == 200 else status


def begin(base, token, secret=None):
    keys = Keys(secret or new_secret())
    assert poster(base, token)("key", {"check": keys.check}) == {"check": keys.check}
    return keys, sync(base, token, keys)["cursor"]


def test_identities():
    r = subprocess.run("npx esbuild test/identities.ts --bundle --platform=node --format=esm --outfile=.wrangler/identities.mjs --log-level=error && sed -i 's|new URL(.*json\", import.meta.url)|\"../tests/identities.json\"|' .wrangler/identities.mjs && node .wrangler/identities.mjs",
                       shell=True, cwd=ROOT / "cloud", capture_output=True, text=True)
    assert r.returncode == 0, r.stderr[-3000:]


def test_password(base, user):
    assert login(base, user, "wrong") == 401 and login(base, "nobody") == 401
    token = login(base, user.upper())
    keys, _ = begin(base, token)
    assert sync(base, ("x" if token[0] != "x" else "y") + token[1:], keys) == 401 and sync(base, token[:-1], keys) == 401 and sync(base, "", keys) == 401
    other = login(base, user)
    assert call(f"{base}/api/logout", {}, token)[0] == 200
    assert sync(base, token, keys) == 401 and sync(base, other, keys)["accepted"] == {}
    for _ in range(10):
        login(base, user, "wrong")
    assert login(base, user) == 429


def test_guessing(base, user):
    """Many attempts at the same moment, also from other addresses"""
    out = []
    threads = [threading.Thread(target=lambda: out.append(call(f"{base}/api/login", {"username": user, "password": "wrong"})[0])) for _ in range(30)]
    [t.start() for t in threads]
    [t.join() for t in threads]
    assert sorted(out) == [401] * 10 + [429] * 20


def test_too_much(base, user):
    token = login(base, user)
    keys, _ = begin(base, token)
    large = json.dumps({"protocol": 3, "key": keys.check, "items": [{"id": "0" * 32, "rev": 0, "data": "A" * 200_000}]}).encode()
    for path in ("login", "key", "oauth/token"):
        assert call(f"{base}/api/{path}", large, token)[0] == 413
    assert call(f"{base}/api/sync", large, token)[0] == 200
    with socket.create_connection(("127.0.0.1", urlsplit(base).port), timeout=10) as s:  # it is refused before it is sent
        s.sendall(f"POST /api/sync HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer {token}\r\nContent-Type: application/json\r\nContent-Length: 9000000\r\n\r\n{{".encode())
        assert b" 413 " in s.recv(100)
    for data in ("<script>", "\u0436", " ", 1, None):
        assert sync(base, token, keys, items=[(1, 0, data)]) == 422
    assert sync(base, token, keys, items=[(1, 2**60, "a")]) == 422
    # What is written in a day is limited, because it costs money.
    rev = {}
    for k in range(12):
        reply = sync(base, token, keys, items=[(i, rev.get(f"{i:032x}", 0), str(k)) for i in range(1, 1001)])
        if reply == 429:
            break
        rev |= reply["accepted"]
    assert k == 10 and sync(base, token, keys)["accepted"] == {}


def test_sign_ins_from_one_network_are_limited(base, user):
    # The count starts anew with every minute, so one of the first 201 is refused for certain.
    answers = [call(f"{base}/api/oauth/start/google", CF_Connecting_IP=f"2001:db8:ffff:1::{n:x}")[0] for n in range(201)]
    assert 100 <= answers.count(400) < 201 and set(answers) == {400, 429}
    assert call(f"{base}/api/oauth/start/google", CF_Connecting_IP="2001:db8:ffff:2::1")[0] == 400
    # Others who sign in with this name from elsewhere are not locked out.
    assert [call(f"{base}/api/login", {"username": user, "password": "wrong"}, CF_Connecting_IP="203.0.113.1")[0] for _ in range(11)][-1] == 429
    assert call(f"{base}/api/login", {"username": user, "password": "correct horse"}, CF_Connecting_IP="203.0.113.2")[0] == 200


def test_a_server_that_has_moved_and_the_end_of_a_protocol():
    with running(ASTERLEO_MOVED="https://api.example.com", ASTERLEO_PROTOCOL_ENDS="3=2999-12-31") as base:
        for path, body in (("sync", {}), ("login", {}), ("auth", None), ("files", None), ("nothing", {})):
            status, _, text = call(f"{base}/api/{path}", body)
            assert (status, json.loads(text)["moved"]) == (410, "https://api.example.com")
        assert call(f"{base}/api/health")[0] == 200 and admin(base, action="stats")[0] == 200
    with running(ASTERLEO_PROTOCOL_ENDS="2=2020-01-01, 3=2999-12-31") as base:
        admin(base, action="add", name="lev", password="correct horse")
        token = login(base, "lev")
        keys, cursor = begin(base, token)
        assert sync(base, token, keys, cursor)["ends"] == "2999-12-31"
    with running(ASTERLEO_PROTOCOL_ENDS="3=2020-01-01") as base:
        assert json.loads(call(f"{base}/api/auth")[2])["protocols"] == []


def test_headers(base):
    _, headers, _ = call(f"{base}/api/health")
    assert headers["X-Content-Type-Options"] == "nosniff" and "default-src 'none'" in headers["Content-Security-Policy"] and headers["Strict-Transport-Security"]


def test_sync(base, user):
    token = login(base, user)
    keys, start = begin(base, token)
    one = sync(base, token, keys, start, [(1, 0, "a"), (2, 0, "b")], check=True)
    assert sorted(one["accepted"].values()) == [2, 3] and one["items"] == [] and not one["reset"]
    # Lost answer: the same request again
    assert sync(base, token, keys, start, [(1, 0, "a"), (2, 0, "b")], check=True) | {"now": 0} == one | {"now": 0}
    # Nobody overwrites what they have not seen.
    assert sync(base, token, keys, one["cursor"], [(1, 2, "a2")])["accepted"] == {f"{1:032x}": 4}
    late = sync(base, token, keys, one["cursor"], [(1, 2, "mine"), (3, 0, "c")])
    assert late["items"] == [{"id": f"{1:032x}", "rev": 4, "data": "a2"}] and late["accepted"] == {f"{3:032x}": 5}
    app = asterleo.App(lambda: 0, keys, None)
    app.others = {f"{1:032x}": 4, f"{2:032x}": 3, f"{3:032x}": 5}
    assert sync(base, token, keys, late["cursor"], check=True)["digest"] == app.digest()
    # Unknown history
    for cursor in ("9.9.ffffffff", "x", "1.1"):
        r = sync(base, token, keys, cursor, [(4, 0, "d")])
        assert r["reset"] and r["accepted"] == {} and len(r["items"]) == 3
    assert sync(base, token, Keys(bytes(16)), late["cursor"]) == 409
    assert sync(base, token, keys, late["cursor"], protocol=2) == 426 and "ends" not in late
    assert sync(base, token, keys, late["cursor"], [(4, -1, "d")]) == 422
    assert sync(base, token, keys, late["cursor"], [(4, 0, "x" * 700_001)])["rejected"] == {f"{4:032x}": "too large"}


def test_many_rows_and_the_limit(base, user):
    token = login(base, user)
    keys, cursor = begin(base, token)
    for part in range(3):
        r = sync(base, token, keys, cursor, [(part * 1000 + i, 0, f"{i}") for i in range(1000)])
        cursor = r["cursor"]
    assert len(r["accepted"]) == 500 and set(r["rejected"].values()) == {"limit"}
    got, cursor = set(), ""
    while True:
        r = sync(base, token, keys, cursor, check=True)
        assert len(r["items"]) <= 1000
        got |= {x["id"] for x in r["items"]}
        cursor = r["cursor"]
        if not r["more"]:
            break
    assert len(got) == 2500
    assert admin(base, action="show", name=user)[1] | {"account": ""} == {"account": "", "devices": 1, "items": 2500, "bytes": 2500 // 1000 * 2890 + 1390, "rev": 2501, "files": {"used": 0, "limit": 250 << 20}}


def test_starting_over(base, user):
    token = login(base, user)
    keys, cursor = begin(base, token)
    sync(base, token, keys, cursor, [(1, 0, "a")])
    post, new = poster(base, token), Keys(new_secret())
    assert post("key", {}) == post("key", {"check": new.check}) == {"check": keys.check}
    assert post("key", {"check": new.check, "replaces": "0" * 32}) == {"check": keys.check}
    assert post("key", {"check": new.check, "replaces": keys.check}) == {"check": new.check}
    assert sync(base, token, keys) == 409
    r = sync(base, token, new, check=True)
    assert r["items"] == [] and r["digest"] == "0" * 16


def test_live(base, user):
    async def run():
        a, b = login(base, user), login(base, user)
        keys, cursor = begin(base, a)
        address = f"{base.replace('http', 'ws')}/api/live?key={keys.check}"
        async with (websockets.connect(address, additional_headers={"Authorization": f"Bearer {a}"}) as one,
                    websockets.connect(address, subprotocols=["asterleo", b]) as two):
            assert two.subprotocol == "asterleo"
            assert json.loads(await one.recv()) == json.loads(await two.recv()) == {"rev": 1}
            await two.send("ping")
            assert await two.recv() == "pong"
            sent = time.monotonic()
            await asyncio.to_thread(sync, base, a, keys, cursor, [(1, 0, "a")])
            assert json.loads(await two.recv()) == {"rev": 2} and time.monotonic() - sent < 0.5
            await asyncio.to_thread(call, f"{base}/api/logout", {}, b)
            assert json.loads(await two.recv())["rev"] > 1e9  # come and see
            with pytest.raises(websockets.ConnectionClosed):
                await asyncio.wait_for(two.recv(), 20)
            assert json.loads(await one.recv()) == {"rev": 2}
            await asyncio.to_thread(call, f"{base}/api/logout/all", {}, a)
            assert json.loads(await one.recv())["rev"] > 1e9
        for wrong, status in ((address, 401), (address[:-1] + "x", 409)):
            with pytest.raises(websockets.InvalidStatus) as e:
                await websockets.connect(wrong, additional_headers={"Authorization": f"Bearer {login(base, user)}"} if status == 409 else {})
            assert e.value.response.status_code == status
    asyncio.run(run())


def browse(base, claims, redirect="asterleo://auth"):
    """The part of the sign-in in the browser. Returns the parameters that the app gets, and its secret."""
    person.clear()
    person.update(claims)
    verifier = secrets.token_urlsafe(32)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    status, headers, _ = call(f"{base}/api/oauth/start/google?redirect={quote(redirect)}&state={'s' * 20}&challenge={challenge}&lang=ru")
    assert status == 302
    cookie = headers["Set-Cookie"].split(";")[0]
    back = call(headers["Location"])[1]["Location"]
    assert call(back)[0] == 400  # another browser
    status, headers, text = call(back, Cookie=cookie)
    link = headers["Location"] if redirect.startswith("http") else re.search('href="([^"]+)"', text)[1].replace("&amp;", "&")
    assert link.startswith(redirect)
    answer = dict(parse_qsl(urlsplit(link).query))
    assert answer.pop("state") == "s" * 20
    return answer, verifier


def exchange(base, answer, verifier):
    status, _, text = call(f"{base}/api/oauth/token", {"code": answer["code"], "verifier": verifier, "device_name": "phone"})
    return json.loads(text) if status == 200 else status


def test_sign_in_with_google(base):
    count = admin(base, action="stats")[1]["accounts"]
    answer, verifier = browse(base, {"sub": "7", "email": "Anna@gmail.com"})
    assert exchange(base, answer, "x" * 43) == 401 and exchange(base, {"code": answer["code"][:-2]}, verifier) == 401
    first = exchange(base, answer, verifier)
    assert first["username"] == "anna@gmail.com"
    keys, _ = begin(base, first["token"])
    # The same person again, on a computer
    second = exchange(base, *browse(base, {"sub": "7", "email": "anna@gmail.com"}, "http://127.0.0.1:5555/"))
    assert sync(base, second["token"], keys)["items"] == []
    # An address that is not proven never leads to the account of its owner.
    third = exchange(base, *browse(base, {"sub": "8", "email": "anna@gmail.com", "email_verified": False}))
    assert re.fullmatch(r"anna@gmail\.com \(Google [\w-]{4}\)", third["username"]) and sync(base, third["token"], keys) == 409
    assert admin(base, action="stats")[1]["accounts"] == count + 2
    assert admin(base, action="disable", name="anna@gmail.com") == (200, {"ok": True})
    assert sync(base, first["token"], keys) == 401 and browse(base, {"sub": "7", "email": "anna@gmail.com"})[0] == {"error": "disabled"}
    admin(base, action="enable", name="anna@gmail.com")
    # A deleted account leaves nothing behind, and the same person may start again.
    again = exchange(base, *browse(base, {"sub": "7", "email": "anna@gmail.com"}))
    assert call(f"{base}/api/account/delete", {}, again["token"])[0] == 200
    assert sync(base, again["token"], keys) == 401 and admin(base, action="show", name="anna@gmail.com")[0] == 404
    assert admin(base, action="stats")[1]["accounts"] == count + 1
    new = exchange(base, *browse(base, {"sub": "7", "email": "anna@gmail.com"}))
    assert poster(base, new["token"])("key", {}) == {"check": None}


def test_web_version(base, user):
    """Its pages may talk to the server from their own site; nobody else's may."""
    page, headers = {"Origin": "https://app.example.com"}, lambda r: r[1].get("Access-Control-Allow-Origin")
    request = urllib.request.Request(f"{base}/api/sync", method="OPTIONS", headers=page | {"Access-Control-Request-Method": "POST"})
    with opener.open(request) as r:
        assert r.status == 204 and "authorization" in r.headers["Access-Control-Allow-Headers"] and r.headers["Access-Control-Allow-Origin"] == page["Origin"]
    assert headers(call(f"{base}/api/health", **page)) == headers(call(f"{base}/api/sync", {}, "x", **page)) == page["Origin"]
    assert headers(call(f"{base}/api/health", Origin="https://evil.example.com")) is None
    assert exchange(base, *browse(base, {"sub": "9", "email": "web@gmail.com"}, "https://app.example.com/"))["username"] == "web@gmail.com"


class Cloud:
    """The cloud server for the tests of the own one: every test has its users for itself."""
    db = None

    def __init__(self, base):
        self.base, self.port = base, urlsplit(base).port

    def manage(self, action, name, value="", keys=""):
        if action == "storage":
            assert admin(self.base, action=action, name=name, **({"mb": int(value)} if value != "-" else {})) == (200, {"ok": True})
            return
        for body in {"action": "delete"}, {"action": "add", "password": keys.strip()}:
            r = call(f"{self.base}/api/admin", body | {"name": name}, ADMIN, **self.somewhere())
        assert r[0] == 200, r

    def post(self, path, body=None, headers=None):
        return Answer(*call(self.base + path, body or {}, **self.somewhere(), **(headers or {})))

    def get(self, path, headers=None):
        return Answer(*call(self.base + path, **self.somewhere(), **(headers or {})))

    def request(self, method, path, body=None, headers=None):
        """With bytes"""
        try:
            with opener.open(urllib.request.Request(self.base + path, body, self.somewhere() | (headers or {}), method=method), timeout=30) as r:
                return Bytes(r.status, r.headers, r.read())
        except urllib.error.HTTPError as e:
            return Bytes(e.code, e.headers, e.read())

    def somewhere(self):
        """The sign-ins of one network are limited."""
        return {"CF-Connecting-IP": f"2001:db8:{secrets.token_hex(2)}:{secrets.token_hex(2)}::1"}


class Bytes:
    def __init__(self, status, headers, content):
        self.status, self.headers, self.content, self.json = status, headers, content, lambda: json.loads(content)


class Answer:
    def __init__(self, status, headers, text):
        self.status, self.headers, self.text, self.json = status, headers, text, lambda: json.loads(text)


@pytest.mark.parametrize("name", ["a_list_for_several_people", "somebody_is_removed", "leaving_and_stopping", "moving_tasks", "edits_from_before_the_sharing_follow", "repeating_tasks_keep_the_reminders_of_everybody",
                                  "visitors", "strangers", "a_damaged_card", "an_account_is_deleted", "open_devices_hear_of_shared_lists", "nothing_is_lost_between_people"])
def test_shared_lists(base, name, monkeypatch):
    for x in "XY":
        monkeypatch.setattr(test_spaces, x, str(uuid.uuid4()))
    getattr(test_spaces, f"test_{name}")(Cloud(base))


@pytest.mark.parametrize("name", ["a_file_reaches_the_other_devices", "an_upload_goes_on_where_it_was_broken_off", "a_repeating_task_keeps_its_files", "files_of_a_shared_list", "files_move_with_their_task",
                                  "a_file_is_added_while_the_task_moves_or_goes", "the_key_is_replaced_and_the_files_stay", "an_account_is_deleted", "strangers", "many_random_moves"])
def test_files_of_tasks(base, name, monkeypatch):
    for x in "XY":
        id = str(uuid.uuid4())
        monkeypatch.setattr(test_files, x, id), monkeypatch.setattr(test_spaces, x, id)
    test = getattr(test_files, f"test_{name}")
    test(Cloud(base), 1) if name == "many_random_moves" else test(Cloud(base))


def test_room_and_erasing(base):
    c = Cloud(base)
    lev, = test_files.people(c, "lev")
    a, room = lev.device(), test_files.room
    test_files.make_list(a, test_files.X, "Taxes")
    a.sync()
    assert a.post("files", None) == {"used": 0, "limit": 250 << 20, "file": 50 << 20, "task": 50 << 20}
    c.manage("storage", "lev", "3")
    a.attach("t0", "large", bytes((3 << 20) + 1))
    assert test_files.refusal(a.send_files) == 507
    a.uploads.clear()
    assert test_files.refusal(lambda: a.post(f"files/{'ab' * 16}", {"size": (50 << 20) + 1})) == 413
    kept, gone = a.attach("t0", "kept", bytes(1 << 20)), a.attach("t0", "gone", bytes(1 << 20))
    test_files.send(a)
    given_up = a.attach("t0", "given up", bytes(5))
    a.post(f"files/{given_up}", {"size": 1 << 14})
    assert room(a) == ((2 << 20) + (1 << 14), 3 << 20)
    a.detach("t0", given_up)
    a.detach("t0", gone)
    a.sync()
    assert room(a) == (1 << 20, 3 << 20)
    c.manage("storage", "lev", "-")
    assert room(a) == (1 << 20, 250 << 20)
    parts = lambda id: a.post(f"files/{id}/0", None)
    assert len(parts(gone)) == len(parts(kept)) == (1 << 20) + 29
    time.sleep(16)  # TEST_KEEP
    assert test_files.refusal(lambda: parts(gone)) == 404 == test_files.refusal(lambda: parts(given_up)) and len(parts(kept)) == (1 << 20) + 29


def test_strangers(base):
    assert admin(base, token="x" * 30, action="stats")[0] == 404
    assert call(f"{base}/api/auth")[2] == json.dumps({"providers": ["google"], "apple": False, "terms": False, "todo": {"client": "m", "tenant": "common"}, "web": "https://app.example.com/", "protocols": [3], "push": {"apple": False, "google": None}}, separators=(",", ":"))
    for path in ("api/oauth/start/google?redirect=https://evil.example&state=" + "s" * 20 + "&challenge=" + "c" * 43, "api/oauth/start/google"):
        assert call(f"{base}/{path}")[0] == 400
    assert call(f"{base}/api/oauth/start/microsoft")[0] == 404 and call(f"{base}/nothing")[0] == 404
    assert call(f"{base}/api/sync", b"[]", "x")[0] == 401 and call(f"{base}/api/login", b"[]")[0] == 422


def unpack(token):
    return [json.loads(base64.urlsafe_b64decode(x + "==")) for x in token.split(".")[:2]]


def test_phones_are_woken_up():
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa, utils
    pem = lambda k: k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    apple, google = ec.generate_private_key(ec.SECP256R1()), rsa.generate_private_key(65537, 2048)
    push = ThreadingHTTPServer(("127.0.0.1", 0), Push)
    threading.Thread(target=push.serve_forever, daemon=True).start()
    firebase = {"project": "p", "app": "1:2:android:3", "key": "k", "sender": "2"}
    with running(APPLE_TEAM_ID="team", APPLE_KEY_ID="kid", APPLE_PRIVATE_KEY=pem(apple).replace("\n", "\\n"), APPLE_PUSH="on", TEST_PUSH=f"http://127.0.0.1:{push.server_port}",
                 FIREBASE_APP=json.dumps(firebase), FIREBASE_KEY=json.dumps({"client_email": "a@b.c", "private_key": pem(google)})) as base:
        assert json.loads(call(f"{base}/api/auth")[2])["push"] == {"apple": True, "google": firebase}
        devices = {}
        for name in ("lev", "anna", "tablet"):
            if name != "tablet":
                assert admin(base, action="add", name=name, password="correct horse")[0] == 200
            devices[name] = json.loads(call(f"{base}/api/login", {"username": "anna" if name == "tablet" else name, "password": "correct horse", "device_name": name})[2])["token"]
        wants = lambda who, **body: call(f"{base}/api/push", body, devices[who])[0]
        phones = {"lev": "a" * 64, "anna": "b" * 64, "tablet": "cR3f_-xK4Qm9LzT7vWs2Bn"}
        assert [wants(who, service="google" if who == "tablet" else "apple", token=t) for who, t in phones.items()] == [200] * 3
        assert wants("lev", service="apple", token=phones["lev"]) == 200  # once more
        assert [wants("lev", service="apple", token=t) for t in ("short", "../../../../../x", 5)] == [422] * 3 and wants("lev", service="other", token="a" * 64) == 422
        assert call(f"{base}/api/push", {"service": None})[0] == 401

        apps = {}
        clock = lambda: int(time.time() * 1000)
        for who in ("lev", "anna"):
            def post(path, body=None, word=None, who=who):
                status, _, text = call(f"{base}/api/{path}", body, devices[who], **({"Authorization": f"Link {word}"} if word else {}))
                if status != 200:
                    raise asterleo.Refused(status)
                return json.loads(text)
            apps[who] = asterleo.connect(clock, post, new_secret())
        lev, anna = apps["lev"], apps["anna"]
        home = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
        lev.change("lists", home, name="Home", created_at=clock(), deleted=False)
        lev.sync()
        lev.share(home, "Lev")
        anna.join(lev.link(home, "https://app.example.com/"), "Anna")
        lev.sync()

        def after(edit):
            Push.heard.clear()
            edit()
            time.sleep(3)
            return sorted(path.split("/")[1] for path, _, _ in Push.heard)

        me = lambda app: app.rows["spaces"][home]["member"]
        assert after(lambda: (lev.new_task("t1", home, title="Paint", created_by=me(lev)), lev.new_task("t2", home, title="Door", created_by=me(lev)), lev.sync())) == ["3", "v1"]
        text = json.dumps(Push.heard)
        assert not any(x in text for x in ("Paint", "Home", "Lev", home, "t1"))  # they learn nothing but the moment
        (path, headers, body), (_, other, message) = sorted(Push.heard, key=lambda x: x[0])
        headers = {k.lower(): v for k, v in headers.items()}
        assert path == f"/3/device/{phones['anna']}" and body["aps"]["mutable-content"] == 1 and headers["apns-topic"] == "io.github.lnikitin.asterleo" and headers["apns-push-type"] == "alert"
        token = headers["authorization"].removeprefix("bearer ")
        assert unpack(token)[0] == {"alg": "ES256", "kid": "kid"} and unpack(token)[1]["iss"] == "team"
        raw = base64.urlsafe_b64decode(token.split(".")[2] + "==")
        signature = utils.encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        apple.public_key().verify(signature, token.rsplit(".", 1)[0].encode(), ec.ECDSA(hashes.SHA256()))
        assert message["message"]["fid"] == phones["tablet"] and {k.lower(): v for k, v in other.items()}["authorization"] == "Bearer g-token"
        signed, _, seal = Push.assertion.rpartition(".")
        google.public_key().verify(base64.urlsafe_b64decode(seal + "=="), signed.encode(), padding.PKCS1v15(), hashes.SHA256())

        # What is no news wakes up nobody, and neither do the changes of the account itself.
        assert after(lambda: (lev.change("tasks", "t1", title="White paint"), lev.sync())) == []
        assert after(lambda: (anna.sync(), anna.finish("t1", completed_by=me(anna)), anna.sync())) == ["3"]
        assert Push.heard[0][0].endswith(phones["lev"])
        # A phone without the app is forgotten, and so is one that has signed out or does not want it any more.
        Push.gone = {phones["anna"]}
        assert after(lambda: (lev.sync(), lev.new_task("t3", home, title="Key", created_by=me(lev)), lev.sync())) == ["3", "v1"]
        assert after(lambda: (lev.new_task("t4", home, title="Lamp", created_by=me(lev)), lev.sync())) == ["v1"]
        assert call(f"{base}/api/logout", {}, devices["tablet"])[0] == 200 and wants("lev", service=None) == 200
        assert after(lambda: (lev.new_task("t5", home, title="Rug", created_by=me(lev)), lev.sync(), anna.sync(), anna.finish("t4", completed_by=me(anna)), anna.sync())) == []
    push.shutdown()
