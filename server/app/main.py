"""HTTP API of the RunLeo server."""

from __future__ import annotations

import asyncio
import html
import ipaddress
import json
import logging
import os
import secrets
import sqlite3
import threading
from collections import Counter
from contextlib import asynccontextmanager, suppress
from typing import Annotated, Any, Iterator
from urllib.parse import parse_qsl, urlsplit

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Request, WebSocket, WebSocketDisconnect
from fastapi.concurrency import run_in_threadpool
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse, Response
from pydantic import BaseModel, Field, ValidationError
from starlette.requests import ClientDisconnect

from . import __version__, auth, db, maintenance, pages, sso, sync as sync_mod
from .live import hub

log = logging.getLogger("uvicorn.error")
# Failures are counted per user, so that one person cannot lock out a whole office behind the same address.
throttle = auth.LoginThrottle()
address_throttle = auth.LoginThrottle(max_failures=100)
name_throttle = auth.LoginThrottle(max_failures=100, window_s=3600)  # whatever the address: it can be forged or borrowed
login_slots = threading.BoundedSemaphore(8)  # more at once would hold up the requests of everyone else
sync_limit = auth.RateLimit(600, 60)  # per user; every edit is sent at once and fetched by the other devices
start_limit = auth.RateLimit(100, 600)  # per address; mobile networks put many people behind one
MAX_BODY, SMALL_BODY = 8 * 1024 * 1024, 64 * 1024  # of a sync and of everything else
MAX_LARGE = 3  # large requests that a user may send at the same time
_DUMMY_HASH = auth.hash_password("dummy")


def bootstrap_user() -> None:
    """Create the user from environment variables on first start."""
    name, password = os.environ.get("RUNLEO_USER", "").strip(), os.environ.get("RUNLEO_PASSWORD", "")
    conn = db.connect()
    try:
        if name and password and auth.find_user(conn, name) is None:
            if len(password) < 8:
                raise RuntimeError("RUNLEO_PASSWORD must be at least 8 characters long")
            auth.create_user(conn, name, password)
    finally:
        conn.close()


@asynccontextmanager
async def lifespan(_: FastAPI):
    sso.check_config()
    bootstrap_user()
    hub.start()
    stop = maintenance.start()
    yield
    stop()


