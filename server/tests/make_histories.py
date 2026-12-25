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
from model import Device  # noqa: E402

FILE = Path(__file__).parents[2] / "tests/histories.json"
START = 1_800_000_000_000
# Fields that say nothing here make the file only longer.
DULL = {"completed_at", "is_important", "is_completed", "my_day", "due_date", "reminder_at", "recurrence", "emoji", "color", "sort_by",
        "group_id", "show_completed", "created_at"}


def short(row: dict) -> dict:
    row = {k: v for k, v in row.items() if k not in DULL}
    if "stamps" in row:
        row["stamps"] = {k: v for k, v in row["stamps"].items() if k not in DULL}
        if not row["stamps"]:
            del row["stamps"]
    return row


class Recorder(Device):
    def __init__(self, clock):
        super().__init__(clock)
        self.steps: list[dict] = []
        self.quiet = False

    def record(self, **step) -> None:
        if not self.quiet:
            self.steps.append(copy.deepcopy({"at": self.now()} | step))

    def add(self, id, **fields):
        self.record(add=id, fields=fields)
        super().add(id, **fields)

    def edit(self, id, **fields):
        self.record(edit=id, fields=fields)
        super().edit(id, **fields)

    def set_note(self, id, text, start):
        old = self.rows["tasks"][id]
        self.record(note=id, text=text, start=start)
        if old["note"] not in (start, text) and "base" not in old:
            self.steps[-1]["about"] = "the note has changed while the user was typing"
        super().set_note(id, text, start)

    def next(self, id):
        pass  # the real rule needs a calendar

    def request(self):
        r = super().request()
        r["number"] = len(self.steps)
        self.record(send={k: r[k] for k in ("cursor", "changes")})
        return r

    def take(self, request, reply):
        if request["cursor"] != self.cursor:
            return
        reply = reply | {"changes": {t: [short(r) for r in reply["changes"][t]] for t in self.rows}}
        reply.pop("rejected")
        super().take(request, reply)
        self.record(take=request["number"], reply=reply, rows={r["id"]: r for r in self.rows["tasks"].values()}, pending=self.pending())
        for r in request["changes"].get("tasks", []):
            now = self.rows["tasks"][r["id"]].get("base", {})
            if "base" not in r and "server" in now and now["note"] != r["note"]:
                self.steps[-1]["about"] = "the note was edited after the row had been sent because of another field"


def features(steps: list[dict]) -> set[str]:
    """What the history is good for."""
    found = set()
    for s in steps:
        if "about" in s:
            found.add(s["about"])
        for r in s.get("rows", {}).values():
            base = r.get("base", {})
            for name, yes in {"unsent note": base, "newer text on the server": "server" in base and "lost" not in base, "lost": "lost" in base and r["note"],
                              "lost with a base": "lost" in base and "note" in base, "lost with both": len(base) == 3, "several stamps": len(r.get("stamps", {})) > 2,
                              "known again": base.keys() == {"note", "at"} and base["note"] == r["note"] and r["note"]}.items():
                if yes:
                    found.add(name)
        if s.get("reply", {}).get("reset"):
            found.add("reset")
        if s.get("reply", {}).get("more"):
            found.add("pages")
    return found


def main() -> None:
    histories, seen = [], dict[str, int]()
    begin = test_model.World.__init__
    for seed in range(1, 3000):
        patch = MonkeyPatch()
        patch.setattr(test_model, "Device", Recorder)
        worlds = []
        patch.setattr(test_model.World, "__init__", lambda w, *a: (begin(w, *a), worlds.append(w))[0])
        try:
            test_model.run(seed, patch, 80)
        except (AssertionError, KeyError):
            pass  # it expects the next tasks that are left out here
        finally:
            patch.undo()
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
