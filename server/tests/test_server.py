import json
import sys
import time
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

sys.path[:0] = [str(Path(__file__).parents[1]), str(Path(__file__).parents[1] / "tools")]
import import_ms_todo as imp  # noqa: E402
from app import auth, db, main  # noqa: E402

NOW = int(time.time() * 1000)


@pytest.fixture
def client(tmp_path, monkeypatch):
    db.set_db_path(tmp_path / "t.db")
    monkeypatch.setenv("RUNLEO_USER", "lev")
    monkeypatch.setenv("RUNLEO_PASSWORD", "correct horse")
    main.throttle = auth.LoginThrottle()
    with TestClient(main.app) as c:
        yield c


def login(c, user="lev", password="correct horse"):
    r = c.post("/api/login", json={"username": user, "password": password})
    assert r.status_code == 200, r.text
    return {"Authorization": "Bearer " + r.json()["token"]}


def sync(c, h, since=0, **changes):
    r = c.post("/api/sync", headers=h, json={"since": since, "changes": changes})
    assert r.status_code == 200, r.text
    return r.json()


def task(id="t1", at=NOW, **kw):
    return {"id": id, "list_id": "l", "title": "Задача", "updated_at": at, **kw}


def test_auth(client):
    assert client.post("/api/sync", json={"since": 0}).status_code == 401
    h = login(client)
    assert client.post("/api/logout", headers=h).status_code == 200
    assert client.post("/api/sync", headers=h, json={"since": 0}).status_code == 401
    for _ in range(10):
        assert client.post("/api/login", json={"username": "lev", "password": "x"}).status_code == 401
    assert client.post("/api/login", json={"username": "lev", "password": "x"}).status_code == 429


def test_two_devices(client):
    a, b = login(client), login(client)
    first = sync(client, a)
    assert [x["name"] for x in first["changes"]["lists"]] == ["Задачи"]
    sync(client, a, first["rev"], tasks=[task(note="заметка", is_important=True)])
    got = sync(client, b, first["rev"])
    assert got["changes"]["tasks"][0]["note"] == "заметка" and got["changes"]["tasks"][0]["is_important"] is True
    assert sync(client, b, got["rev"])["changes"]["tasks"] == []
    sync(client, b, got["rev"], tasks=[task(at=NOW + 5, deleted=True)])
    assert sync(client, a, got["rev"])["changes"]["tasks"][0]["deleted"] is True


def test_last_write_wins_and_loser_gets_winner(client):
    h = login(client)
    rev = sync(client, h, tasks=[task(at=NOW, title="новая")])["rev"]
    r = sync(client, h, rev, tasks=[task(at=NOW - 100, title="старая")])
    assert r["changes"]["tasks"][0]["title"] == "новая"


def test_future_clock_is_clamped(client):
    h = login(client)
    r = sync(client, h, tasks=[task(at=NOW + 10**10)])
    assert r["changes"]["tasks"][0]["updated_at"] < NOW + 10**6


def test_default_list_survives(client):
    h = login(client)
    d = sync(client, h)["changes"]["lists"][0]
    r = sync(client, h, lists=[{**d, "deleted": True, "is_default": False, "updated_at": NOW + 1000}])
    assert r["changes"]["lists"][0]["is_default"] and not r["changes"]["lists"][0]["deleted"]


def test_isolation_and_validation(client):
    h = login(client)
    sync(client, h, tasks=[task()])
    conn = db.connect()
    auth.create_user(conn, "other", "password2")
    h2 = login(client, "other", "password2")
    assert sync(client, h2)["changes"]["tasks"] == []
    bad = lambda t: client.post("/api/sync", headers=h2, json={"since": 0, "changes": {"tasks": [t]}}).status_code
    assert bad(task(at=NOW + 9)) == 422
    assert bad(task("z", title=5)) == 422


def test_reset_after_restore(client):
    assert sync(client, login(client), 999)["reset"] is True


def test_import(client):
    dt = lambda s: {"dateTime": s, "timeZone": "UTC"}
    t = {"id": "A", "title": "Аренда", "status": "notStarted", "importance": "high", "isReminderOn": True,
         "body": {"content": " текст \r\n"}, "createdDateTime": "2026-01-01T00:00:00.1234567Z",
         "lastModifiedDateTime": "2026-01-02T00:00:00Z", "dueDateTime": dt("2026-02-28T16:00:00.0000000"),
         "reminderDateTime": dt("2026-03-01T01:00:00.0000000"), "hasAttachments": True,
         "recurrence": {"pattern": {"type": "absoluteMonthly", "interval": 1, "dayOfMonth": 1}, "range": {"type": "noEnd"}},
         "checklistItems": [{"id": "s", "displayName": "шаг", "isChecked": True}]}
    src = [{"id": "L0", "displayName": "Tasks", "wellknownListName": "defaultList", "tasks": [t]},
           {"id": "L1", "displayName": "Дом", "wellknownListName": "none", "tasks": []}]
    h = login(client)
    default = sync(client, h)["changes"]["lists"][0]["id"]
    data, warnings = imp.convert(src, default, imp.ZoneInfo("Asia/Manila"))
    for _ in range(2):
        r = sync(client, h, **data)
    got = r["changes"]["tasks"]
    assert len(got) == 1 and len(r["changes"]["lists"]) == 2 and len(warnings) == 1
    assert (got[0]["due_date"], got[0]["note"], got[0]["list_id"]) == ("2026-03-01", "текст", default)
    assert json.loads(got[0]["recurrence"]) == {"freq": "monthly", "interval": 1, "day": 1}
    assert r["changes"]["steps"][0]["is_completed"] is True
