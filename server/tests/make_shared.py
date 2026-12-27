"""Writes tests/shared.json: what devices did with shared lists, every request that they sent, and the rows that they had after that.

The apps replay it: they have to send the same requests, get the same answers, and end up with the same rows. The histories
come from the tests in test_spaces.py. Run it again after a change of the rules:

    python tests/make_shared.py
"""

import copy
import inspect
import json
import random
import tempfile
from pathlib import Path
from unittest import mock

from service import Service  # isort: skip (finds the tools)
import asterleo
import test_spaces
from asterleo import Refused, new_pair, new_secret, wire

FILE = Path(__file__).parents[2] / "tests/shared.json"
SCENES = ("a_list_for_several_people", "somebody_is_removed", "leaving_and_stopping", "moving_tasks", "edits_from_before_the_sharing_follow", "repeating_tasks_keep_the_reminders_of_everybody",
          "open_devices_hear_of_shared_lists", "a_damaged_card", "the_server_is_restored", "assigning_tasks", "leaving_is_final", "files_go_along")
DEEDS = ("add", "new_task", "new_step", "change", "note", "finish", "share", "join", "remove", "leave", "sync")
rnd = random.Random(7)
sealed: dict[str, list] = {}
time = [1_800_000_000_000]


def seal(keys, table, row, nonce=None, real=asterleo.Keys.seal):
    data = real(keys, table, row, nonce or rnd.randbytes(12))
    sealed[data] = [table, wire(row)]
    return data


class Recorder(asterleo.App):
    def __init__(self, clock, keys, post):
        self.record, self.known, self.http, self.busy = [], {}, [], False
        super().__init__(clock, keys, lambda *a: self.watch(post, *a))

    def watch(self, post, path, body, word=None):
        x = {"path": path}
        self.http.append(x)
        if body is not None:
            x["body"] = {k: v for k, v in body.items() if k not in ("items", "envelopes")}
            x["body"] |= {"items": sorted(([sealed[i["data"]][0], i["rev"], sealed[i["data"]][1]] + ([i["files"]] if "files" in i else []) for i in body["items"]), key=lambda i: (i[0], i[2]["id"]))} if "items" in body else {}
            x["body"] |= {"envelopes": sorted(body["envelopes"])} if "envelopes" in body else {}
        if word:
            x["word"] = word
        try:
            reply = post(path, body, word) if word else post(path, body)
        except Refused as e:
            x["status"] = e.status
            raise
        except ConnectionError:
            x["status"] = 0
            raise
        x["reply"] = reply
        return reply

    def rows_now(self):
        stores = {"": self} | self.shared
        return {(s, t, i): r for s, store in stores.items() for t, rows in store.rows.items() for i, r in rows.items()}

    def do(self, name, real, args):
        if self.busy:
            return real(self, **args)
        if name in ("share", "remove"):
            args["secret"] = args.get("secret") or new_secret()
        if name in ("share", "join"):
            args |= {"member": args.get("member") or rnd.randbytes(16).hex(), "pair": args.get("pair") or new_pair()}
        self.busy, self.http = True, []
        step = {"at": self.now(), "do": name, "with": {k: v.hex() if isinstance(v, bytes) else copy.deepcopy(v) for k, v in args.items() if v is not None or k.startswith(asterleo.FILE)}}
        try:
            return real(self, **args)
        except Exception:
            step["fails"] = True
            raise
        finally:
            self.busy = False
            now = self.rows_now()
            changed: dict = {}
            for (s, t, i), r in now.items():
                if self.known.get((s, t, i)) != r:
                    changed.setdefault(s, {}).setdefault(t, {})[i] = r
            stores = [""] + list(self.shared)
            step |= {"http": self.http, "stores": stores[1:], "rows": copy.deepcopy(changed), "pending": sum(x.pending() for x in (self, *self.shared.values())),
                     "locked": [k for k, x in self.shared.items() if x.locked]}
            self.known, self.http = copy.deepcopy(now), []
            self.record.append({k: v for k, v in step.items() if v not in ([], {}) or k == "stores"})


