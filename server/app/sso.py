"""Sign-in with Google, Microsoft and Apple (OpenID Connect, authorization code flow).

The app opens /api/oauth/start/<provider> in the system browser. After the provider returns the user
to /api/oauth/callback/<provider>, the server hands the app a one-time code through the runleo:// scheme, a
loopback address or, to the web version, its own page. The app exchanges it for a device token together with the
secret whose hash it sent at the start, so an intercepted code is useless.

The iPhone app gets the authorization code for Apple from the system, without a browser, and sends it to
/api/oauth/apple. Apple requires apps to give up their access when an account is deleted: see revoke().
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import logging
import os
import re
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, replace
from functools import lru_cache
from pathlib import Path

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils

from . import auth

log = logging.getLogger("uvicorn.error")

PERSONAL_TENANT = "9188040d-6c67-4c5b-b112-36a304b66dad"  # personal Microsoft accounts
GUID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")
APP_REDIRECT = re.compile(r"http://127\.0\.0\.1:\d{1,5}/|runleo://auth")
GOOGLE_MAIL = {"gmail.com", "googlemail.com"}
MICROSOFT_MAIL = {"outlook.com", "hotmail.com", "live.com", "msn.com"}
APPLE_MAIL = {"icloud.com", "me.com", "mac.com", "privaterelay.appleid.com"}
APPLE = "https://appleid.apple.com"
APPLE_APP = "io.github.lnikitin.runleo"  # bundle ID of the iPhone app
FLOW_TTL, CODE_TTL, MAX_PENDING = 600, 300, 50_000


class SsoError(Exception):
    """[code] goes to the app, which shows the text in its own language."""

    def __init__(self, code: str, detail: str = ""):
        super().__init__(detail or code)
        self.code = code


@dataclass(frozen=True)
class Provider:
    name: str
    client_id: str
    client_secret: str
    authorize_url: str
    token_url: str
    tenant: str = ""


@dataclass(frozen=True)
class Person:
    subject: str  # immutable account id at the provider
    email: str  # may be empty or unverified
    verified: bool  # the provider has checked that this person receives mail at the address
    owns_domain: bool  # the owner of the email domain vouches for this account
    owns_mailbox: bool  # the provider runs or manages the mailbox, so the address belongs to this account for certain
    refresh_token: str = ""  # Apple only
    client_id: str = ""


def _env(name: str) -> str:
    return os.environ.get(name, "").strip()


def public_url() -> str:
    if url := _env("RUNLEO_PUBLIC_URL").rstrip("/"):
        return url
    return f"https://{_env('RUNLEO_DOMAIN')}" if _env("RUNLEO_DOMAIN") else ""


def web_url() -> str:
    """Address of the web version, with a slash at the end: another site, or this server itself if it has the files."""
    if url := _env("RUNLEO_WEB_URL").rstrip("/"):
        return f"{url}/"
    return f"{public_url()}/app/" if public_url() and web_files() else ""


def web_files() -> Path | None:
    """The folder that web/build.ts makes. The Docker image has it."""
    folder = Path(_env("RUNLEO_WEB_FILES") or Path(__file__).parents[1] / "web")
    return folder if (folder / "index.html").is_file() else None


def providers() -> dict[str, Provider]:
    out = {}
    if not public_url():
        return out
    if _env("GOOGLE_CLIENT_ID") and _env("GOOGLE_CLIENT_SECRET"):
        out["google"] = Provider(
            "google", _env("GOOGLE_CLIENT_ID"), _env("GOOGLE_CLIENT_SECRET"),
            "https://accounts.google.com/o/oauth2/v2/auth", "https://oauth2.googleapis.com/token")
    if _env("MICROSOFT_CLIENT_ID") and _env("MICROSOFT_CLIENT_SECRET"):
        tenant = _env("MICROSOFT_TENANT").lower()
        base = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0"
        out["microsoft"] = Provider(
            "microsoft", _env("MICROSOFT_CLIENT_ID"), _env("MICROSOFT_CLIENT_SECRET"),
            f"{base}/authorize", f"{base}/token", tenant)
    if apple_ready() and _env("APPLE_SERVICE_ID"):
        out["apple"] = _apple(_env("APPLE_SERVICE_ID"))
    return out


def apple_ready() -> bool:
    """The iPhone app may offer Sign in with Apple. Windows and Android also need APPLE_SERVICE_ID."""
    return bool(_env("APPLE_TEAM_ID") and _env("APPLE_KEY_ID") and _env("APPLE_PRIVATE_KEY"))


def _apple(client_id: str) -> Provider:
    return Provider("apple", client_id, "", f"{APPLE}/auth/authorize", f"{APPLE}/auth/token")


@lru_cache(1)
def _apple_key(text: str) -> ec.EllipticCurvePrivateKey:
    """The .p8 file from Apple, with or without its first and last lines."""
    body = "".join(line for line in text.replace("\\n", "\n").splitlines() if "-----" not in line)
    key = serialization.load_der_private_key(base64.b64decode(body), None)
    if not isinstance(key, ec.EllipticCurvePrivateKey):
        raise ValueError("not an EC key")
    return key


def _b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _client_secret(p: Provider) -> str:
    """Apple expects a short-lived token signed with our key instead of a fixed secret."""
    if p.name != "apple":
        return p.client_secret
    now = int(time.time())
    head = {"alg": "ES256", "kid": _env("APPLE_KEY_ID")}
    claims = {"iss": _env("APPLE_TEAM_ID"), "iat": now, "exp": now + 300, "aud": APPLE, "sub": p.client_id}
    text = ".".join(_b64(json.dumps(x).encode()) for x in (head, claims))
    r, s = utils.decode_dss_signature(_apple_key(_env("APPLE_PRIVATE_KEY")).sign(text.encode(), ec.ECDSA(hashes.SHA256())))
    return f"{text}.{_b64(r.to_bytes(32, 'big') + s.to_bytes(32, 'big'))}"


def allowed_rules() -> list[str]:
    return [r.lower().removeprefix("@") for r in re.split(r"[,;\s]+", _env("RUNLEO_ALLOWED")) if r]


def is_open() -> bool:
    """Anyone may register."""
    return "*" in allowed_rules()


def todo_import() -> dict[str, str] | None:
    """With this app registration the apps ask Microsoft for the lists in To Do. They do it themselves: neither the
    permission nor the tasks pass through this server."""
    if _env("MICROSOFT_IMPORT_CLIENT_ID"):
        return {"client": _env("MICROSOFT_IMPORT_CLIENT_ID"), "tenant": "common"}
    return {"client": _env("MICROSOFT_CLIENT_ID"), "tenant": _env("MICROSOFT_TENANT").lower()} if _env("MICROSOFT_CLIENT_ID") else None


def check_config() -> None:
    """Stop at startup with a clear message instead of failing at the first sign-in."""
    wanted = [n for n in ("GOOGLE", "MICROSOFT") if _env(f"{n}_CLIENT_ID")]
    apple = any(_env(f"APPLE_{n}") for n in ("TEAM_ID", "KEY_ID", "PRIVATE_KEY", "SERVICE_ID"))
    if not wanted and not apple:
        return
    if not public_url():
        raise RuntimeError("Set RUNLEO_DOMAIN: Google, Microsoft and Apple sign-in needs a public HTTPS address")
    if apple:
        if not apple_ready():
            raise RuntimeError("Apple sign-in needs APPLE_TEAM_ID, APPLE_KEY_ID and APPLE_PRIVATE_KEY")
        try:
            _apple_key(_env("APPLE_PRIVATE_KEY"))
        except (ValueError, TypeError) as e:
            raise RuntimeError(f"APPLE_PRIVATE_KEY is not the content of a .p8 file: {e}") from None
    for n in wanted:
        if not _env(f"{n}_CLIENT_SECRET"):
            raise RuntimeError(f"{n}_CLIENT_SECRET is empty")
    tenant = _env("MICROSOFT_TENANT").lower()
    if "MICROSOFT" in wanted and tenant not in ("common", "organizations", "consumers") and not GUID.fullmatch(tenant):
        raise RuntimeError("MICROSOFT_TENANT must be the Directory (tenant) ID, consumers, organizations or common")
    if not allowed_rules():
        raise RuntimeError("Set RUNLEO_ALLOWED: the domains and addresses that may sign in, or * for everyone")
    if is_open() and not (_env("RUNLEO_OPERATOR") and "@" in _env("RUNLEO_CONTACT")):
        raise RuntimeError("Open registration needs RUNLEO_OPERATOR and RUNLEO_CONTACT for the privacy policy")


def is_allowed(person: Person) -> bool:
    if is_open():
        return True
    if not person.verified:
        raise SsoError("no_email", "the email address is not verified")
    domain = person.email.rpartition("@")[2]
    for rule in allowed_rules():
        if rule == person.email:
            return True
        # An address at the company domain is not enough: anyone may attach one to a personal account.
        if "@" not in rule and rule == domain and person.owns_domain:
            return True
    return False


# ---------- Identity tokens ----------


def _post_form(url: str, form: dict[str, str]) -> dict:
    request = urllib.request.Request(url, urllib.parse.urlencode(form).encode(), {"Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=15) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        raise SsoError("failed", f"token endpoint: {e.code} {e.read(500)!r}") from None
    except (OSError, ValueError) as e:
        raise SsoError("failed", f"token endpoint: {e}") from None


def _claims(id_token: str) -> dict:
    # The token comes straight from the provider over TLS in exchange for our client secret, so OpenID Connect
    # Core 3.1.3.7 lets the server certificate stand in for the token signature. Never pass in a token
    # that arrived any other way.
    try:
        payload = id_token.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
    except (IndexError, ValueError, AttributeError):
        raise SsoError("failed", "malformed id_token") from None


def _true(value: object) -> bool:
    return value in (True, 1, "true", "1")


def identify(p: Provider, claims: dict, nonce: str) -> Person:
    """Check the token claims and work out whose account this is."""
    if claims.get("aud") != p.client_id or not hmac.compare_digest(str(claims.get("nonce", "")), nonce):
        raise SsoError("failed", "id_token is not for this sign-in")
    if not isinstance(claims.get("exp"), (int, float)) or claims["exp"] < time.time() - 60:
        raise SsoError("failed", "id_token has expired")
    email = str(claims.get("email") or "").strip().lower()

    if p.name == "google":
        if claims.get("iss") not in ("https://accounts.google.com", "accounts.google.com") or not claims.get("sub"):
            raise SsoError("failed", "wrong issuer")
        domain = email.rpartition("@")[2]
        verified = "@" in email and _true(claims.get("email_verified"))
        owns_domain = verified and str(claims.get("hd") or "").lower() == domain
        return Person(str(claims["sub"]), email, verified, owns_domain, owns_domain or (verified and domain in GOOGLE_MAIL))

    if p.name == "apple":
        if claims.get("iss") != APPLE or not claims.get("sub"):
            raise SsoError("failed", "wrong issuer")
        verified = "@" in email and _true(claims.get("email_verified"))
        return Person(str(claims["sub"]), email, verified, False, verified and email.rpartition("@")[2] in APPLE_MAIL)

    tid, oid = str(claims.get("tid") or "").lower(), str(claims.get("oid") or "").lower()
    if not GUID.fullmatch(tid) or not oid or claims.get("iss") != f"https://login.microsoftonline.com/{tid}/v2.0":
        raise SsoError("failed", "wrong issuer")
    own_tenant = tid == p.tenant
    if (GUID.fullmatch(p.tenant) and not own_tenant) or (p.tenant == "consumers" and tid != PERSONAL_TENANT) or (
            p.tenant == "organizations" and tid == PERSONAL_TENANT):
        raise SsoError("not_allowed", f"tenant {tid}")
    if not email:
        email = str(claims.get("preferred_username") or "").strip().lower()
    # The administrator of any other organization can write any address into the email claim. Trust it only from
    # our own tenant, from personal accounts, or when Microsoft confirms that the tenant owns the domain.
    personal = tid == PERSONAL_TENANT
    vouched = own_tenant or (not personal and _true(claims.get("xms_edov")))
    has_address = "@" in email
    return Person(f"{tid}:{oid}", email, has_address and (personal or vouched), has_address and vouched,
                  has_address and (vouched or (personal and email.rpartition("@")[2] in MICROSOFT_MAIL)))


def _label(conn: sqlite3.Connection, provider: str, email: str) -> str:
    """A free username for an account whose address is not proven, so that it never looks like the real owner's."""
    base = f"{email[:80] or 'account'} ({provider.capitalize()})"
    name, n = base, 1
    while auth.find_user(conn, name) is not None:
        n += 1
        name = f"{base} {n}"
    return name


