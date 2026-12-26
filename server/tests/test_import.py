"""The import script as a person runs it, from a backup of Microsoft To Do."""

import getpass
import json
import re
import sys

import pytest

sys.path.insert(0, __file__.rsplit("tests", 1)[0] + "tools")
import import_ms_todo  # noqa: E402

LISTS = [{"id": "L", "displayName": "Покупки", "wellknownListName": "none", "tasks": [{
    "id": "T", "title": "Хлеб", "status": "notStarted", "importance": "high", "createdDateTime": "2026-01-01T10:00:00Z", "lastModifiedDateTime": "2026-01-01T10:00:00Z",
    "body": {"content": "чёрный", "contentType": "text"}, "checklistItems": [{"id": "S", "displayName": "нарезать", "isChecked": False, "createdDateTime": "2026-01-01T10:00:00Z"}]}]}]


def test_from_a_backup(client, tmp_path, monkeypatch, capsys):
    backup, answers = tmp_path / "backup.json", {}
    backup.write_text(json.dumps(LISTS), encoding="utf-8")
    monkeypatch.setattr(getpass, "getpass", lambda _: "correct horse")
    monkeypatch.setattr("builtins.input", lambda question: answers[question[:8]])

    def run(server=f"http://127.0.0.1:{client.port}") -> str:
        monkeypatch.setattr(sys, "argv", ["import_ms_todo.py", "--from-backup", str(backup), "--server", server, "--user", "lev", "--timezone", "Asia/Manila"])
        import_ms_todo.main()
        return capsys.readouterr().out

    first = run()
    assert "Tasks added: 1, updated: 0, already up to date: 0" in first
    answers["Recovery"] = re.search(r"Your recovery code: (\S+)", first)[1]
    assert "Tasks added: 0, updated: 0, already up to date: 1" in run()
    answers["Recovery"] = "wrong"
    with pytest.raises(SystemExit, match="mistake in the code"):
        run()
    with pytest.raises(SystemExit, match="https://"):
        run("http://example.com")
