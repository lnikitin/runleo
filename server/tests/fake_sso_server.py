"""The real server with a stand-in for Google that signs everyone in at once. For automated tests only.

    PORT=18081 python tests/fake_sso_server.py
"""

import base64
import hashlib
import json
import os
import time
from urllib.parse import parse_qsl

import chaos

PORT = int(os.environ.get("PORT", "8080"))
os.environ.update({
    "ASTERLEO_PUBLIC_URL": f"http://127.0.0.1:{PORT}", "ASTERLEO_ALLOWED": "example.com", "ASTERLEO_TEST": f"sign_in=http://127.0.0.1:{PORT}",
    "GOOGLE_CLIENT_ID": "test-client", "GOOGLE_CLIENT_SECRET": "test-secret", "MICROSOFT_IMPORT_CLIENT_ID": "test-client",
})
if os.environ.get("ALL_BUTTONS"):  # for pictures of the sign-in screen
    # The private key 1 in the form of a .p8 file: enough to be accepted.
    key = base64.b64encode(bytes.fromhex("3041020100301306072a8648ce3d020106082a8648ce3d030107042730250201010420") + bytes(31) + b"\1").decode()
    os.environ.update({"MICROSOFT_CLIENT_ID": "test", "MICROSOFT_CLIENT_SECRET": "test", "MICROSOFT_TENANT": "common",
                       "APPLE_TEAM_ID": "test", "APPLE_KEY_ID": "test", "APPLE_PRIVATE_KEY": key})
nonces: dict[str, str] = {}


def authorize(query: str, _: bytes) -> bytes:
    q = dict(parse_qsl(query))
    nonces[q["code_challenge"]] = q["nonce"]
    return f"HTTP/1.1 302 Found\r\nLocation: {q['redirect_uri']}?state={q['state']}&code=fake\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".encode()


def token(_: str, body: bytes) -> bytes:
    form = dict(parse_qsl(body.decode()))
    assert form["client_secret"] == "test-secret"
    challenge = base64.urlsafe_b64encode(hashlib.sha256(form["code_verifier"].encode()).digest()).decode().rstrip("=")
    claims = {
        "iss": "https://accounts.google.com", "aud": "test-client", "sub": "1", "exp": time.time() + 300,
        "nonce": nonces.pop(challenge), "email": "anna@example.com", "email_verified": True, "hd": "example.com",
    }
    answer = json.dumps({"id_token": "x." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".x"}).encode()
    return b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(answer) + answer


chaos.own.update({"/fake/authorize": authorize, "/fake/token": token})

if __name__ == "__main__":
    chaos.run(PORT)