def sign_in(conn: sqlite3.Connection, provider: str, person: Person) -> int:
    """Find or create the RunLeo user. The allow list is checked at every sign-in."""
    if not is_allowed(person):
        raise SsoError("not_allowed", f"{person.email} is not on the RUNLEO_ALLOWED list")
    try:
        user_id = _find_or_create(conn, provider, person)
    except sqlite3.IntegrityError:
        user_id = _find_or_create(conn, provider, person)  # the same person signed in twice at the same moment
    if person.refresh_token:
        conn.execute("UPDATE identities SET refresh_token = ?, client_id = ? WHERE provider = ? AND subject = ?",
                     (person.refresh_token, person.client_id, provider, person.subject))
    return user_id


def access_to_revoke(conn: sqlite3.Connection, user_id: int) -> list[tuple[str, str]]:
    """What revoke() needs. Read it before the user is deleted."""
    return [(r["client_id"], r["refresh_token"]) for r in conn.execute(
        "SELECT client_id, refresh_token FROM identities WHERE user_id = ? AND refresh_token IS NOT NULL", (user_id,))]


def revoke(access: list[tuple[str, str]]) -> None:
    """Withdraws our access to the Apple accounts of a deleted user."""
    for client_id, token in access:
        try:
            p = _apple(client_id)
            _post_form(f"{APPLE}/auth/revoke", {
                "client_id": client_id, "client_secret": _client_secret(p), "token": token,
                "token_type_hint": "refresh_token"})
        except (SsoError, ValueError) as e:
            log.warning("Apple access was not revoked: %s", e)


