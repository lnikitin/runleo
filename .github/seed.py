"""Файл данных приложения с одной задачей, напоминание которой наступит в указанный момент (Unix-время)."""
import json
import sys

ms = int(sys.argv[1]) * 1000
row = {"deleted": False, "updated_at": 1, "created_at": ms, "position": 0}
sys.stdout.reconfigure(encoding="utf-8")
print(json.dumps({
    "rows": {
        "groups": [], "steps": [],
        "lists": [{**row, "id": "d", "name": "Задачи", "is_default": True, "show_completed": True}],
        "tasks": [{**row, "id": "t", "list_id": "d", "title": "Проверка напоминания", "note": "", "is_completed": False,
                   "is_important": False, "reminder_at": ms}],
    },
    "dirty": {"groups": [], "lists": [], "tasks": [], "steps": []},
    "rev": 1, "server": "http://127.0.0.1:9", "username": "test", "token": "x", "settings": {},
}, ensure_ascii=False))