app = FastAPI(title="RunLeo", version=__version__, lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


app.include_router(pages.router)


class BodyLimit:
    """Refuses oversized requests before they are read into memory."""

    def __init__(self, inner):
        self.inner = inner

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http" and scope["method"] in ("POST", "PUT", "PATCH"):
            headers = dict(scope["headers"])
            length = headers.get(b"content-length", b"")
            limit = MAX_BODY if scope["path"] == "/api/sync" else SMALL_BODY
            status = 411 if not length.isdigit() else 413 if len(length) > 12 or int(length) > limit else 0
            if status:
                return await JSONResponse({"detail": "Request too large"}, status)(scope, receive, send)
        await self.inner(scope, receive, send)


app.add_middleware(BodyLimit)


class WebVersion:
    """Lets the pages of the web version, and nobody else's, talk to the server from another site."""

    def __init__(self, inner):
        self.inner = inner

    async def __call__(self, scope, receive, send):
        web = urlsplit(sso.web_url())
        origin = f"{web.scheme}://{web.netloc}".encode()
        if scope["type"] != "http" or not web.netloc or dict(scope["headers"]).get(b"origin") != origin:
            return await self.inner(scope, receive, send)
        allow = {"Access-Control-Allow-Origin": origin.decode(), "Vary": "Origin"}
        if scope["method"] == "OPTIONS":
            allow |= {"Access-Control-Allow-Methods": "GET, POST", "Access-Control-Allow-Headers": "authorization, content-type",
                      "Access-Control-Max-Age": "86400"}
            return await Response(status_code=204, headers=allow)(scope, receive, send)

        async def answer(message):
            if message["type"] == "http.response.start":
                message["headers"] = [*message["headers"], *((k.encode(), v.encode()) for k, v in allow.items())]
            await send(message)

        await self.inner(scope, receive, answer)


app.add_middleware(WebVersion)


class SafeAnswers:
    """Headers that keep a browser from doing more with an answer than it is meant for."""

    def __init__(self, inner):
        self.inner = inner

    async def __call__(self, scope, receive, send):
        async def answer(message):
            if message["type"] == "http.response.start":
                known = {k.lower() for k, _ in message["headers"]}
                extra = {"X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
                         "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'"}
                if sso.public_url().startswith("https://"):
                    extra["Strict-Transport-Security"] = "max-age=31536000"
                message["headers"] = [*message["headers"], *((k.lower().encode(), v.encode()) for k, v in extra.items() if k.lower().encode() not in known)]
            await send(message)

        await self.inner(scope, receive, answer if scope["type"] == "http" else send)


app.add_middleware(SafeAnswers)


@app.exception_handler(RequestValidationError)
def wrong_request(_: Request, error: RequestValidationError) -> JSONResponse:
    """Names the wrong fields without repeating what was in them."""
    return _wrong(error.errors())


def _wrong(errors) -> JSONResponse:
    fields = sorted({".".join(str(x) for x in e["loc"] if x != "body") for e in errors} - {""})[:10]
    return JSONResponse({"detail": "Wrong request" + (f": {', '.join(fields)}" if fields else "")}, 422)


@app.get("/app", include_in_schema=False)
def web_home() -> Response:
    return RedirectResponse("/app/", 308)


@app.get("/app/{name:path}", include_in_schema=False)
def web(name: str) -> Response:
    """The web version on the same server, for those who run their own."""
    folder = sso.web_files()
    file = (folder / (name or "index.html")).resolve() if folder else None
    if not file or not file.is_relative_to(folder.resolve()) or not file.is_file() or file.name in ("_headers", "headers.json"):
        raise HTTPException(404, "Not Found")
    headers = json.loads((folder / "headers.json").read_text()) | {"Cache-Control": "no-cache"}
    kinds = {".js": "text/javascript", ".webmanifest": "application/manifest+json", ".webp": "image/webp"}
    return FileResponse(file, headers=headers, media_type=kinds.get(file.suffix))


def client_address(request: Request) -> str:
    """The caller's address; an IPv6 user owns a whole /64 network."""
    host = request.client.host if request.client else "?"
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return host
    return str(ipaddress.ip_network((ip, 64), strict=False)) if ip.version == 6 else host


def get_conn() -> Iterator[sqlite3.Connection]:
    conn = db.connect()
    try:
        yield conn
    finally:
        conn.close()


Conn = Annotated[sqlite3.Connection, Depends(get_conn)]


def bearer(authorization: Annotated[str, Header()] = "") -> str:
    scheme, _, token = authorization.partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise HTTPException(401, "Sign-in required")
    return token


Token = Annotated[str, Depends(bearer)]


def current_user(conn: Conn, token: Token) -> sqlite3.Row:
    user = auth.user_by_token(conn, token)
    if user is None:
        raise HTTPException(401, "Sign-in required")
    return user


User = Annotated[sqlite3.Row, Depends(current_user)]


class LoginIn(BaseModel):
    username: str = Field(max_length=100)
    password: str = Field(max_length=1000)
    device_name: str = Field("", max_length=1000)


class KeyIn(BaseModel):
    check: str | None = Field(None, pattern="^[0-9a-f]{32}$")
    replaces: str | None = Field(None, max_length=100)


class Item(BaseModel):
    id: str = Field(pattern="^[0-9a-f]{32}$")
    rev: int = Field(ge=0, lt=2**53)
    data: str = Field(pattern="^[A-Za-z0-9+/=]*$")


class SyncIn(BaseModel):
    protocol: int = 1
    key: str = Field("", max_length=100)
    cursor: str = Field("", max_length=100)
    items: list[Item] = Field([], max_length=1000)
    check: bool = False


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"app": "runleo", "version": __version__}