def _find_or_create(conn: sqlite3.Connection, provider: str, person: Person) -> int:
    row = conn.execute(
        "SELECT u.id, u.disabled FROM identities i JOIN users u ON u.id = i.user_id "
        "WHERE i.provider = ? AND i.subject = ?", (provider, person.subject)).fetchone()
    if row is None:
        # Accounts are joined by address only when the address certainly belongs to this person: the mailbox is run by
        # the provider, or the server administrator has listed the address. Otherwise someone could get at another
        # person's tasks through an address that merely looks right.
        trusted = person.owns_mailbox or (person.verified and person.email in allowed_rules())
        if trusted:
            row = conn.execute(
                "SELECT id, disabled FROM users WHERE email = ? COLLATE NOCASE OR username = ? "
                "ORDER BY email IS NULL LIMIT 1", (person.email, person.email)).fetchone()
        if row:
            user_id = row["id"]
        elif trusted:
            user_id = auth.create_user(conn, person.email, None, email=person.email)
        else:
            user_id = auth.create_user(conn, _label(conn, provider, person.email), None)
        conn.execute("INSERT OR IGNORE INTO identities (provider, subject, user_id, created_at) VALUES (?, ?, ?, ?)",
                     (provider, person.subject, user_id, auth.now_ms()))
    else:
        user_id = row["id"]
    if row is not None and row["disabled"]:
        raise SsoError("disabled", person.email)
    return user_id


