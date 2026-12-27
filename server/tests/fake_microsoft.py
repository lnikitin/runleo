"""A stand-in for Microsoft with an account that has lists in To Do. For automated tests only.

    python tests/fake_microsoft.py PORT

Everyone is signed in at once. It has the bad habits of the real one: short pages, answers "too many requests" now and
then, and no link to the rest of the lists. With the code "plain" it does not send steps together with their tasks.
"""

from __future__ import annotations

import base64
import hashlib
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, parse_qsl, unquote, urlencode, urlsplit

REDIRECTS = ("asterleo://import", "http://127.0.0.1", "https://localhost")
WORK = 230


def task(id: str, title: str, created: str = "2026-01-05T08:00:00Z", **fields) -> dict:
    return {"id": id, "title": title, "status": "notStarted", "importance": "normal", "isReminderOn": False, "createdDateTime": created,
            "lastModifiedDateTime": created, "body": {"content": "", "contentType": "text"}, "hasAttachments": False, "checklistItems": []} | fields


def utc(text: str) -> dict:
    return {"dateTime": text, "timeZone": "UTC"}


def rule(type: str, end: str = "noEnd", **pattern) -> dict:
    return {"pattern": {"type": type, "interval": 1} | pattern, "range": {"type": end, "startDate": "2026-01-05"}}


def step(id: str, title: str, created: str, done: bool = False) -> dict:
    return {"id": id, "displayName": title, "createdDateTime": created, "isChecked": done}


def account() -> list[dict]:
    lists = [
        {"id": "AAA=", "displayName": "Tasks", "wellknownListName": "defaultList", "tasks": [
            task("rent", "Оплатить аренду", "2026-01-05T08:00:00.1239999Z", lastModifiedDateTime="2026-02-01T10:20:30.4567891Z", importance="high",
                 body={"content": "Счёт 42 \r\nдо первого числа\r\n", "contentType": "text"}, dueDateTime=utc("2026-02-28T16:00:00.0000000"), isReminderOn=True,
                 reminderDateTime=utc("2026-03-01T01:30:00.0000000"), recurrence=rule("absoluteMonthly", dayOfMonth=1), hasAttachments=True,
                 checklistItems=[step("s2", "Отправить чек", "2026-01-05T08:02:00.5Z"), step("s1", "Перевести деньги", "2026-01-05T08:01:00Z", True)]),
            task("milk", "Купить молоко", "2026-01-06T08:00:00Z", status="completed", completedDateTime=utc("2026-01-07T00:00:00.0000000")),
            task("call", "Позвонить маме", "2026-01-07T08:00:00Z", status="completed"),
            task("html", "Заметка с сайта", "2026-01-08T08:00:00Z", status="inProgress",
                 body={"content": "<html><head><style>p {}</style></head>\r\n<body><h1>План</h1><p>Раз &amp; <b>два</b></p><p>три&nbsp;&lt;3<br/>четыре</p>\r\n<ul><li><a href=\"https://example.com/a?b=1&amp;c=2\">Страница</a></li><li>2 * 3</li></ul></body></html>",
                      "contentType": "html"}, categories=["Работа", "Red category"]),
        ]},
        {"id": "BBB+/=", "displayName": "Поездка", "wellknownListName": "none", "tasks": [
            task("home", "День по местному времени", dueDateTime=utc("2026-03-14T16:00:00.0000000")),
            task("tashkent", "День из Ташкента", dueDateTime=utc("2026-03-14T19:00:00.0000000")),
            task("lisbon", "День из Нью-Йорка", dueDateTime=utc("2026-03-15T05:00:00.0000000")),
            task("greenwich", "День по Гринвичу", dueDateTime=utc("2026-03-15T00:00:00.0000000")),
            task("named", "День с поясом", dueDateTime={"dateTime": "2026-03-15T00:00:00.0000000", "timeZone": "Europe/Lisbon"}),
            task("strange", "Неизвестный пояс", isReminderOn=True, reminderDateTime={"dateTime": "2026-03-15T09:00:00", "timeZone": "Pacific Standard Time"}),
            task("moscow", "Напоминание по Москве", isReminderOn=True, reminderDateTime={"dateTime": "2026-03-15T09:00:00.0000000", "timeZone": "Europe/Moscow"}),
            task("off", "Напоминание выключено", reminderDateTime=utc("2026-03-15T09:00:00.0000000")),
        ]},
        {"id": "CCC", "displayName": "Повторы", "wellknownListName": "none", "tasks": [
            task("daily", "Через день", dueDateTime=utc("2026-03-15T00:00:00"), recurrence=rule("daily", interval=2)),
            task("weekly", "По будням", dueDateTime=utc("2026-03-16T00:00:00"), recurrence=rule("weekly", daysOfWeek=["friday", "monday", "tuesday", "wednesday", "thursday"])),
            task("tuesday", "Второй вторник", dueDateTime=utc("2026-03-10T00:00:00"), recurrence=rule("relativeMonthly", daysOfWeek=["tuesday"], index="second")),
            task("yearly", "День рождения", dueDateTime=utc("2026-05-09T00:00:00"), recurrence=rule("absoluteYearly", dayOfMonth=9, month=5)),
            task("ends", "Пять раз", dueDateTime=utc("2026-03-15T00:00:00"), recurrence=rule("daily", "numbered")),
            task("unknown", "Новый вид повтора", dueDateTime=utc("2026-03-15T00:00:00"), recurrence=rule("lunar")),
        ]},
        {"id": "DDD", "displayName": "Работа", "wellknownListName": "none", "tasks": [
            task(f"w{n}", f"Дело {n}", f"2026-01-{n % 28 + 1:02}T{n % 24:02}:00:00Z") for n in range(WORK)]},
        {"id": "MAIL", "displayName": "Flagged Emails", "wellknownListName": "flaggedEmails", "tasks": []},
    ]
    return lists + [{"id": f"E{n}", "displayName": f"Список {n}", "wellknownListName": "none", "tasks": [task(f"e{n}", f"Задача {n}")]} for n in range(15)]


