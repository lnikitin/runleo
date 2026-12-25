"""The rules of the apps in Python: what a device does with its rows. Used to try out the sync on thousands of histories.

The same rules are in ios/Core and in android/app/src/main/kotlin/…/core.
"""

from __future__ import annotations

from typing import Any

Row = dict[str, Any]
SERVICE = {"id", "updated_at", "stamps", "base"}
SILENT = SERVICE | {"deleted", "position", "created_at"}
TEXTS = ("title", "name", "note")


def stamp(r: Row, field: str) -> int:
    return r.get("stamps", {}).get(field, r.get("updated_at", 0))


def edited(r: Row, fields: Row, time: int, more: Row | None = None) -> Row:
    new = {k: v for k, v in fields.items() if k not in SERVICE}
    older = {f: stamp(r, f) for f in r if f not in SERVICE and f not in new}
    out = {k: v for k, v in r.items() if k != "stamps"} | new | {"updated_at": time} | (more or {})
    return out | ({"stamps": older} if older else {})


def merge_rows(local: Row, remote: Row) -> Row | None:
    """Unsent local edits on top of the version of the server. None if nothing has to be sent."""
    if local.get("base") == {"lost": True} and local["note"] == remote["note"]:
        # Now it is known what both have in common.
        local = {k: v for k, v in local.items() if k != "base"}
        if stamp(local, "note") > stamp(remote, "note"):
            local["base"] = {"note": remote["note"], "at": stamp(remote, "note")}
    fields = (local.keys() | remote.keys()) - SERVICE
    mine = {f for f in fields if f in local and (
        stamp(local, f) > stamp(remote, f)
        or stamp(local, f) == stamp(remote, f) and remote.get(f) == "" and local[f] != ""
        or f == "note" and "base" in local)}
    if not mine:
        return None
    values = {f: (local if f in mine else remote).get(f) for f in fields}
    stamps = {f: stamp(local if f in mine else remote, f) for f in fields}
    changed = max((s for f, s in stamps.items() if f not in SILENT), default=0)
    if values.get("deleted") and changed > stamps["deleted"]:
        values["deleted"], stamps["deleted"] = False, changed
    if not values["deleted"]:
        # The texts of deleted rows do not stay on the server: a row that comes back takes them from the other version.
        for gone, there in ((remote, local), (local, remote)):
            for f in TEXTS:
                if gone.get("deleted") and not gone.get(f) and not values.get(f) and there.get(f):
                    values[f] = there[f]
                    stamps[f] += stamps[f] > stamp(there, f)
    updated = max(stamps.values())
    older = {f: s for f, s in stamps.items() if s != updated}
    out = values | {"id": remote["id"], "updated_at": updated}
    if older:
        out["stamps"] = older
    if "base" in local:
        out["base"] = local["base"]
    return out


class Device:
    def __init__(self, clock):
        self.now = clock
        self.rows: dict[str, dict[str, Row]] = {t: {} for t in ("lists", "tasks")}
        self.dirty: dict[str, set[str]] = {t: set() for t in self.rows}
        self.cursor = ""
        self.ahead = 0
        self.reading = False

    # Editing

    def write(self, table: str, id: str, fields: Row, more: Row | None = None) -> None:
        old = self.rows[table].get(id, {})
        time = max(self.now() + self.ahead, old.get("updated_at", 0) + 1)
        self.rows[table][id] = edited(old, fields, time, more) | {"id": id}
        self.dirty[table].add(id)

    def tasks(self) -> list[Row]:
        return sorted((r for r in self.rows["tasks"].values() if not r.get("deleted")), key=lambda r: (r["position"], r["id"]))

    def add(self, id: str, **fields) -> None:
        """[base] is there from the beginning: the first answer of the server may get lost."""
        self.write("tasks", id, fields, {"base": {"note": ""}})

    def edit(self, id: str, **fields) -> None:
        self.write("tasks", id, fields)

    def set_note(self, id: str, text: str, start: str) -> None:
        old = self.rows["tasks"][id]
        if old["note"] != text:
            base = {"note": start, "at": stamp(old, "note")} | ({"server": old["note"]} if old["note"] != start else {})
            self.write("tasks", id, {"note": text}, None if "base" in old else {"base": base})

    def next(self, id: str) -> None:
        """A repeating task has been finished: the next one has the same id on every device."""
        old = self.rows["tasks"][id]
        self.edit(id, is_completed=True)
        if id + "+" not in self.rows["tasks"]:
            self.write("tasks", id + "+", old | {"is_completed": False}, {"base": {"own": True}})

    # Sync

    def request(self) -> Row:
        if not self.cursor:
            self.reading = True
        sent = {t: [self.rows[t][i] for i in sorted(self.dirty[t])] for t in self.rows} if not self.reading else {}
        return {"cursor": self.cursor, "changes": sent}

    def compare_all(self) -> None:
        for t, rows in self.rows.items():
            self.dirty[t] |= rows.keys()

    def take(self, request: Row, reply: Row) -> None:
        if request["cursor"] != self.cursor:
            return  # another process has synced in the meantime
        if reply["reset"]:
            self.compare_all()
            for id, r in self.rows["tasks"].items():
                self.rows["tasks"][id] = r | {"base": r.get("base", {}) | {"lost": True}}
        for t, rows in self.rows.items():
            asked = {r["id"]: r for r in request["changes"].get(t, [])}
            for remote in reply["changes"][t]:
                id = remote["id"]
                local, before = rows.get(id), asked.get(id)
                merged = None
                if local and id in self.dirty[t] and not (before and before["updated_at"] == local["updated_at"]):
                    merged = merge_rows(local, remote)
                if merged is None:
                    self.dirty[t].discard(id)
                    rows[id] = remote
                    continue
                latest = {"server": remote["note"], "at": stamp(remote, "note")}
                if before and "base" in before and "base" in merged:
                    merged["base"] = {"note": before["note"]} | latest
                elif "note" in merged.get("base", {}) and not merged["base"].get("lost"):
                    merged["base"] = merged["base"] | latest
                rows[id] = merged
        self.cursor = reply["cursor"]
        self.reading = reply["more"] and (self.reading or reply["reset"])
        # A second of difference is the road, not the clock.
        ahead = reply["now"] - self.now()
        ahead = ahead if abs(ahead) > 1000 else 0
        if int(ahead / 1000) != int(self.ahead / 1000):
            self.ahead = ahead

    def pending(self) -> int:
        return sum(len(d) for d in self.dirty.values())