# ---------- Flow state ----------


@dataclass(frozen=True)
class Flow:
    provider: str
    nonce: str
    verifier: str
    browser: str
    app_redirect: str
    app_state: str
    app_challenge: str
    language: str


def s256(value: str) -> str:
    return base64.urlsafe_b64encode(hashlib.sha256(value.encode()).digest()).rstrip(b"=").decode()


class Once:
    """One-time secrets with a lifetime. They live in memory: a restart only means signing in again."""

    def __init__(self, ttl: int):
        self.ttl = ttl
        self._items: dict[str, tuple[float, object]] = {}
        self._lock = threading.Lock()

    def put(self, value: object) -> str:
        key, now = secrets.token_urlsafe(32), time.time()
        with self._lock:
            # All live equally long, so the oldest ones come first.
            while self._items and (len(self._items) >= MAX_PENDING or next(iter(self._items.values()))[0] <= now):
                del self._items[next(iter(self._items))]
            self._items[key] = (now + self.ttl, value)
        return key

    def take(self, key: str) -> object | None:
        with self._lock:
            item = self._items.pop(key, None)
        return item[1] if item and item[0] > time.time() else None


flows, codes = Once(FLOW_TTL), Once(CODE_TTL)


def callback_url(provider: str) -> str:
    return f"{public_url()}/api/oauth/callback/{provider}"


