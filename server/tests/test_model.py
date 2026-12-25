"""Thousands of random histories of several devices, without a network and without waiting.

Requests and answers get lost, arrive twice or late, clocks are wrong, and the server is restored from a copy.
At the end all devices must have the same data and every edit.
"""

import copy
import json
import os
import random
import sqlite3
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parents[1] / "tools"))

import runleo  # noqa: E402
from runleo import Device, merge_rows, named, wire  # noqa: E402

from app import db, sync as sync_mod  # noqa: E402

FIRST = int(os.environ.get("RUNLEO_TEST_SEED") or 1)
RUNS = int(os.environ.get("RUNLEO_TEST_RUNS") or 150)
HOME = named("default list")


def database() -> sqlite3.Connection:
    conn = sqlite3.connect(":memory:", isolation_level=None)
    conn.row_factory = sqlite3.Row
    db._migrate(conn)
    return conn


class World:
    def __init__(self, seed: int, monkeypatch):
        self.rnd = random.Random(seed)
        self.time = 1_800_000_000_000
        monkeypatch.setattr(sync_mod, "now_ms", lambda: self.time)
        self.conn = database()
        self.conn.execute("INSERT INTO users (id, username, password_hash, created_at) VALUES (1, 'u', '', 0)")
        sync_mod.key(self.conn, 1, "k", None)
        self.copy = None
        self.devices = [Device(lambda skew=skew: self.time + skew) for skew in (0, 40 * 60_000, -3 * 3_600_000, 700)]
        self.road: list[tuple[Device, dict, list]] = []  # requests on their way
        self.log: list[str] = []

    def send(self, d: Device) -> tuple[dict, list]:
        """The rows travel open here. That the server does not look into them is tested in test_sync.py."""
        request = d.request()
        return request, [(f"{t}/{id}", max(r.get("rev", 0), 0), json.dumps(wire(r))) for (t, id), r in request["sent"].items()]

    def serve(self, request: dict, items: list) -> dict:
        reply = sync_mod.sync(self.conn, 1, "k", request["cursor"], items)[0]
        assert not reply["rejected"]
        return reply | {"accepted": {tuple(k.split("/")): v for k, v in reply["accepted"].items()},
                        "items": [(r["id"].split("/")[0], r["rev"], json.loads(r["data"])) for r in reply["items"]]}

    def note(self, d: Device, request: dict, reply: dict, what: str) -> None:
        sent = [(i, r.get("note"), r.get("rev", 0), r.get("base")) for (t, i), r in request["sent"].items() if t == "tasks"]
        got = [(r["id"], r.get("note"), rev) for t, rev, r in reply["items"] if t == "tasks"]
        if sent or got:
            accepted = {i: rev for (t, i), rev in reply["accepted"].items() if t == "tasks"}
            self.log.append(f"{self.devices.index(d)} {what} {sent} -> {accepted} {got}{' RESET' if reply['reset'] else ''}")

    def sync(self, d: Device) -> None:
        for _ in range(60):
            request, items = self.send(d)
            reply = self.serve(request, items)
            self.note(d, request, reply, "end")
            d.take(request, reply)
            if not d.pending() and not reply["more"]:
                d.settle()
                if not d.pending():
                    return
        raise AssertionError("the sync does not come to an end")

    def backup(self) -> None:
        self.copy = sqlite3.connect(":memory:")
        db.copy_to(self.conn, self.copy)

    def restore(self) -> None:
        if self.rnd.random() < .3:
            self.copy.execute("DELETE FROM marks WHERE name = 'copy'")  # made by other means: it does not know that it is a copy
            self.copy.commit()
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
    unsure: set[str] = set()  # edited just before an app crashed
    saved: dict[int, tuple] = {}
    recent: dict[int, list[tuple[str, str]]] = {i: [] for i in range(len(w.devices))}
    n = 0
    backups, restores = set(), set()
    for _ in range(rnd.choice((0, 0, 1, 1, 1, 2))):
        at = sorted(rnd.sample(range(steps), 2))
        backups.add(at[0])
        restores.add(at[1])
    crashes = rnd.random() < .3
    # A note that only one device edits must stay exactly as it is there, whatever happens on the way.
    writers: dict[str, set[int]] = {}
    last: dict[str, str] = {}
    alone = rnd.random() < .5
    for step in range(steps):
        w.time += rnd.choice((1, 20, 3000, 60_000))
        i = rnd.randrange(len(w.devices))
        d = w.devices[i]
        tasks = d.live("tasks")
        t = rnd.choice(tasks) if tasks else None
        n += 1
        if crashes and rnd.random() < .1:
            saved[i], recent[i] = copy.deepcopy((d.rows, d.dirty, d.cursor, d.ahead, d.reading)), []
        if i in saved and rnd.random() < .05:
            # The app has been killed before it could save the last edits. Some of them may have been sent.
            d.rows, d.dirty, d.cursor, d.ahead, d.reading = copy.deepcopy(saved[i])
            d.reading = False
            for id, line in recent[i]:
                lines.get(id, set()).discard(line)
                unsure.add(id)
            recent[i] = []
            opened = {k: v for k, v in opened.items() if k[0] != i}
            w.road = [r for r in w.road if r[0] is not d]
            w.log.append(f"{i} CRASH")
            continue
        kind = rnd.choice(("new", "title", "note", "note", "note", "erase", "retype", "next", "move", "delete", "list", "drop", "send", "send", "send", "send"))
        if alone and t and kind in ("note", "erase", "retype") and writers.get(t["id"]) != {i}:
            continue
        if step in backups:
            w.backup()
            w.log.append("--- copy")
        if step in restores and w.copy:
            w.restore()
            w.log.append("--- restore")
        if kind == "new" and len(tasks) < 3:
            id = f"t{n}"
            home = rnd.choice(d.live("lists"))["id"]
            d.add("tasks", id, list_id=home, title=f"new {n}", note="", position=float(-n))
            titles[id] = [(w.time, f"new {n}")]
            edits[id] = w.time
            writers[id] = {i}
            recent[i].append((id, ""))
            w.log.append(f"{i} new {id}")
        elif kind == "title" and t:
            d.edit("tasks", t["id"], title=f"title {n}")
            titles[t["id"]].append((w.time, f"title {n}"))
            edits[t["id"]] = w.time
            recent[i].append((t["id"], ""))
            w.log.append(f"{i} {t['id']} title {n}")
        elif kind == "note" and t and rnd.random() < .15:
            opened[i, t["id"]] = t["note"]  # the user starts typing, and in the meantime the note may change
        elif kind == "note" and t:
            start = opened.pop((i, t["id"]), t["note"])
            d.set_note(t["id"], (start + f"\nline {n}").strip(), start)
            lines.setdefault(t["id"], set()).add(f"line {n}")
            edits[t["id"]] = w.time
            recent[i].append((t["id"], f"line {n}"))
            w.log.append(f"{i} {t['id']} note +{n}: {start!r}")
        elif kind == "erase" and t and t["note"] and (i, t["id"]) not in opened and rnd.random() < .5:
            line = rnd.choice(t["note"].split("\n"))
            d.set_note(t["id"], "\n".join(x for x in t["note"].split("\n") if x != line), t["note"])
            erased.setdefault(t["id"], set()).add(line)
            edits[t["id"]] = w.time
            recent[i].append((t["id"], ""))
            w.log.append(f"{i} {t['id']} note -{line}")
        elif kind == "retype" and t and t["note"] and (i, t["id"]) not in opened:
            old = t["note"].split("\n")[-1]
            d.set_note(t["id"], t["note"] + ".", t["note"])
            erased.setdefault(t["id"], set()).add(old)
            edits[t["id"]] = w.time
            recent[i].append((t["id"], ""))
            w.log.append(f"{i} {t['id']} note {old} -> {old}.")
        elif kind == "next" and t and rnd.random() < .3 and not t.get("is_completed") and len(t["id"]) < 6:
            after = t["id"] + "+"
            if after not in d.rows["tasks"]:
                titles.setdefault(after, []).append((w.time, t["title"]))
                edits[after] = w.time
                lines[after] = lines.get(after, set()) | set(t["note"].split("\n")) - {""}
                erased.setdefault(after, set()).update(erased.get(t["id"], ()))
                writers.setdefault(after, set()).add(i)
            d.next(t["id"], after, is_completed=False)
            d.edit("tasks", t["id"], is_completed=True)
            edits[t["id"]] = w.time
            recent[i] += [(t["id"], ""), (after, ""), *((after, line) for line in t["note"].split("\n"))]
            w.log.append(f"{i} next {t['id']}: {t['note']!r}")
        elif kind == "move" and t:
            d.edit("tasks", t["id"], position=t["position"] - rnd.random())
        elif kind == "delete" and t and rnd.random() < .3:
            d.edit("tasks", t["id"], deleted=True)
            deleted[t["id"]] = w.time
            recent[i].append((t["id"], ""))
            w.log.append(f"{i} delete {t['id']}")
        elif kind == "list" and len(d.live("lists")) < 3:
            d.add("lists", f"l{n}", name=f"list {n}", position=float(n))
            w.log.append(f"{i} new list l{n}")
        elif kind == "drop" and len(d.live("lists")) > 1 and rnd.random() < .5:
            gone = rnd.choice([x["id"] for x in d.live("lists") if not x.get("is_default")])
            for r in d.live("tasks"):
                if r["list_id"] == gone:
                    d.edit("tasks", r["id"], deleted=True)
                    deleted[r["id"]] = w.time
                    recent[i].append((r["id"], ""))
            d.edit("lists", gone, deleted=True)
            w.log.append(f"{i} delete list {gone}")
        elif kind == "send":
            w.road.append((d, *w.send(d)))
        for r in d.live("tasks"):
            if writers.get(r["id"]) == {i}:
                last[r["id"]] = r["note"]
            elif kind in ("note", "erase", "retype") and t and r["id"] == t["id"]:
                writers[r["id"]].add(i)
        # Something of what is on its way arrives, not always in order.
        while w.road and rnd.random() < .6:
            sender, request, items = w.road.pop(rnd.randrange(len(w.road)))
            fate = rnd.random()
            if fate < .2:
                w.log.append(f"{w.devices.index(sender)} request lost {[(i, r.get('note')) for (_, i), r in request['sent'].items()]}")
                continue
            reply = w.serve(request, items)
            if fate < .3:
                reply = w.serve(request, items)
            w.note(sender, request, reply, "answer lost" if fate > .8 else "synced")
            if fate <= .8:
                sender.take(request, reply)
    for _ in range(3):
        for d in w.devices:
            w.sync(d)
    final = {r["id"]: r for r in w.devices[0].live("tasks")}
    story = "\n".join(w.log)
    for d in w.devices:
        assert d.rows["tasks"].keys() == w.devices[0].rows["tasks"].keys(), story
        assert d.live("tasks") == w.devices[0].live("tasks"), story
        assert not any("base" in r for r in d.live("tasks")), story
    lists = {x["id"] for x in w.devices[0].live("lists")}
    for id, r in final.items():
        assert r["list_id"] in lists, f"seed {seed}: {id} is in a list that is gone\n{story}"
        assert r["title"], story
    for id, expected in lines.items():
        if id not in deleted and (id in final or id not in unsure):
            lost = expected - erased.get(id, set()) - set(final[id]["note"].split("\n"))
            assert not lost, f"seed {seed}: {lost} not in the note of {id}: {final[id]['note']!r}\n{story}"
    for id, r in final.items():
        if len(writers[id]) == 1 and id not in unsure and id not in deleted:
            assert r["note"] == last[id], f"seed {seed}: the note of {id} is {r['note']!r}, not {last[id]!r}\n{story}"
    for id, writes in titles.items():
        if id in unsure:
            continue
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


