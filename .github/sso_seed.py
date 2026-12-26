"""Goes through the browser part of a sign-in on the test server. Prints the app data file, then the link for the app."""
import base64
import hashlib
import html
import http.cookiejar
import json
import re
import sys
import urllib.parse
import urllib.request

server, data_file = sys.argv[1:]
verifier, state = "v" * 43, "s" * 43
challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
browser = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
query = urllib.parse.urlencode({"redirect": "asterleo://auth", "state": state, "challenge": challenge, "lang": "en"})
page = browser.open(f"{server}/api/oauth/start/google?{query}").read().decode()
empty = {t: [] for t in ("groups", "lists", "tasks", "steps")}
with open(data_file, "w") as f:
    json.dump({"rows": empty, "dirty": empty, "rev": 0, "server": "", "username": "", "token": "", "settings": {
        "sso": {"server": server.replace("127.0.0.1", "10.0.2.2"), "state": state, "verifier": verifier}}}, f)
print(html.unescape(re.search('href="([^"]+)"', page)[1]))
