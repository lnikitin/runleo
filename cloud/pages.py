#!/usr/bin/env python3
"""Writes the home page, the privacy policy and the terms into the folder `public`. They are the same as on an own server:
server/app/pages.py. Needs RUNLEO_OPERATOR and RUNLEO_CONTACT in the environment; without them the folder stays empty."""
import sys
from pathlib import Path

HERE = Path(__file__).parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE.parent / "server"))
from app import pages  # noqa: E402

folder = HERE / "public"
folder.mkdir(exist_ok=True)
if pages.enabled():
    for name, page in (("index", pages.home), ("privacy", pages.privacy), ("terms", pages.terms), ("delete-account", pages.delete_account)):
        (folder / f"{name}.html").write_bytes(page().body)
    (folder / "_headers").write_text("/*\n  X-Content-Type-Options: nosniff\n  Referrer-Policy: no-referrer\n  X-Frame-Options: DENY\n")
print(*sorted(f.name for f in folder.iterdir()))
