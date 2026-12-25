"""Thousands of random histories of several devices, without a network and without waiting.

Requests and answers get lost, arrive twice or late, clocks are wrong, and the server is restored from a copy.
At the end all devices must have the same data and every edit.
"""

import json
import os
import random
import sqlite3
from pathlib import Path

import pytest
from model import Device, merge_rows

from app import auth, db, sync as sync_mod

FIRST = int(os.environ.get("RUNLEO_TEST_SEED") or 1)
RUNS = int(os.environ.get("RUNLEO_TEST_RUNS") or 150)


def database() -> sqlite3.Connection:
    conn = sqlite3.connect(":memory:", isolation_level=None)
    conn.row_factory = sqlite3.Row
    db._migrate(conn)
    return conn


class World:
    def __init__(self, seed: int, monkeypatch):
        self.rnd = random.Random(seed)
        self.time = 1_800_000_000_000
        monkeypatch.setattr(auth, "now_ms", lambda: self.time)
        monkeypatch.setattr(sync_mod, "now_ms", lambda: self.time)
        self.conn = database()
        self.conn.execute("INSERT INTO users (id, username, password_hash, created_at) VALUES (1, 'u', '', 0)")
        self.conn.execute("INSERT INTO lists (id, user_id, is_default, updated_at, rev) VALUES ('l', 1, 1, 1, 1)")
        db.next_rev(self.conn)
        self.copy = None
        self.devices = [Device(lambda skew=skew: self.time + skew) for skew in (0, 40 * 60_000, -3 * 3_600_000, 700)]
        self.road: list[tuple[Device, dict]] = []  # requests on their way
        self.log: list[str] = []

    def serve(self, request: dict, check: bool = False) -> dict:
        return sync_mod.sync(self.conn, 1, request["cursor"], request["changes"], check)[0]

    def note(self, d: Device, request: dict, reply: dict, what: str) -> None:
        sent = [(r["id"], r["note"], r.get("base")) for r in request["changes"].get("tasks", [])]
        got = [(r["id"], r["note"]) for r in reply["changes"]["tasks"]]
        if sent or got:
            self.log.append(f"{self.devices.index(d)} {what} {sent} -> {got}{' RESET' if reply['reset'] else ''}")

    def sync(self, d: Device) -> None:
        for _ in range(60):
            request = d.request()
            reply = self.serve(request)
            self.note(d, request, reply, "end")
            d.take(request, reply)
            if not d.pending() and not reply["more"]:
                return
        raise AssertionError("the sync does not come to an end")

    def backup(self) -> None:
        self.copy = sqlite3.connect(":memory:")
        db.copy_to(self.conn, self.copy)

    def restore(self) -> None:
        self.copy.backup(self.conn)
        db._migrate(self.conn)


def run(seed: int, monkeypatch, steps: int = 120) -> None:
    w = World(seed, monkeypatch)
    try:
        play(w, seed, monkeypatch, steps)
    finally:
        for conn in (w.conn, w.copy):
            if conn:
                conn.close()