# The first one is as large as To Do allows for one request, the last one says that it is something else.
FILES = {"rent": [("f1=", "Счёт 42.pdf", 2_900_000), ("f2/+", "Квитанция: март.jpg", 40_000), ("f3", "Пустой.txt", 0), ("f4", "Ссылка", None)]}


def content(name: str, size: int) -> bytes:
    return (name.encode() * (size // len(name.encode()) + 1))[:size]


class Microsoft(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    disable_nagle_algorithm = True
    lists = account()
    challenge = ""
    asked = 0

    def log_message(self, *_):
        pass

    def answer(self, status: int, body=None, **headers) -> None:
        data = body if isinstance(body, bytes) else json.dumps(body or {}).encode()
        self.send_response(status)
        for k, v in headers.items():
            self.send_header(k.replace("_", "-"), v)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "authorization, prefer, content-type")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def page(self, rows: list[dict], path: str, query: dict, default: int, link: bool = True) -> None:
        skip, top = int(query.get("$skip", 0)), min(int(query.get("$top", default)), 50)
        body = {"value": rows[skip:skip + top]}
        if link and skip + top < len(rows):
            body["@odata.nextLink"] = f"http://{self.headers['Host']}{path}?" + urlencode(query | {"$skip": skip + top})
        self.answer(200, body)

    def do_GET(self):
        url = urlsplit(self.path)
        query = dict(parse_qsl(url.query))
        if url.path.endswith("/oauth2/v2.0/authorize"):
            if not query["redirect_uri"].startswith(REDIRECTS) or query["response_type"] != "code" or "Tasks.Read" not in query["scope"] or query["code_challenge_method"] != "S256":
                return self.answer(400)
            Microsoft.challenge = query["code_challenge"]
            return self.answer(302, Location=f"{query['redirect_uri']}?" + urlencode({"code": "expand", "state": query["state"]}))
        token = self.headers.get("Authorization", "").removeprefix("Bearer ")
        if token not in ("expand", "plain"):
            return self.answer(401, {"error": {"code": "InvalidAuthenticationToken"}})
        Microsoft.asked += 1
        if Microsoft.asked % 7 == 0:
            return self.answer(429, {"error": {"code": "TooManyRequests"}}, Retry_After="0")
        parts = [unquote(x) for x in url.path.removeprefix("/v1.0/me/todo/lists").split("/") if x]
        if not parts:
            return self.page([{k: v for k, v in x.items() if k != "tasks"} for x in self.lists], url.path, query, 16, link=False)
        tasks = next(x for x in self.lists if x["id"] == parts[0])["tasks"]
        if "attachments" in parts:
            files = FILES.get(parts[2], [])
            if len(parts) == 4:
                kind = lambda size: "#microsoft.graph.taskFileAttachment" if size is not None else "#microsoft.graph.somethingElse"
                rows = [{"@odata.type": kind(size), "id": id, "name": name, "size": (size or 0) + 300, "contentType": "application/octet-stream"} for id, name, size in files]
                return self.page(rows, url.path, query, 2)
            _, name, size = next(f for f in files if f[0] == parts[4])
            if len(parts) == 6 and parts[5] == "$value":
                return self.answer(200, content(name, size))
            return self.answer(200, {"id": parts[4], "name": name, "contentBytes": base64.b64encode(content(name, size)).decode()})
        if len(parts) == 4:
            return self.page(next(t for t in tasks if t["id"] == parts[2])["checklistItems"], url.path, query, 10)
        if "$expand" in query and token == "plain":
            return self.answer(400, {"error": {"code": "invalidRequest"}})
        self.page([t if "$expand" in query else {k: v for k, v in t.items() if k != "checklistItems"} for t in tasks], url.path, query, 10)

    def do_OPTIONS(self):
        self.answer(204)

    def do_POST(self):
        form = parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        digest = base64.urlsafe_b64encode(hashlib.sha256(form["code_verifier"][0].encode()).digest()).decode().rstrip("=")
        if digest != self.challenge and self.challenge or form["code"][0] not in ("expand", "plain") or not form["redirect_uri"][0].startswith(REDIRECTS):
            return self.answer(400, {"error": "invalid_grant"})
        self.answer(200, {"access_token": form["code"][0], "token_type": "Bearer", "expires_in": 3600})


if __name__ == "__main__":
    ThreadingHTTPServer.handle_error = lambda *_: None  # A browser that hangs up is nothing to write about.
    ThreadingHTTPServer(("0.0.0.0", int(sys.argv[1])), Microsoft).serve_forever()