@app.post("/api/login")
def login(body: LoginIn, request: Request, conn: Conn) -> dict[str, str]:
    address, name = client_address(request), body.username.strip().lower()
    key = f"{address} {name}"
    if not login_slots.acquire(blocking=False):
        raise HTTPException(429, "Too many people are signing in, try again in a minute")
    try:
        if not (throttle.attempt(key) and address_throttle.attempt(address) and name_throttle.attempt(name)):
            raise HTTPException(429, "Too many attempts, try again in 15 minutes")
        user = auth.find_user(conn, body.username.strip())
        ok = auth.verify_password(body.password, (user and user["password_hash"]) or _DUMMY_HASH)
    finally:
        login_slots.release()
    if user is None or not user["password_hash"] or user["disabled"] or not ok:
        raise HTTPException(401, "Wrong username or password")
    throttle.succeeded(key, forget=True)
    address_throttle.succeeded(address)
    name_throttle.succeeded(name)
    return {"token": auth.issue_token(conn, user["id"], body.device_name), "username": user["username"]}


@app.get("/api/auth")
def auth_options() -> dict[str, Any]:
    """Which sign-in buttons the app should show, whether there are terms to accept, and how to import from Microsoft To Do."""
    return {"providers": list(sso.providers()), "apple": sso.apple_ready(), "terms": pages.enabled(), "todo": sso.todo_import()}


def _page(language: str, url: str = "") -> HTMLResponse:
    """The last page in the browser: returns to the app or asks to start again."""
    done, button, again = {
        "ru": ("Вернитесь в RunLeo", "Открыть RunLeo", "Ссылка для входа устарела. Начните вход в приложении заново."),
        "uz": ("RunLeo’ga qayting", "RunLeo’ni ochish", "Kirish havolasi eskirgan. Ilovada qaytadan boshlang."),
    }.get(language, ("Return to RunLeo", "Open RunLeo", "This sign-in link has expired. Start again in the app."))
    body, nonce = f"<h1>{again}</h1>", secrets.token_urlsafe(16)
    if url:
        # Browsers may block the automatic switch to an app, hence the button.
        script = json.dumps(url).replace("<", "\\u003c")
        body = f'<h1>{done}</h1><a href="{html.escape(url)}">{button}</a><script nonce="{nonce}">location.replace({script})</script>'
    return HTMLResponse(
        '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
        "<title>RunLeo</title><style>body{font:18px system-ui,sans-serif;text-align:center;margin:20vh 24px;"
        "color:#17211f;background:#f5fbf9}h1{font-size:24px}a{display:inline-block;margin-top:16px;padding:14px 28px;"
        "border-radius:28px;background:#0f766e;color:#fff;text-decoration:none}</style>" + body,
        status_code=200 if url else 400, headers={"Content-Security-Policy": pages.policy(nonce)})


def _private(response: Response) -> Response:
    response.headers["Cache-Control"] = "no-store"
    response.headers["Referrer-Policy"] = "no-referrer"
    return response


@app.get("/api/oauth/start/{provider}")
def oauth_start(
    provider: str, request: Request, redirect: str, state: str, challenge: str, lang: str = "en"
) -> Response:
    if not start_limit.allow(client_address(request)):
        raise HTTPException(429, "Too many sign-ins from this network, try again in 10 minutes")
    p = sso.providers().get(provider)
    if p is None:
        raise HTTPException(404, "This sign-in method is off")
    try:
        url, flow_state, browser = sso.start(p, redirect, state, challenge, lang)
    except sso.SsoError as e:
        raise HTTPException(400, str(e)) from e
    response = RedirectResponse(url, 302)
    # Ties the sign-in to this browser: the callback address does not work in anyone else's.
    response.set_cookie(
        f"runleo_{flow_state[:16]}", browser, max_age=sso.FLOW_TTL, path="/api/oauth", httponly=True,
        samesite="none" if provider == "apple" else "lax",  # Apple returns with a POST request from its own site
        secure=sso.public_url().startswith("https://"))
    return _private(response)


