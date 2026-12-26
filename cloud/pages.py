#!/usr/bin/env python3
"""Writes the home page, the privacy policy and the terms into the folder `public`. They are the same as on an own server:
server/pages. Needs ASTERLEO_OPERATOR and ASTERLEO_CONTACT in the environment; without them the folder stays empty."""
import os
from html import escape
from pathlib import Path

HERE, PAGES = Path(__file__).parent, Path(__file__).parents[1] / "server/pages"
# Cloudflare can bring back every state of the last 30 days, see README.md.
COPIES = {
    "privacy": " Our hosting provider can bring back earlier states of the storage for 30 days, after which your data disappears from there too.",
    "delete-account": "<p>Our hosting provider can bring back earlier states of the storage for 30 days. After that nothing is left.</p>",
}
operator, contact = (escape(os.environ.get(name, "").strip()) for name in ("ASTERLEO_OPERATOR", "ASTERLEO_CONTACT"))
folder = HERE / "public"
folder.mkdir(exist_ok=True)
if operator and contact:
    frame = (PAGES / "frame.html").read_text(encoding="utf-8").rstrip()
    for name in ("index", "privacy", "terms", "delete-account"):
        title, body = (PAGES / f"{name}.html").read_text(encoding="utf-8").rstrip().split("\n", 1)
        page = frame.replace("{title}", title).replace("{body}", body).replace("{copies}", COPIES.get(name, ""))
        (folder / f"{name}.html").write_text(page.replace("{operator}", operator).replace("{contact}", contact), encoding="utf-8")
    (folder / "_headers").write_text("/*\n  X-Content-Type-Options: nosniff\n  Referrer-Policy: no-referrer\n  X-Frame-Options: DENY\n")
print(*sorted(f.name for f in folder.iterdir()))
