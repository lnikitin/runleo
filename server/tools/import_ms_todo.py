#!/usr/bin/env python3
"""Moves lists and tasks from Microsoft To Do to RunLeo. Needs Python 3.10+ and `pip install cryptography`.

Run it on your own computer, not on the server: it asks for your recovery code and encrypts the tasks before sending them.

Safe to run again: no duplicates are created and later edits in RunLeo are kept.
The Microsoft API does not expose list groups, My Day or list themes; attachments are not moved.
"""

from __future__ import annotations

import argparse
import getpass
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from runleo import App, connect, merge_rows, read_code, recovery_code, wire

GRAPH = "https://graph.microsoft.com/v1.0/me/todo/lists"
LOGIN = "https://login.microsoftonline.com/common/oauth2/v2.0"
NS = uuid.UUID("6f1c1d0e-4a57-4c55-9d5b-0f6f3f0f2a11")
DAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]


class HttpError(Exception):
    def __init__(self, code: int, body: str):
        super().__init__(f"HTTP {code}: {body[:300]}")
        self.code, self.body = code, body


def http(url: str, *, token: str = "", body=None, form=None) -> dict:
    data, headers = None, {"Accept": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if body is not None:
        data, headers["Content-Type"] = json.dumps(body).encode(), "application/json"
    if form is not None:
        data = urllib.parse.urlencode(form).encode()
    for attempt in range(6):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data, headers), timeout=60) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code in (429, 503, 504) and attempt < 5:
                wait = e.headers.get("Retry-After", "")
                time.sleep(int(wait) if wait.isdigit() else 2**attempt)
                continue
            raise HttpError(e.code, e.read().decode(errors="replace")) from None
    raise AssertionError


def device_login(client_id: str) -> str:
    dc = http(f"{LOGIN}/devicecode", form={"client_id": client_id, "scope": "Tasks.Read"})
    print(dc["message"])
    deadline, interval = time.time() + int(dc["expires_in"]), int(dc.get("interval", 5))
    while time.time() < deadline:
        time.sleep(interval)
        try:
            return http(f"{LOGIN}/token", form={
                "client_id": client_id, "device_code": dc["device_code"],
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            })["access_token"]
        except HttpError as e:
            error = json.loads(e.body).get("error")
            if error == "slow_down":
                interval += 5
            elif error != "authorization_pending":
                raise
    sys.exit("Sign-in timed out")


def pages(url: str, token: str) -> list[dict]:
    items: list[dict] = []
    while url:
        data = http(url, token=token)
        items += data["value"]
        url = data.get("@odata.nextLink", "")
    return items


def download(token: str) -> list[dict]:
    lists = pages(GRAPH, token)
    for i, lst in enumerate(lists, 1):
        base = f"{GRAPH}/{urllib.parse.quote(lst['id'], safe='')}/tasks"
        try:
            lst["tasks"] = pages(f"{base}?$expand=checklistItems", token)
        except HttpError as e:
            if e.code != 400:
                raise
            lst["tasks"] = pages(base, token)
            for t in lst["tasks"]:
                t["checklistItems"] = pages(f"{base}/{urllib.parse.quote(t['id'], safe='')}/checklistItems", token)
        print(f"[{i}/{len(lists)}] {lst['displayName']}: {len(lst['tasks'])}")
    return lists


def to_dt(value: str, tz: str = "UTC") -> datetime:
    head, _, frac = value.rstrip("Z").partition(".")
    try:
        zone = ZoneInfo(tz) if tz != "UTC" else timezone.utc
    except Exception:
        zone = timezone.utc
    return datetime.fromisoformat(f"{head}.{(frac + '000000')[:6]}").replace(tzinfo=zone)


def ms(dt: datetime) -> int:
    return int(dt.timestamp() * 1000)


def to_date(v: dict | None, local: ZoneInfo | None) -> str | None:
    if not v:
        return None
    dt = to_dt(v["dateTime"], v.get("timeZone") or "UTC")
    # The date is stored either as midnight or as local midnight converted to UTC.
    return (dt if (dt.hour, dt.minute) == (0, 0) else dt.astimezone(local)).date().isoformat()


def to_recurrence(v: dict | None) -> tuple[str | None, bool]:
    """Recurrence rule and whether it could only be converted approximately."""
    if not v:
        return None, False
    p = v["pattern"]
    freq = {"daily": "daily", "weekly": "weekly", "absoluteMonthly": "monthly", "relativeMonthly": "monthly",
            "absoluteYearly": "yearly", "relativeYearly": "yearly"}.get(p["type"])
    if not freq:
        return None, True
    rule: dict = {"freq": freq, "interval": max(1, int(p.get("interval") or 1))}
    if freq == "weekly":
        rule["days"] = sorted(DAYS.index(d.lower()) + 1 for d in p.get("daysOfWeek") or [])
    if p["type"] == "absoluteMonthly" and p.get("dayOfMonth"):
        rule["day"] = p["dayOfMonth"]
    lossy = p["type"].startswith("relative") or (v.get("range") or {}).get("type", "noEnd") != "noEnd"
    return json.dumps(rule), lossy


