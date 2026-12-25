"""Writes tests/histories.json: what one device did and got from the server, with the rows that it must have after that.

The apps replay these histories, so their rules cannot differ from the ones tried out in test_model.py. Run it again after
a change of the rules:  python tests/make_histories.py
"""

import copy
import json
import sys
from pathlib import Path

from _pytest.monkeypatch import MonkeyPatch

sys.path.insert(0, str(Path(__file__).parents[1]))

import test_model  # noqa: E402
from test_model import World, wire  # noqa: E402
from runleo import Device  # noqa: E402

FILE = Path(__file__).parents[2] / "tests/histories.json"


class Recorder(Device):
    def __init__(self, clock):
        super().__init__(clock)
        self.steps: list[dict] = []
        self.known: dict = {}
        self.inside = False

    def record(self, **step) -> None:
        if not self.inside:
            self.steps.append(copy.deepcopy({"at": self.now()} | step))

    def outcome(self) -> dict:
        """The rows that have changed since the last time."""
        now = {t: {i: r for i, r in rows.items() if self.known.get((t, i)) != r} for t, rows in self.rows.items() if rows}
        self.known = copy.deepcopy({(t, i): r for t, rows in self.rows.items() for i, r in rows.items()})
        return {"rows": {t: rows for t, rows in now.items() if rows}, "pending": self.pending()}

    def add(self, table, id, **fields):
        self.record(add=[table, id], fields=fields)
        super().add(table, id, **fields)

    def edit(self, table, id, **fields):
        self.record(edit=[table, id], fields=fields)
        super().edit(table, id, **fields)

    def set_note(self, id, text, start):
        self.record(note=id, text=text, start=start)
        if self.rows["tasks"][id]["note"] not in (start, text):
            self.steps[-1]["about"] = "the note has changed while the user was typing"
        super().set_note(id, text, start)

    def next(self, *_, **__):
        pass  # the real rule needs a calendar

    def request(self):
        r = super().request()
        r["number"] = len(self.steps)
        self.record(send={"cursor": r["cursor"], "items": [[t, max(x.get("rev", 0), 0), wire(x)] for (t, _), x in r["sent"].items()]})
        return r

    def take(self, request, reply):
        if request["cursor"] != self.cursor:
            return
        super().take(request, reply)
        self.record(take=request["number"], reply={k: reply[k] for k in ("cursor", "more", "reset", "now", "copy", "items")} | {
            "accepted": [[t, i, rev] for (t, i), rev in reply["accepted"].items()]}, **self.outcome())

    def settle(self):
        super().settle()
        self.record(settle=True, **self.outcome())


def features(steps: list[dict]) -> set[str]:
    """What the history is good for."""
    found = set()
    for s in steps:
        if "about" in s:
            found.add(s["about"])
        reply = s.get("reply", {})
        for name in ("reset", "more", "accepted", "copy"):
            if reply.get(name):
                found.add(name)
        rows = [r for t in s.get("rows", {}).values() for r in t.values()]
        for name, yes in {"rescued": s.get("settle") and "tasks" in s["rows"], "joined": any(len(r.get("was", [])) > 2 and "base" in r for r in rows),
                          "came back": any("deleted" in r.get("stamps", {}) and not r["deleted"] and r["stamps"]["deleted"] > 1_800_000_100_000 for r in rows),
                          "compared": any(r.get("rev", 0) < 0 for r in rows), "several stamps": any(len(r.get("stamps", {})) > 3 for r in rows)}.items():
            if yes:
                found.add(name)
        if reply.get("accepted") and s["pending"]:
            found.add("edited on the way")
    return found


def main() -> None:
    histories, seen = [], dict[str, int]()
    begin = World.__init__
    for seed in range(1, 1500):
        patch = MonkeyPatch()
        patch.setattr(test_model, "Device", Recorder)
        worlds = []
        patch.setattr(World, "__init__", lambda w, *a: (begin(w, *a), worlds.append(w))[0])
        try:
            test_model.run(seed, patch, 70)
        except (AssertionError, KeyError):
            pass  # it expects the next tasks that are left out here
        finally:
            patch.undo()
        if any("CRASH" in line for line in worlds[0].log):
            continue
        for d in worlds[0].devices:
            has = features(d.steps)
            if any(seen.get(f, 0) < 3 for f in has):
                histories.append({"seed": seed, "steps": d.steps})
                for f in has:
                    seen[f] = seen.get(f, 0) + 1
    text = json.dumps(histories, ensure_ascii=False, separators=(",", ":")).replace('},{"at"', '},\n{"at"')
    FILE.write_text(text + "\n", encoding="utf-8")
    print(f"{len(histories)} histories, {len(text) // 1024} KB", seen)


if __name__ == "__main__":
    main()