@app.get("/api/oauth/callback/{provider}")
def oauth_callback(
    provider: str, request: Request, conn: Conn, state: str = "", code: str = "", error: str = ""
) -> Response:
    return _finish(provider, request, conn, state, code, error)


@app.post("/api/oauth/callback/apple")
async def oauth_callback_apple(request: Request, conn: Conn) -> Response:
    form = dict(parse_qsl((await request.body()).decode("utf-8", "replace")))
    return await run_in_threadpool(
        _finish, "apple", request, conn, form.get("state", ""), form.get("code", ""), form.get("error", ""))


def _finish(provider: str, request: Request, conn: sqlite3.Connection, state: str, code: str, error: str) -> Response:
    cookie = f"runleo_{state[:16]}"
    flow, p = sso.flows.take(state), sso.providers().get(provider)
    if flow is None or p is None or flow.provider != provider or request.cookies.get(cookie) != flow.browser:
        return _private(_page(request.headers.get("accept-language", "")[:2]))
    try:
        if error or not code:
            cancelled = error in ("access_denied", "user_cancelled_authorize")
            raise sso.SsoError("cancelled" if cancelled else "failed", f"provider error: {error[:100]!r}")
        user_id = sso.sign_in(conn, provider, sso.finish(p, flow, code))
        url = sso.app_url(flow, code=sso.codes.put((user_id, flow.app_challenge)))
    except sso.SsoError as e:
        log.warning("%s sign-in refused (%s): %s", provider, e.code, e)
        url = sso.app_url(flow, error=e.code)
    response = RedirectResponse(url, 302) if url.startswith("http") else _page(flow.language, url)
    response.delete_cookie(cookie, path="/api/oauth")
    return _private(response)


class ExchangeIn(BaseModel):
    code: str = Field(max_length=200)
    verifier: str = Field(max_length=200)
    device_name: str = Field("", max_length=1000)


@app.post("/api/oauth/token")
def oauth_token(body: ExchangeIn, conn: Conn) -> dict[str, str]:
    item = sso.codes.take(body.code)
    if item is None or item[1] != sso.s256(body.verifier):
        raise HTTPException(401, "The sign-in code is invalid or has expired")
    user = conn.execute("SELECT * FROM users WHERE id = ? AND NOT disabled", (item[0],)).fetchone()
    if user is None:
        raise HTTPException(401, "The user is disabled")
    return {"token": auth.issue_token(conn, user["id"], body.device_name), "username": user["username"]}


class AppleIn(BaseModel):
    code: str = Field(max_length=2000)
    nonce: str = Field(min_length=20, max_length=200)
    device_name: str = Field("", max_length=1000)


@app.post("/api/oauth/apple")
def oauth_apple(body: AppleIn, request: Request, conn: Conn) -> dict[str, str]:
    """Sign in with Apple on an iPhone, where the system itself asks the user."""
    if not start_limit.allow(client_address(request)):
        raise HTTPException(429, "Too many sign-ins from this network, try again in 10 minutes")
    if not sso.apple_ready():
        raise HTTPException(404, "This sign-in method is off")
    try:
        user_id = sso.sign_in(conn, "apple", sso.finish_native(body.code, body.nonce))
    except sso.SsoError as e:
        log.warning("apple sign-in refused (%s): %s", e.code, e)
        raise HTTPException(403, e.code) from e
    user = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
    return {"token": auth.issue_token(conn, user_id, body.device_name), "username": user["username"]}


@app.post("/api/logout")
def logout(conn: Conn, token: Token) -> dict[str, bool]:
    auth.revoke_token(conn, token)
    return {"ok": True}


@app.post("/api/logout/all")
def logout_all(conn: Conn, user: User) -> dict[str, bool]:
    conn.execute("DELETE FROM tokens WHERE user_id = ?", (user["id"],))
    hub.notify(user["id"])
    return {"ok": True}


