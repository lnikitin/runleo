"""Sign-in with Google and Microsoft (OpenID Connect, authorization code flow).

The app opens /api/oauth/start/<provider> in the system browser. After the provider returns the user
to /api/oauth/callback/<provider>, the server hands the app a one-time code through a loopback address
(Windows) or the runleo:// scheme (Android). The app exchanges it for a device token together with the
secret whose hash it sent at the start, so an intercepted code is useless.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

from . import auth

PERSONAL_TENANT = "9188040d-6c67-4c5b-b112-36a304b66dad"  # personal Microsoft accounts
GUID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")
APP_REDIRECT = re.compile(r"http://127\.0\.0\.1:\d{1,5}/|runleo://auth")
GOOGLE_MAIL = {"gmail.com", "googlemail.com"}
MICROSOFT_MAIL = {"outlook.com", "hotmail.com", "live.com", "msn.com"}
FLOW_TTL, CODE_TTL, MAX_PENDING = 600, 300, 5000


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


def _env(name: str) -> str:
    return os.environ.get(name, "").strip()


def public_url() -> str:
    if url := _env("RUNLEO_PUBLIC_URL").rstrip("/"):
        return url
    return f"https://{_env('RUNLEO_DOMAIN')}" if _env("RUNLEO_DOMAIN") else ""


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
    return out


def allowed_rules() -> list[str]:
    return [r.lower().removeprefix("@") for r in re.split(r"[,;\s]+", _env("RUNLEO_ALLOWED")) if r]


def is_open() -> bool:
    """Anyone may register."""
    return "*" in allowed_rules()


def check_config() -> None:
    """Stop at startup with a clear message instead of failing at the first sign-in."""
    wanted = [n for n in ("GOOGLE", "MICROSOFT") if _env(f"{n}_CLIENT_ID")]
    if not wanted:
        return
    if not public_url():
        raise RuntimeError("Set RUNLEO_DOMAIN: Google and Microsoft sign-in needs a public HTTPS address")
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
            return json.load(r)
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
        return _find_or_create(conn, provider, person)
    except sqlite3.IntegrityError:
        return _find_or_create(conn, provider, person)  # the same person signed in twice at the same moment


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
            self._items = {k: v for k, v in self._items.items() if v[0] > now}
            while len(self._items) >= MAX_PENDING:
                del self._items[next(iter(self._items))]  # the oldest one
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
    if not APP_REDIRECT.fullmatch(app_redirect) or not re.fullmatch(r"[\w-]{43}", app_challenge) or not re.fullmatch(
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
    return f"{p.authorize_url}?{urllib.parse.urlencode(query)}", state, flow.browser


def finish(p: Provider, flow: Flow, code: str) -> Person:
    tokens = _post_form(p.token_url, {
        "grant_type": "authorization_code", "code": code, "redirect_uri": callback_url(p.name),
        "client_id": p.client_id, "client_secret": p.client_secret, "code_verifier": flow.verifier,
    })
    return identify(p, _claims(tokens.get("id_token", "")), flow.nonce)


def app_url(flow: Flow, **params: str) -> str:
    return f"{flow.app_redirect}?{urllib.parse.urlencode({**params, 'state': flow.app_state})}"
