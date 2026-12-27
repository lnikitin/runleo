"""A test server behind a bad connection.

    python tests/chaos.py PORT          user "test", password "test-password"
    python tests/chaos.py PORT cloud    the same with the server from the folder cloud, run by wrangler

Requests to PORT reach the real server only some of the time: they are refused, cut off before or after the server has
done its work, answered with an error of the proxy, delayed on the way there or back, or delivered twice. The tests of the apps control it with
    /chaos?rate=0.3     how many requests go wrong; 0 switches the trouble off
    /chaos?swallow=2    the next two syncs vanish: they do not reach the server, and nobody answers or hangs up
    /chaos?copy         makes a copy of the database
    /chaos?restore      stops the server, puts the copy back and starts the server again
    /chaos?user=NAME    adds a user with the same password, who has no key yet
    /chaos?set=ASTERLEO_MOVED:https://new.example    starts the server again with this setting, or without it if the value is empty
    /chaos?polite       always answers something: Swift on Linux stops the whole program if there is no answer at all
"""

from __future__ import annotations

import asyncio
import json
import os
import random
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import traceback
import urllib.request
from collections.abc import Callable
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from service import program

CLOUD = Path(__file__).parents[2] / "cloud" if "cloud" in sys.argv else None
ADMIN = "only-for-the-tests-0123456789"
FOLDER = Path(tempfile.mkdtemp())
DB, COPY = FOLDER / "asterleo.db", FOLDER / "copy.db"
rate = 0.0
swallow = 0
polite = False
settings: dict[str, str] = {}
process: subprocess.Popen | None = None
# Paths that are answered here: they get the query and the body, and return the whole answer.
own: dict[str, Callable[[str, bytes], bytes]] = {}


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


INNER = free_port()


def environment() -> dict[str, str]:
    return {**os.environ, "ASTERLEO_DB": str(DB), "ASTERLEO_LISTEN": f"127.0.0.1:{INNER}", "ASTERLEO_USER": "test", "ASTERLEO_PASSWORD": "test-password", **settings}


def add_user(name: str) -> None:
    if CLOUD:
        body = json.dumps({"action": "add", "name": name, "password": "test-password"}).encode()
        urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{INNER}/api/admin", body, {"Authorization": f"Bearer {ADMIN}"}))
        return
    subprocess.run([program(), "adduser", name], env=environment(), input="test-password\n", text=True, check=True, stdout=subprocess.DEVNULL)


def stop() -> None:
    if sys.platform == "win32":
        process.kill()
    else:
        os.killpg(process.pid, signal.SIGKILL)  # wrangler has started others
    process.wait()


async def start() -> None:
    global process
    env, command = environment(), [] if CLOUD else [program()]
    if CLOUD:
        (CLOUD / "public").mkdir(exist_ok=True)
        env |= {"WRANGLER_SEND_METRICS": "false", "CI": "1"}
        command = ["npx", "wrangler", "dev", "--ip", "127.0.0.1", "--port", str(INNER), "--inspector-port", str(free_port()), "--persist-to", str(DB), "--var", f"ADMIN_TOKEN:{ADMIN}",
                   "--log-level", "warn", "--show-interactive-dev-session", "false", *(x for name, value in settings.items() for x in ("--var", f"{name}:{value}"))]
    process = subprocess.Popen(command, cwd=CLOUD, env=env, start_new_session=True)
    for _ in range(300):
        await asyncio.sleep(0.1)
        try:
            await asyncio.to_thread(urllib.request.urlopen, f"http://127.0.0.1:{INNER}/api/health")
            if CLOUD:
                await asyncio.to_thread(add_user, "test")
            return
        except OSError:
            pass
    raise RuntimeError("the server has not started")


async def control(query: str) -> None:
    global rate, swallow, polite
    q = parse_qs(query, keep_blank_values=True)
    if "rate" in q:
        rate = float(q["rate"][0])
    if "swallow" in q:
        swallow = int(q["swallow"][0])
    polite = polite or "polite" in q
    if "user" in q:
        await asyncio.to_thread(add_user, q["user"][0])
    for name, _, value in (x.partition(":") for x in q.get("set", [])):
        settings[name] = value
    if "set" in q:
        stop()
        await start()
    if "copy" in q and CLOUD:
        stop()
        shutil.rmtree(COPY, ignore_errors=True)
        shutil.copytree(DB, COPY)
        await start()
    elif "copy" in q:
        COPY.unlink(missing_ok=True)
        await asyncio.to_thread(subprocess.run, [program(), "copy", str(COPY)], env=environment(), check=True)
    if "restore" in q:
        stop()
        if CLOUD:
            shutil.rmtree(DB)
            shutil.copytree(COPY, DB)
        else:
            for f in FOLDER.glob("asterleo.db*"):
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
    global swallow
    answer, tunneled = b"", False
    try:
        head = await reader.readuntil(b"\r\n\r\n")
        lines = head.split(b"\r\n")
        path = urlsplit(lines[0].split(b" ")[1].decode())
        if path.path == "/chaos":
            try:
                await control(path.query)
            except Exception:
                traceback.print_exc()
                raise
            answer = b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
            return
        headers = {k.lower(): v.strip() for k, _, v in (x.partition(b":") for x in lines[1:] if x)}
        if headers.get(b"upgrade", b"").lower() == b"websocket":
            inner = await asyncio.open_connection("127.0.0.1", INNER)
            tunneled = True
            return await tunnel(head, reader, writer, *inner)
        body = await reader.readexactly(int(headers.get(b"content-length", b"0")))
        if path.path in own:
            answer = own[path.path](path.query, body)
            return
        if swallow and path.path.endswith("/sync"):
            swallow -= 1
            await reader.read()  # until the app gives up
            return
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


async def main(port: int) -> None:
    if sys.platform != "win32":
        asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, asyncio.current_task().cancel)
    await start()
    try:
        server = await asyncio.start_server(handle, "0.0.0.0", port, limit=1 << 20)
        print("ready", flush=True)
        await server.serve_forever()
    finally:
        stop()


def run(port: int) -> None:
    try:
        asyncio.run(main(port))
    except asyncio.CancelledError:
        pass


if __name__ == "__main__":
    run(int(sys.argv[1]))
