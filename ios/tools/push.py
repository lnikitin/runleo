#!/usr/bin/env python3
"""Stands in for Apple in the tests: GET http://127.0.0.1:18084/ sends the message of cloud/src/push.ts to the simulator.

    python3 ios/tools/push.py SIMULATOR
"""
import json
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

MESSAGE = {"aps": {"alert": {"loc-key": "Something has changed in your shared lists"}, "sound": "default", "mutable-content": 1}}


class Apple(BaseHTTPRequestHandler):
    def do_GET(self):
        r = subprocess.run(["xcrun", "simctl", "push", sys.argv[1], "io.github.lnikitin.asterleo", "-"], input=json.dumps(MESSAGE), text=True, capture_output=True)
        text = f"{r.returncode} {r.stdout}{r.stderr}".encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(text)))
        self.end_headers()
        self.wfile.write(text)


HTTPServer(("127.0.0.1", 18084), Apple).serve_forever()