def convert(lists: list[dict], default_list_id: str, local: ZoneInfo | None) -> tuple[dict, list[str]]:
    out: dict[str, list] = {"lists": [], "tasks": [], "steps": []}
    warnings: list[str] = []
    now = ms(datetime.now(timezone.utc))
    for li, lst in enumerate(lists):
        if lst.get("wellknownListName") == "defaultList":
            list_id = default_list_id
        else:
            list_id = str(uuid.uuid5(NS, lst["id"]))
            # updated_at = 1 so that a repeated import does not undo a rename made in RunLeo.
            out["lists"].append({"id": list_id, "name": lst["displayName"], "position": li + 1.0,
                                 "show_completed": True, "created_at": now, "updated_at": 1})
        # To Do puts new tasks at the top.
        for ti, t in enumerate(sorted(lst["tasks"], key=lambda t: t["createdDateTime"], reverse=True)):
            task_id, done = str(uuid.uuid5(NS, t["id"])), t["status"] == "completed"
            changed, created = ms(to_dt(t["lastModifiedDateTime"])), ms(to_dt(t["createdDateTime"]))
            body, reminder, finished = t.get("body") or {}, t.get("reminderDateTime"), t.get("completedDateTime")
            rule, lossy = to_recurrence(t.get("recurrence"))
            if lossy:
                warnings.append(f"'{t['title']}': recurrence converted approximately, please check it")
            if t.get("hasAttachments"):
                warnings.append(f"'{t['title']}': has attachments, which were not moved")
            out["tasks"].append({
                "id": task_id, "list_id": list_id, "title": t["title"], "note": (body.get("content") or "").strip(),
                "is_completed": done, "is_important": t["importance"] == "high",
                "completed_at": ms(to_dt(finished["dateTime"], finished.get("timeZone") or "UTC"))
                if done and finished else (changed if done else None),
                "due_date": to_date(t.get("dueDateTime"), local),
                "reminder_at": ms(to_dt(reminder["dateTime"], reminder.get("timeZone") or "UTC"))
                if reminder and t.get("isReminderOn") else None,
                "recurrence": rule, "position": float(ti), "created_at": created, "updated_at": changed,
            })
            for si, s in enumerate(t.get("checklistItems") or []):
                out["steps"].append({
                    "id": str(uuid.uuid5(NS, t["id"] + "/" + s["id"])), "task_id": task_id, "title": s["displayName"],
                    "is_completed": bool(s.get("isChecked")), "position": float(si), "created_at": created,
                    "updated_at": changed,
                })
    return out, warnings


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    src = p.add_mutually_exclusive_group(required=True)
    src.add_argument("--token", action="store_true", help="ask for a token copied from Graph Explorer")
    src.add_argument("--client-id", help="ID of your own Microsoft Entra app (device code sign-in)")
    src.add_argument("--from-backup", metavar="FILE", help="load from a backup saved earlier")
    p.add_argument("--backup", default="ms-todo-backup.json", help="where to save the backup of your To Do data")
    p.add_argument("--server", help="RunLeo address; without it only the backup is saved")
    p.add_argument("--user", help="RunLeo username")
    p.add_argument("--timezone", help="time zone, e.g. Asia/Manila (default: the computer's time zone)")
    a = p.parse_args()

    if a.from_backup:
        with open(a.from_backup, encoding="utf-8") as f:
            lists = json.load(f)
    else:
        lists = download(getpass.getpass("Microsoft token: ").strip() if a.token else device_login(a.client_id))
        with open(a.backup, "w", encoding="utf-8") as f:
            json.dump(lists, f, ensure_ascii=False, indent=1)
        print(f"Backup saved: {a.backup}")
    if not a.server:
        return

    api = a.server.rstrip("/") + "/api"
    token = http(f"{api}/login", body={
        "username": a.user or input("RunLeo username: "), "password": getpass.getpass("RunLeo password: "),
        "device_name": "Import from To Do"})["token"]
    post = lambda path, body: http(f"{api}/{path}", token=token, body=body)
    secret = None
    if post("key", {})["check"]:
        secret = read_code(input("Recovery code (RunLeo shows it in Settings): "))
        if secret is None:
            sys.exit("There is a mistake in the code")
    app = connect(lambda: ms(datetime.now(timezone.utc)), post, secret)
    if app is None:
        sys.exit("This is the recovery code of another account")
    if secret is None:
        print(f"Your recovery code: {recovery_code(app.keys.secret)}\nWrite it down: without it nobody can read your tasks, not even you.")
    app.sync()
    data, warnings = convert(lists, app.home()["id"], ZoneInfo(a.timezone) if a.timezone else None)
    save(app, data)
    post("logout", {})
    print(f"Moved: {len(data['lists']) + 1} lists, {len(data['tasks'])} tasks, {len(data['steps'])} steps")
    for w in warnings:
        print(" -", w)


def save(app: App, data: dict[str, list[dict]]) -> None:
    """Adds the tasks to those in RunLeo. If a task is there already, the later value of each field stays."""
    for table, rows in data.items():
        for row in rows:
            row = {"deleted": False} | row
            old = app.rows[table].get(row["id"])
            new = merge_rows(row, old, linear=False, copied=True) if old else row
            if old is None or wire(new) != wire(old):
                app.rows[table][row["id"]] = new
                app.dirty[table].add(row["id"])
    app.sync()


if __name__ == "__main__":
    try:
        main()
    except HttpError as e:
        sys.exit(f"Error: {e}")
