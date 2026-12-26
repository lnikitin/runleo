"""Starts the real server for the tests, on a port of its own, and talks to it like an app or a browser would.

Build it first:  cd rust && cargo build --profile server -p asterleo-server --bins --examples
"""

from __future__ import annotations

import base64
import http.client
import json
import os
import re
import sqlite3
import subprocess
import sys
import threading
import time
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qsl, urlencode

ROOT = Path(__file__).parents[2]
sys.path[:0] = [str(ROOT / "server/tools"), str(Path(__file__).parent)]


def program(name: str = "asterleo-server") -> str:
    """The finished program; ASTERLEO_PROGRAMS names another folder."""
    folder = Path(os.environ.get("ASTERLEO_PROGRAMS") or ROOT / "rust/target/server")
    file = folder / (name + (".exe" if sys.platform == "win32" else ""))
    if not file.exists():
        raise SystemExit(f"{file} is missing. Build it: cd rust && cargo build --profile server -p asterleo-server --bins --examples")
    return str(file)


class Answer:
    def __init__(self, r: http.client.HTTPResponse):
        self.status, self.headers, self.content = r.status, r.headers, r.read()

    @property
    def text(self) -> str:
        return self.content.decode()

    def json(self):
        return json.loads(self.content)


class Service:
    """The server with its data in [folder]. Settings that are not named here are the usual ones."""

    def __init__(self, folder: Path, **settings: str):
        self.folder, self.db = folder, folder / "data/asterleo.db"
        self.settings = {"ASTERLEO_USER": "lev", "ASTERLEO_PASSWORD": "correct horse"} | settings
        self.process: subprocess.Popen | None = None
        self.lines: list[str] = []
        self.cookies: dict[str, str] = {}

    def environment(self) -> dict[str, str]:
        clean = {k: v for k, v in os.environ.items() if not re.match("ASTERLEO_|GOOGLE_|MICROSOFT_|APPLE_|FORWARDED_", k)}
        return clean | {"ASTERLEO_DB": str(self.db), "ASTERLEO_LISTEN": "127.0.0.1:0"} | self.settings

    def start(self, **settings: str) -> Service:
        self.settings |= settings
        self.process = subprocess.Popen([program()], env=self.environment(), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8")
        self.lines = []
        for line in self.process.stdout:
            self.lines.append(line)
            if m := re.search(r" listens on 127\.0\.0\.1:(\d+)$", line):
                self.port = int(m[1])
                threading.Thread(target=lambda out=self.process.stdout, lines=self.lines: lines.extend(out), daemon=True).start()
                return self
        raise RuntimeError("".join(self.lines) or "nothing")

    def stop(self, hard: bool = False) -> None:
        if self.process:
            self.process.kill() if hard else self.process.terminate()
            assert self.process.wait(10) == 0 or hard or sys.platform == "win32", self.lines[-5:]
            self.process = None

    def restart(self, **settings: str) -> None:
        self.stop()
        self.start(**settings)

    def log(self, text: str) -> str:
        """Waits for a line with [text]."""
        for _ in range(200):
            if found := [x for x in self.lines if text in x]:
                return found[-1]
            time.sleep(0.01)
        raise AssertionError(f"{text!r} is not in the log: {self.lines[-5:]}")

    def manage(self, *args: str, keys: str = "") -> str:
        """A command of the administrator. What it says when it fails is raised."""
        r = subprocess.run([program(), *args], env=self.environment(), input=keys, capture_output=True, text=True, encoding="utf-8")
        if r.returncode:
            raise RuntimeError(r.stderr)
        return r.stdout

    def sql(self, query: str, *values) -> list[tuple]:
        with closing(sqlite3.connect(self.db, timeout=20, isolation_level=None)) as conn:
            return conn.execute(query, values).fetchall()

    def request(self, method: str, path: str, body: bytes | None = None, headers: dict | None = None, **query: str) -> Answer:
        with closing(http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)) as c:
            jar = {"Cookie": "; ".join(f"{k}={v}" for k, v in self.cookies.items())} if self.cookies else {}
            c.request(method, path + ("?" + urlencode(query) if query else ""), body, jar | (headers or {}))
            r = Answer(c.getresponse())
        for x in r.headers.get_all("Set-Cookie") or []:
            name, _, rest = x.partition("=")
            self.cookies.pop(name, None) if "Max-Age=0" in rest else self.cookies.update({name: rest.split(";")[0]})
        return r

    def get(self, path: str, headers: dict | None = None, **query: str) -> Answer:
        return self.request("GET", path, headers=headers, **query)

    def post(self, path: str, json_body=None, headers: dict | None = None, content: bytes | str | None = None) -> Answer:
        data = json.dumps(json_body or {}) if content is None else content
        return self.request("POST", path, data.encode() if isinstance(data, str) else data, {"Content-Type": "application/json"} | (headers or {}))


class StandIn:
    """Takes the place of Google, Microsoft and Apple: signs everybody in with [claims] and remembers what it was asked."""

    def __init__(self):
        self.claims: dict = {}
        self.sent: list[tuple[str, dict]] = []
        self.answer = lambda form: {}
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                form = dict(parse_qsl(self.rfile.read(int(self.headers["Content-Length"])).decode()))
                outer.sent.append((self.path, form))
                body = json.dumps(outer.reply(form)).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.setting = f"sign_in=http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def reply(self, form: dict) -> dict:
        token = base64.urlsafe_b64encode(json.dumps({"aud": form["client_id"]} | self.claims).encode()).decode().rstrip("=")
        return {"id_token": f"h.{token}.s"} | self.answer(form)