def deed(name):
    real = getattr(asterleo.App, name)
    about = inspect.signature(real)

    def call(self, *a, **k):
        args = dict(about.bind(self, *a, **k).arguments)
        args.pop("self")
        more = next((p.name for p in about.parameters.values() if p.kind is p.VAR_KEYWORD), None)
        if more:
            args |= args.pop(more, {})
        who = args.pop("who", ())
        if name == "remove":
            return self.do(name, lambda s, id, who, secret: real(s, id, *who, secret=secret), args | {"who": list(who)})
        return self.do(name, real, args)
    return call


class Person(test_spaces.Person):
    devices: list[Recorder] = []

    def __init__(self, c, name, clock=lambda: time[0]):
        super().__init__(c, name, clock)
        self.server_time = clock

    def device(self):
        time[0] += 1000
        app = super().device()
        Person.devices.append(app)
        app.secret = self.secret
        return app


def features(steps) -> set[str]:
    found = {s["do"] for s in steps} | {f"{s['do']} fails" for s in steps if s.get("fails")} | {"locked" for s in steps if "locked" in s}
    for s in steps:
        for x in s.get("http", ()):
            found.add(f"{x['path'].split('/')[-1] if x['path'].count('/') != 1 else 'info'} {x.get('status', 200)}")
            if x.get("reply") and x["reply"].get("envelope"):
                found.add("envelope")
        if any(len(i) > 3 for x in s.get("http", ()) for i in x.get("body", {}).get("items", ())):
            found.add("files")
        if any("moved" in r for r in s.get("rows", {}).get("", {}).get("tasks", {}).values()):
            found.add("moved")
        if any(r.get("deleted") for r in s.get("rows", {}).get("", {}).get("own", {}).values()):
            found.add("own row deleted")
    return found


def play(what) -> list[dict]:
    Person.devices = []
    with tempfile.TemporaryDirectory() as folder:
        service = Service(Path(folder)).start()
        try:
            what(service)
        finally:
            service.stop(hard=True)
    known = sorted({s["with"]["secret"] for d in Person.devices for s in d.record if "secret" in s.get("with", {})})
    return [{"secret": d.secret.hex(), "known": known, "steps": d.record, "tasks": d.tasks(), "lists": d.lists(), "todo": d.steps()} for d in Person.devices if not hasattr(d, "unfit")]


def main() -> None:
    out, seen = [], dict[str, int]()

    def tick(self, name, real, args, do=Recorder.do):
        time[0] += 0 if self.busy else 1000
        return do(self, name, real, args)

    with mock.patch.object(asterleo, "App", Recorder), mock.patch.object(asterleo.Keys, "seal", seal), mock.patch.object(test_spaces, "Person", Person):
        for name in DEEDS:
            setattr(Recorder, name, deed(name))
        for scene in SCENES:
            with mock.patch.object(Recorder, "do", tick):
                for d in play(getattr(test_spaces, f"test_{scene}")):
                    out.append({"name": scene} | d)
                    for f in features(d["steps"]):
                        seen[f] = seen.get(f, 0) + 1
        for seed in range(1, 200):
            for d in play(lambda c: test_spaces.run(c, seed, 60)):
                has = features(d["steps"])
                if any(seen.get(f, 0) < 2 for f in has):
                    out.append({"name": f"seed {seed}"} | d)
                    for f in has:
                        seen[f] = seen.get(f, 0) + 1
    text = json.dumps(out, ensure_ascii=False, separators=(",", ":")).replace('},{"at"', '},\n{"at"')
    FILE.write_text(text + "\n", encoding="utf-8")
    print(f"{len(out)} devices, {len(text) // 1024} KB", dict(sorted(seen.items())))


if __name__ == "__main__":
    main()