def play(w: World, seed: int, monkeypatch, steps: int) -> None:
    rnd = w.rnd
    monkeypatch.setattr(sync_mod, "PAGE", rnd.choice((2, 5, 1000)))
    for d in w.devices:
        w.sync(d)
    lines: dict[str, set[str]] = {}
    erased: dict[str, set[str]] = {}
    opened: dict[tuple[int, str], str] = {}
    titles: dict[str, list[tuple[int, str]]] = {}
    deleted: dict[str, int] = {}
    edits: dict[str, int] = {}
    n = 0
    backup_at, restore_at = (rnd.randrange(steps // 2), rnd.randrange(steps // 2, steps)) if rnd.random() < .6 else (None, None)
    for step in range(steps):
        w.time += rnd.choice((1, 20, 3000, 60_000))
        i = rnd.randrange(len(w.devices))
        d = w.devices[i]
        tasks = d.tasks()
        t = rnd.choice(tasks) if tasks else None
        n += 1
        kind = rnd.choice(("new", "title", "note", "note", "note", "erase", "next", "move", "delete", "send", "send", "send", "send"))
        if step == backup_at:
            w.backup()
            w.log.append("--- copy")
        if step == restore_at:
            w.restore()
            w.log.append("--- restore")
        if kind == "new" and len(tasks) < 3:
            id = f"t{n}"
            d.add(id, list_id="l", title=f"new {n}", note="", position=float(-n), deleted=False, created_at=w.time)
            titles[id] = [(w.time, f"new {n}")]
            edits[id] = w.time
            w.log.append(f"{i} new {id}")
        elif kind == "title" and t:
            d.edit(t["id"], title=f"title {n}")
            titles[t["id"]].append((w.time, f"title {n}"))
            edits[t["id"]] = w.time
            w.log.append(f"{i} {t['id']} title {n}")
        elif kind == "note" and t and rnd.random() < .15:
            opened[i, t["id"]] = t["note"]  # the user starts typing, and in the meantime the note may change
        elif kind == "note" and t:
            start = opened.pop((i, t["id"]), t["note"])
            d.set_note(t["id"], (start + f"\nline {n}").strip(), start)
            lines.setdefault(t["id"], set()).add(f"line {n}")
            edits[t["id"]] = w.time
            w.log.append(f"{i} {t['id']} note +{n}: {start!r}")
        elif kind == "erase" and t and t["note"] and (i, t["id"]) not in opened and rnd.random() < .5:
            line = rnd.choice(t["note"].split("\n"))
            d.set_note(t["id"], "\n".join(x for x in t["note"].split("\n") if x != line), t["note"])
            erased.setdefault(t["id"], set()).add(line)
            edits[t["id"]] = w.time
            w.log.append(f"{i} {t['id']} note -{line}")
        elif kind == "next" and t and rnd.random() < .3 and not t.get("is_completed") and len(t["id"]) < 6:
            copy = t["id"] + "+"
            if copy not in d.rows["tasks"]:
                titles.setdefault(copy, []).append((w.time, t["title"]))
                edits[copy] = w.time
                lines[copy] = lines.get(copy, set()) | set(t["note"].split("\n")) - {""}
                erased.setdefault(copy, set()).update(erased.get(t["id"], ()))
            d.next(t["id"])
            edits[t["id"]] = w.time
            w.log.append(f"{i} next {t['id']}: {t['note']!r}")
        elif kind == "move" and t:
            d.edit(t["id"], position=t["position"] - rnd.random())
        elif kind == "delete" and t and rnd.random() < .3:
            d.edit(t["id"], deleted=True)
            deleted[t["id"]] = w.time
            w.log.append(f"{i} delete {t['id']}")
        elif kind == "send":
            w.road.append((d, d.request()))
        # Something of what is on its way arrives, not always in order.
        while w.road and rnd.random() < .6:
            sender, request = w.road.pop(rnd.randrange(len(w.road)))
            fate = rnd.random()
            if fate < .2:
                w.log.append(f"{w.devices.index(sender)} request lost")
                continue
            reply = w.serve(request)
            if fate < .3:
                reply = w.serve(request)
            w.note(sender, request, reply, "answer lost" if fate > .8 else "synced")
            if fate <= .8:
                sender.take(request, reply)
    for _ in range(3):
        for d in w.devices:
            w.sync(d)
    final = {r["id"]: r for r in w.devices[0].tasks()}
    story = "\n".join(w.log)
    for d in w.devices:
        assert d.tasks() == w.devices[0].tasks(), story
        assert not any("base" in r for r in d.tasks()), story
    for id, expected in lines.items():
        if id not in deleted:
            lost = expected - erased.get(id, set()) - set(final[id]["note"].split("\n"))
            assert not lost, f"seed {seed}: {lost} not in the note of {id}: {final[id]['note']!r}\n{story}"
    for id, writes in titles.items():
        if id not in deleted:
            possible = [t for at, t in writes if at >= writes[-1][0] - 1500]
            assert final[id]["title"] in possible, f"seed {seed}: title of {id}\n{story}"
        elif edits[id] > deleted[id] + 1500:
            assert id in final, f"seed {seed}: {id} was edited after the deletion\n{story}"
            assert final[id]["title"], f"seed {seed}: {id} came back without its title\n{story}"


def test_nothing_is_lost(monkeypatch):
    for seed in range(FIRST, FIRST + RUNS):
        with monkeypatch.context() as patch:
            run(seed, patch)


RULES = json.loads((Path(__file__).parents[2] / "tests/rules.json").read_text(encoding="utf-8"))


@pytest.mark.parametrize("case", RULES["unsent"], ids=lambda c: c["name"])
def test_unsent(case):
    assert merge_rows(case["local"], case["remote"]) == case["result"]


@pytest.mark.parametrize("case", RULES["merge"], ids=lambda c: c["name"])
def test_same_rules_in_the_apps(case):
    for local, remote in ((case["a"], case["b"]), (case["b"], case["a"])):
        merged = merge_rows(local, remote) or remote
        assert merged == case["result"] | ({"title": ""} if case["result"]["deleted"] and not merged["title"] else {})
