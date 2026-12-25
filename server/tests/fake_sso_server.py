"""The real server with a stand-in for Google that signs everyone in at once. For automated tests only."""

import base64
import dataclasses
import json
import os
import sys
import time
from pathlib import Path
from urllib.parse import parse_qsl

sys.path.insert(0, str(Path(__file__).parents[1]))
PORT = int(os.environ.get("PORT", "8080"))
os.environ.update({
    "RUNLEO_PUBLIC_URL": f"http://127.0.0.1:{os.environ.get('PUBLIC_PORT', PORT)}", "RUNLEO_ALLOWED": "example.com",
    "GOOGLE_CLIENT_ID": "test-client", "GOOGLE_CLIENT_SECRET": "test-secret", "MICROSOFT_IMPORT_CLIENT_ID": "test-client",
})

if os.environ.get("ALL_BUTTONS"):  # for pictures of the sign-in screen
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    key = ec.generate_private_key(ec.SECP256R1()).private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    os.environ.update({"MICROSOFT_CLIENT_ID": "test", "MICROSOFT_CLIENT_SECRET": "test", "MICROSOFT_TENANT": "common",
                       "APPLE_TEAM_ID": "test", "APPLE_KEY_ID": "test", "APPLE_PRIVATE_KEY": key})

import uvicorn  # noqa: E402
from fastapi import Request  # noqa: E402
from fastapi.responses import RedirectResponse  # noqa: E402

from app import main, sso  # noqa: E402

nonces: dict[str, str] = {}
real_providers = sso.providers
sso.providers = lambda: {
    k: dataclasses.replace(p, authorize_url=f"{sso.public_url()}/fake/authorize",
                           token_url=f"http://127.0.0.1:{PORT}/fake/token")
    for k, p in real_providers().items()
}


@main.app.get("/fake/authorize")
def authorize(redirect_uri: str, state: str, nonce: str, code_challenge: str):
    nonces[code_challenge] = nonce
    return RedirectResponse(f"{redirect_uri}?state={state}&code=fake")


@main.app.post("/fake/token")
async def token(request: Request):
    form = dict(parse_qsl((await request.body()).decode()))
    assert form["client_secret"] == "test-secret"
    claims = {
        "iss": "https://accounts.google.com", "aud": "test-client", "sub": "1", "exp": time.time() + 300,
        "nonce": nonces.pop(sso.s256(form["code_verifier"])), "email": "anna@example.com", "email_verified": True,
        "hd": "example.com",
    }
    return {"id_token": "x." + base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=") + ".x"}


if __name__ == "__main__":
    uvicorn.run(main.app, host="0.0.0.0", port=PORT)
