#!/usr/bin/env python3
"""Makes src/sealed.json: what the server really gets for the tasks of the landing page, and the code that opens them.

The key belongs to nobody. Run it again after a change of the encryption or of the tasks: python3 tools/sealed.py"""
import hashlib
import json
import sys
from pathlib import Path

HERE = Path(__file__).parents[1]
sys.path.insert(0, str(HERE.parent / "server/tools"))
import asterleo  # noqa: E402

secret = hashlib.sha256(b"the landing page of Asterleo").digest()[:16]
keys, rows = asterleo.Keys(secret), []
for n, title in enumerate(json.loads((HERE / "src/tasks.json").read_text())):
    row = {"id": f"00000000-0000-4000-8000-{n:012d}", "title": title["title"], "stamps": {}, "updated_at": 0}
    data = keys.seal("tasks", row, hashlib.sha256(title["title"].encode()).digest()[:12])
    assert keys.open(keys.name("tasks", row["id"]), data)[1]["title"] == title["title"]
    rows.append({"id": keys.name("tasks", row["id"]), "data": data})
(HERE / "src/sealed.json").write_text(json.dumps({"code": asterleo.recovery_code(secret), "rows": rows}, indent=1) + "\n")