def start(p: Provider, app_redirect: str, app_state: str, app_challenge: str, language: str) -> tuple[str, str, str]:
    """Return the provider address, the state and the secret for the browser cookie."""
    if not (APP_REDIRECT.fullmatch(app_redirect) or app_redirect == web_url() != "") or not re.fullmatch(r"[\w-]{43}", app_challenge) or not re.fullmatch(
            r"[\w-]{16,128}", app_state):
        raise SsoError("failed", "bad request")
    flow = Flow(p.name, secrets.token_urlsafe(24), secrets.token_urlsafe(48), secrets.token_urlsafe(24),
                app_redirect, app_state, app_challenge, language)
    state = flows.put(flow)
    query = {
        "client_id": p.client_id, "response_type": "code", "scope": "openid email profile",
        "redirect_uri": callback_url(p.name), "state": state, "nonce": flow.nonce,
        "code_challenge": s256(flow.verifier), "code_challenge_method": "S256", "prompt": "select_account",
    }
    if p.name == "apple":  # sends the address only in a POST request and has no account picker
        query |= {"scope": "email", "response_mode": "form_post"}
        for unused in ("code_challenge", "code_challenge_method", "prompt"):
            del query[unused]
    return f"{p.authorize_url}?{urllib.parse.urlencode(query)}", state, flow.browser


def _exchange(p: Provider, code: str, nonce: str, **extra: str) -> Person:
    tokens = _post_form(p.token_url, {
        "grant_type": "authorization_code", "code": code, "client_id": p.client_id, "client_secret": _client_secret(p),
        **extra})
    person = identify(p, _claims(tokens.get("id_token", "")), nonce)
    if p.name != "apple":
        return person
    return replace(person, refresh_token=str(tokens.get("refresh_token") or ""), client_id=p.client_id)


def finish(p: Provider, flow: Flow, code: str) -> Person:
    extra = {} if p.name == "apple" else {"code_verifier": flow.verifier}
    return _exchange(p, code, flow.nonce, redirect_uri=callback_url(p.name), **extra)


def finish_native(code: str, nonce: str) -> Person:
    """The iPhone app: Apple puts the SHA-256 of the app's [nonce] into the token."""
    return _exchange(_apple(_env("APPLE_BUNDLE_ID") or APPLE_APP), code, hashlib.sha256(nonce.encode()).hexdigest())


def app_url(flow: Flow, **params: str) -> str:
    return f"{flow.app_redirect}?{urllib.parse.urlencode({**params, 'state': flow.app_state})}"