@app.post("/api/account/delete")
def delete_account(conn: Conn, user: User, later: BackgroundTasks) -> dict[str, bool]:
    access = sso.access_to_revoke(conn, user["id"])
    auth.delete_user(conn, user["id"])
    later.add_task(sso.revoke, access)
    hub.notify(user["id"])
    return {"ok": True}


@app.post("/api/key")
def do_key(body: KeyIn, conn: Conn, user: User) -> dict[str, str | None]:
    """Which key the rows of the user are encrypted with. The first device sets it, see sync.key."""
    check, news = sync_mod.key(conn, user["id"], body.check, body.replaces)
    if news:
        hub.notify(user["id"])
    return {"check": check}


WRONG_KEY = "The data is encrypted with another key"
_large: Counter[int] = Counter()  # requests that are being received, per user


@app.post("/api/sync")
async def do_sync(request: Request, conn: Conn, user: User) -> Any:
    """Only a signed-in device may send much: its token is checked before the request is read."""
    if not sync_limit.allow(user["id"]):
        raise HTTPException(429, "Too many requests", {"Retry-After": "20"})
    large = int(request.headers["content-length"]) > SMALL_BODY
    if large and _large[user["id"]] >= MAX_LARGE:
        raise HTTPException(429, "Too many requests", {"Retry-After": "5"})
    _large[user["id"]] += large
    try:
        text = await request.body()
        return await run_in_threadpool(_sync, text, conn, user)
    except ClientDisconnect:
        return Response(status_code=400)  # nobody reads it
    finally:
        _large[user["id"]] -= large
        if not _large[user["id"]]:
            del _large[user["id"]]


def _sync(text: bytes, conn: sqlite3.Connection, user: sqlite3.Row) -> Any:
    try:
        body = SyncIn.model_validate_json(text)
    except ValidationError as e:
        return _wrong(e.errors(include_input=False, include_url=False, include_context=False))
    if body.protocol != 3:
        raise HTTPException(426, "Update the app")  # older versions sent the data without encryption
    try:
        reply, news = sync_mod.sync(conn, user["id"], body.key, body.cursor, [(i.id, i.rev, i.data) for i in body.items], body.check)
    except sync_mod.WrongKey:
        raise HTTPException(409, WRONG_KEY) from None
    if news:
        hub.notify(user["id"])
    return reply


@app.websocket("/api/live")
async def live(ws: WebSocket, key: str = "", authorization: Annotated[str, Header()] = "", sec_websocket_protocol: Annotated[str, Header()] = "") -> None:
    """Sends {"rev": N}, the revision of the last change, at once and after every change. Answers "ping" with "pong".

    A browser cannot set headers here, so it sends the token as the second subprotocol: "runleo, TOKEN".
    """
    protocol, _, token = (x.strip() for x in sec_websocket_protocol.partition(","))

    def look() -> tuple[int, int]:
        conn = db.connect()
        try:
            user = current_user(conn, token or bearer(authorization))["id"]
            sync_mod.check_key(conn, user, key)
            return user, sync_mod.latest(conn, user)
        except sync_mod.WrongKey:
            raise HTTPException(409, WRONG_KEY) from None
        finally:
            conn.close()

    try:
        user_id, _ = await run_in_threadpool(look)
        event = hub.join(user_id)
        if event is None:
            raise HTTPException(429, "Too many open connections")
    except HTTPException as e:
        return await ws.send_denial_response(JSONResponse({"detail": e.detail}, e.status_code))

    async def listen() -> None:
        while True:
            if await ws.receive_text() == "ping":
                await ws.send_text("pong")

    async def tell() -> None:
        while True:
            event.clear()
            await ws.send_json({"rev": (await run_in_threadpool(look))[1]})
            await event.wait()

    await ws.accept("runleo" if protocol == "runleo" else None)
    tasks = [asyncio.create_task(listen()), asyncio.create_task(tell())]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        hub.leave(user_id, event)
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        with suppress(RuntimeError, WebSocketDisconnect):  # signed out, or the device has gone
            await ws.close(4401)
