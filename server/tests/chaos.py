"""A test server behind a bad connection.

    python tests/chaos.py PORT          user "test", password "test-password"

Requests to PORT reach the real server only some of the time: they are refused, cut off before or after the server has
done its work, answered with an error of the proxy, delayed on the way there or back, or delivered twice. The tests of the apps control it with
    /chaos?rate=0.3     how many requests go wrong; 0 switches the trouble off
    /chaos?copy         makes a copy of the database
    /chaos?restore      stops the server, puts the copy back and starts the server again
    /chaos?user=NAME    adds a user with the same password, who has no key yet
    /chaos?polite       always answers something: Swift on Linux stops the whole program if there is no answer at all
"""

from __future__ import annotations

import asyncio
import os
import random
import socket
import sqlite3
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).parents[1]))
from app.auth import create_user  # noqa: E402
from app.db import copy_to  # noqa: E402

FOLDER = Path(tempfile.mkdtemp())
DB, COPY = FOLDER / "runleo.db", FOLDER / "copy.db"
rate = 0.0
polite = False
process: subprocess.Popen | None = None


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


INNER = free_port()


async def start() -> None:
    global process
    env = {**os.environ, "RUNLEO_DB": str(DB), "RUNLEO_USER": "test", "RUNLEO_PASSWORD": "test-password"}
    process = subprocess.Popen(
        [sys.executable, "-m", "uvicorn", "app.main:app", "--port", str(INNER), "--log-level", "warning"],
        cwd=Path(__file__).parents[1], env=env)
    for _ in range(100):
        await asyncio.sleep(0.1)
        try:
            await asyncio.to_thread(urllib.request.urlopen, f"http://127.0.0.1:{INNER}/api/health")
            return
        except OSError:
            pass
    raise RuntimeError("the server has not started")


async def control(query: str) -> None:
    global rate, polite
    q = parse_qs(query, keep_blank_values=True)
    if "rate" in q:
        rate = float(q["rate"][0])
    polite = polite or "polite" in q
    if "user" in q:
        conn = sqlite3.connect(DB, timeout=20)
        create_user(conn, q["user"][0], "test-password")
        conn.commit()
        conn.close()
    if "copy" in q:
        source, target = sqlite3.connect(DB), sqlite3.connect(COPY)
        copy_to(source, target)
        source.close()
        target.close()
    if "restore" in q:
        process.kill()
        process.wait()
        for f in FOLDER.glob("runleo.db*"):
            f.unlink()
        DB.write_bytes(COPY.read_bytes())
        await start()


async def forward(request: bytes) -> bytes:
    reader, writer = await asyncio.open_connection("127.0.0.1", INNER)
    try:
        writer.write(request)
        await writer.drain()
        return await reader.read()
    finally:
        writer.close()


OOPS = b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 15\r\nConnection: close\r\n\r\n<h1>Oops</h1>\r\n"


async def tunnel(request: bytes, reader: asyncio.StreamReader, writer: asyncio.StreamWriter,
                 inner_reader: asyncio.StreamReader, inner_writer: asyncio.StreamWriter) -> None:
    """A WebSocket. In times of trouble it does not live long, and sometimes it falls silent without being closed."""
    inner_writer.write(request)
    silent = False

    async def pipe(source: asyncio.StreamReader, target: asyncio.StreamWriter) -> None:
        while data := await source.read(65536):
            if not silent:
                target.write(data)
                await target.drain()

    async def trouble() -> None:
        nonlocal silent
        while True:
            await asyncio.sleep(random.random() * 3)
            if random.random() < rate:
                silent = True
                await asyncio.sleep(random.random() * 3)
                return

    tasks = [asyncio.create_task(x) for x in (pipe(reader, inner_writer), pipe(inner_reader, writer), trouble())]
    try:
        await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
    finally:
        for t in tasks:
            t.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        inner_writer.close()


async def handle(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
    answer, tunneled = b"", False
    try:
        head = await reader.readuntil(b"\r\n\r\n")
        lines = head.split(b"\r\n")
        path = urlsplit(lines[0].split(b" ")[1].decode())
        if path.path == "/chaos":
            await control(path.query)
            answer = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
            return
        headers = {k.lower(): v.strip() for k, _, v in (x.partition(b":") for x in lines[1:] if x)}
        if headers.get(b"upgrade", b"").lower() == b"websocket":
            inner = await asyncio.open_connection("127.0.0.1", INNER)
            tunneled = True
            return await tunnel(head, reader, writer, *inner)
        body = await reader.readexactly(int(headers.get(b"content-length", b"0")))
        kept = [x for x in lines[1:] if x and not x.lower().startswith((b"connection", b"expect"))]
        request = b"\r\n".join([lines[0], *kept, b"Connection: close", b"", body])
        trouble = random.choice(("refuse", "lose", "cut", "error", "slow", "late", "twice")) if random.random() < rate else ""
        if trouble == "refuse":
            return
        if trouble == "slow":
            await asyncio.sleep(random.random())
        if trouble == "twice" and path.path == "/api/sync":
            await forward(request)
        if trouble == "error":
            answer = OOPS
            return
        answer = await forward(request)
        if trouble == "late":  # the answer is old when it arrives
            await asyncio.sleep(random.random() * 3)
        if trouble == "lose":
            answer = b""
        if trouble == "cut":
            answer = answer[:random.randrange(len(answer) + 1)]
    except (OSError, asyncio.IncompleteReadError):
        pass  # the server is being restarted, or the app has hung up
    finally:
        try:
            writer.write(OOPS if polite and b"\r\n\r\n" not in answer and not tunneled else answer)
            await writer.drain()
            writer.close()
        except OSError:
            pass


async def main() -> None:
    await start()
    try:
        server = await asyncio.start_server(handle, "0.0.0.0", int(sys.argv[1]), limit=1 << 20)
        print("ready", flush=True)
        await server.serve_forever()
    finally:
        process.kill()


if __name__ == "__main__":
    asyncio.run(main())
