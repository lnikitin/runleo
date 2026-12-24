"""HTTP API of the RunLeo server."""

from __future__ import annotations

import os
import sqlite3
from contextlib import asynccontextmanager
from typing import Annotated, Any, Iterator

from fastapi import Depends, FastAPI, Header, HTTPException, Request
from pydantic import BaseModel, Field

from . import __version__, auth, db, sync as sync_mod

throttle = auth.LoginThrottle()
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
    bootstrap_user()
    yield


app = FastAPI(title="RunLeo", version=__version__, lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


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
    device_name: str = ""


class SyncIn(BaseModel):
    since: int = Field(ge=0)
    changes: dict[str, list[Any]] = {}


@app.get("/api/health")
def health() -> dict[str, str]:
    return {"app": "runleo", "version": __version__}


@app.post("/api/login")
def login(body: LoginIn, request: Request, conn: Conn) -> dict[str, str]:
    key = request.client.host if request.client else "?"
    if throttle.blocked(key):
        raise HTTPException(429, "Too many attempts, try again in 15 minutes")
    user = auth.find_user(conn, body.username.strip())
    ok = auth.verify_password(body.password, user["password_hash"] if user else _DUMMY_HASH)
    if user is None or not ok:
        throttle.fail(key)
        raise HTTPException(401, "Wrong username or password")
    throttle.reset(key)
    return {"token": auth.issue_token(conn, user["id"], body.device_name), "username": user["username"]}


@app.post("/api/logout")
def logout(conn: Conn, token: Token) -> dict[str, bool]:
    auth.revoke_token(conn, token)
    return {"ok": True}


@app.post("/api/sync")
def do_sync(body: SyncIn, conn: Conn, user: User) -> dict[str, Any]:
    try:
        return sync_mod.sync(conn, user["id"], body.since, body.changes)
    except sync_mod.BadChange as e:
        raise HTTPException(422, str(e)) from e
