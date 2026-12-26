//! Sign-in with Google, Microsoft and Apple (OpenID Connect, authorization code flow).
//!
//! The app opens /api/oauth/start/<provider> in the system browser. After the provider returns the user
//! to /api/oauth/callback/<provider>, the server hands the app a one-time code through the asterleo:// scheme, a
//! loopback address or, to the web version, its own page. The app exchanges it for a device token together with the
//! secret whose hash it sent at the start, so an intercepted code is useless.
//!
//! The iPhone app gets the authorization code for Apple from the system, without a browser, and sends it to
//! /api/oauth/apple. Apple requires apps to give up their access when an account is deleted: see revoke().

use crate::config::Config;
use crate::{accounts, hex, log, now_ms, random, same, sha256};
use base64::Engine;
use base64::engine::general_purpose::{STANDARD as BASE64, URL_SAFE_NO_PAD};
use p256::ecdsa::signature::Signer;
use p256::ecdsa::{Signature, SigningKey};
use p256::pkcs8::DecodePrivateKey;
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Value, json};
use std::collections::{HashMap, VecDeque};
use std::sync::Mutex;
use std::time::{Duration, Instant};

const PERSONAL_TENANT: &str = "9188040d-6c67-4c5b-b112-36a304b66dad"; // personal Microsoft accounts
const GOOGLE_MAIL: &[&str] = &["gmail.com", "googlemail.com"];
const MICROSOFT_MAIL: &[&str] = &["outlook.com", "hotmail.com", "live.com", "msn.com"];
const APPLE_MAIL: &[&str] = &["icloud.com", "me.com", "mac.com", "privaterelay.appleid.com"];
const APPLE: &str = "https://appleid.apple.com";
pub const APPLE_APP: &str = "io.github.lnikitin.asterleo"; // bundle ID of the iPhone app
pub const FLOW_SECONDS: u64 = 600;
const CODE_SECONDS: u64 = 300;
const MAX_PENDING: usize = 50_000;

/// [code] goes to the app, which shows the text in its own language.
#[derive(Debug)]
pub struct Refused {
    pub code: &'static str,
    pub detail: String,
}

impl From<rusqlite::Error> for Refused {
    fn from(e: rusqlite::Error) -> Self {
        refuse("failed", format!("database: {e}"))
    }
}

fn refuse(code: &'static str, detail: impl Into<String>) -> Refused {
    Refused { code, detail: detail.into() }
}

#[derive(Clone, Debug)]
pub struct Provider {
    pub name: &'static str,
    client_id: String,
    client_secret: String,
    pub authorize_url: String,
    pub token_url: String,
    tenant: String,
}

impl Provider {
    pub fn google(client_id: String, client_secret: String) -> Provider {
        let (authorize_url, token_url) = ("https://accounts.google.com/o/oauth2/v2/auth".into(), "https://oauth2.googleapis.com/token".into());
        Provider { name: "google", client_id, client_secret, authorize_url, token_url, tenant: String::new() }
    }

    pub fn microsoft(client_id: String, client_secret: String, tenant: &str) -> Provider {
        let base = format!("https://login.microsoftonline.com/{tenant}/oauth2/v2.0");
        Provider { name: "microsoft", client_id, client_secret, authorize_url: format!("{base}/authorize"), token_url: format!("{base}/token"), tenant: tenant.into() }
    }

    pub fn apple(client_id: String) -> Provider {
        Provider { name: "apple", client_id, client_secret: String::new(), authorize_url: format!("{APPLE}/auth/authorize"), token_url: format!("{APPLE}/auth/token"), tenant: String::new() }
    }
}

/// Apple expects a short-lived token signed with our key instead of a fixed secret. With it the iPhone app may offer Sign in
/// with Apple; Windows and Android also need APPLE_SERVICE_ID.
pub struct AppleKey {
    team: String,
    key_id: String,
    key: SigningKey,
    app: String,
    /// Another address in tests
    pub address: String,
}

impl AppleKey {
    /// [text] is the .p8 file from Apple, with or without its first and last lines.
    pub fn new(team: String, key_id: String, text: &str, app: String) -> Option<AppleKey> {
        let body: String = text.replace("\\n", "\n").lines().filter(|l| !l.contains("-----")).flat_map(|l| l.chars()).filter(|c| !c.is_whitespace()).collect();
        let key = SigningKey::from_pkcs8_der(&BASE64.decode(body).ok()?).ok()?;
        Some(AppleKey { team, key_id, key, app, address: format!("{APPLE}/auth") })
    }

    fn client_secret(&self, client_id: &str) -> String {
        let now = now_ms() / 1000;
        let text = [json!({"alg": "ES256", "kid": self.key_id}), json!({"iss": self.team, "iat": now, "exp": now + 300, "aud": APPLE, "sub": client_id})]
            .map(|x| URL_SAFE_NO_PAD.encode(x.to_string()))
            .join(".");
        let signature: Signature = self.key.sign(text.as_bytes());
        format!("{text}.{}", URL_SAFE_NO_PAD.encode(signature.to_bytes()))
    }
}

#[derive(Debug, Default, PartialEq)]
pub struct Person {
    /// Immutable account id at the provider
    pub subject: String,
    /// May be empty or unverified
    pub email: String,
    /// The provider has checked that this person receives mail at the address
    pub verified: bool,
    /// The owner of the email domain vouches for this account
    pub owns_domain: bool,
    /// The provider runs or manages the mailbox, so the address belongs to this account for certain
    pub owns_mailbox: bool,
    /// Apple only: refresh token and the client it belongs to
    access: Option<(String, String)>,
}

pub fn is_guid(text: &str) -> bool {
    text.len() == 36 && text.bytes().enumerate().all(|(i, b)| if matches!(i, 8 | 13 | 18 | 23) { b == b'-' } else { matches!(b, b'0'..=b'9' | b'a'..=b'f') })
}

fn domain(email: &str) -> &str {
    email.rsplit_once('@').map_or(email, |(_, d)| d)
}

fn is_open(allowed: &[String]) -> bool {
    allowed.iter().any(|x| x == "*")
}

fn check_allowed(person: &Person, allowed: &[String]) -> Result<(), Refused> {
    if is_open(allowed) {
        return Ok(());
    }
    if !person.verified {
        return Err(refuse("no_email", "the email address is not verified"));
    }
    // An address at the company domain is not enough: anyone may attach one to a personal account.
    let fits = |rule: &String| *rule == person.email || !rule.contains('@') && rule == domain(&person.email) && person.owns_domain;
    if allowed.iter().any(fits) { Ok(()) } else { Err(refuse("not_allowed", format!("{} is not on the ASTERLEO_ALLOWED list", person.email))) }
}

// ---------- Identity tokens ----------

fn post_form(url: &str, form: &[(&str, &str)]) -> Result<Value, Refused> {
    let failed = |e: String| refuse("failed", format!("token endpoint: {e}"));
    let agent: ureq::Agent = ureq::Agent::config_builder().timeout_global(Some(Duration::from_secs(15))).http_status_as_error(false).max_redirects(0).build().into();
    let mut r = agent.post(url).header("Accept", "application/json").send_form(form.iter().copied()).map_err(|e| failed(e.to_string()))?;
    let text = r.body_mut().with_config().limit(1 << 20).read_to_string().map_err(|e| failed(e.to_string()))?;
    if !r.status().is_success() {
        return Err(failed(format!("{} {}", r.status().as_u16(), text.chars().take(500).collect::<String>())));
    }
    if text.is_empty() { Ok(json!({})) } else { serde_json::from_str(&text).map_err(|e| failed(e.to_string())) }
}

/// The token comes straight from the provider over TLS in exchange for our client secret, so OpenID Connect
/// Core 3.1.3.7 lets the server certificate stand in for the token signature. Never pass in a token
/// that arrived any other way.
fn claims(id_token: &str) -> Result<Value, Refused> {
    let payload = id_token.split('.').nth(1).and_then(|x| URL_SAFE_NO_PAD.decode(x.trim_end_matches('=')).ok());
    payload.and_then(|x| serde_json::from_slice(&x).ok()).ok_or_else(|| refuse("failed", "malformed id_token"))
}

fn text(claims: &Value, name: &str) -> String {
    match &claims[name] {
        Value::String(s) => s.clone(),
        Value::Null | Value::Bool(false) => String::new(),
        other => other.to_string(),
    }
}

fn is_true(claims: &Value, name: &str) -> bool {
    matches!(text(claims, name).as_str(), "true" | "1")
}

/// Checks the token claims and works out whose account this is.
pub fn identify(p: &Provider, c: &Value, nonce: &str) -> Result<Person, Refused> {
    if c["aud"] != Value::String(p.client_id.clone()) || !same(text(c, "nonce").as_bytes(), nonce.as_bytes()) {
        return Err(refuse("failed", "id_token is not for this sign-in"));
    }
    if c["exp"].as_f64().is_none_or(|exp| exp < now_ms() as f64 / 1000.0 - 60.0) {
        return Err(refuse("failed", "id_token has expired"));
    }
    let address = |name: &str| text(c, name).trim().to_lowercase();
    let email = address("email");
    let wrong_issuer = || Err(refuse("failed", "wrong issuer"));

    if p.name != "microsoft" {
        let google = p.name == "google";
        let issuers: &[&str] = if google { &["https://accounts.google.com", "accounts.google.com"] } else { &[APPLE] };
        let subject = text(c, "sub");
        if !issuers.contains(&text(c, "iss").as_str()) || subject.is_empty() {
            return wrong_issuer();
        }
        let verified = email.contains('@') && is_true(c, "email_verified");
        let owns_domain = google && verified && text(c, "hd").to_lowercase() == domain(&email);
        let ours = if google { GOOGLE_MAIL } else { APPLE_MAIL }.contains(&domain(&email));
        return Ok(Person { subject, verified, owns_domain, owns_mailbox: owns_domain || verified && ours, email, access: None });
    }

    let (tid, oid) = (text(c, "tid").to_lowercase(), text(c, "oid").to_lowercase());
    if !is_guid(&tid) || oid.is_empty() || text(c, "iss") != format!("https://login.microsoftonline.com/{tid}/v2.0") {
        return wrong_issuer();
    }
    let (own_tenant, personal) = (tid == p.tenant, tid == PERSONAL_TENANT);
    if is_guid(&p.tenant) && !own_tenant || p.tenant == "consumers" && !personal || p.tenant == "organizations" && personal {
        return Err(refuse("not_allowed", format!("tenant {tid}")));
    }
    let email = if email.is_empty() { address("preferred_username") } else { email };
    // The administrator of any other organization can write any address into the email claim. Trust it only from
    // our own tenant, from personal accounts, or when Microsoft confirms that the tenant owns the domain.
    let vouched = own_tenant || !personal && is_true(c, "xms_edov");
    let has_address = email.contains('@');
    Ok(Person {
        subject: format!("{tid}:{oid}"),
        verified: has_address && (personal || vouched),
        owns_domain: has_address && vouched,
        owns_mailbox: has_address && (vouched || personal && MICROSOFT_MAIL.contains(&domain(&email))),
        email,
        access: None,
    })
}

/// A free username for an account whose address is not proven, so that it never looks like the real owner's.
fn label(conn: &Connection, provider: &str, email: &str) -> rusqlite::Result<String> {
    let email: String = email.chars().take(80).collect();
    let service = format!("{}{}", provider[..1].to_uppercase(), &provider[1..]);
    let base = format!("{} ({service})", if email.is_empty() { "account" } else { &email });
    let (mut name, mut n) = (base.clone(), 1);
    while accounts::find_user(conn, &name)?.is_some() {
        n += 1;
        name = format!("{base} {n}");
    }
    Ok(name)
}

/// Finds or creates the Asterleo user. The allow list is checked at every sign-in.
pub fn sign_in(conn: &Connection, provider: &str, person: &Person, allowed: &[String]) -> Result<i64, Refused> {
    check_allowed(person, allowed)?;
    let user = |r: &rusqlite::Row| Ok((r.get::<_, i64>(0)?, r.get::<_, bool>(1)?));
    let mut found = conn
        .query_row("SELECT u.id, u.disabled FROM identities i JOIN users u ON u.id = i.user_id WHERE i.provider = ? AND i.subject = ?", params![provider, person.subject], user)
        .optional()?;
    let known = found.is_some();
    // Accounts are joined by address only when the address certainly belongs to this person: the mailbox is run by
    // the provider, or the server administrator has listed the address. Otherwise someone could get at another
    // person's tasks through an address that merely looks right.
    let trusted = person.owns_mailbox || person.verified && allowed.contains(&person.email);
    if !known && trusted {
        found = conn
            .query_row("SELECT id, disabled FROM users WHERE email = ?1 COLLATE NOCASE OR username = ?1 ORDER BY email IS NULL LIMIT 1", [&person.email], user)
            .optional()?;
    }
    let id = match found {
        Some((_, true)) => return Err(refuse("disabled", &person.email)),
        Some((id, false)) => id,
        None if trusted => accounts::create_user(conn, &person.email, None, Some(&person.email))?,
        None => accounts::create_user(conn, &label(conn, provider, &person.email)?, None, None)?,
    };
    if !known {
        conn.execute("INSERT INTO identities (provider, subject, user_id, created_at) VALUES (?, ?, ?, ?)", params![provider, person.subject, id, now_ms()])?;
    }
    if let Some((token, client)) = &person.access {
        conn.execute("UPDATE identities SET refresh_token = ?, client_id = ? WHERE provider = ? AND subject = ?", params![token, client, provider, person.subject])?;
    }
    Ok(id)
}

/// What revoke() needs: refresh tokens and their clients. Read it before the user is deleted.
pub fn access_to_revoke(conn: &Connection, user: i64) -> rusqlite::Result<Vec<(String, String)>> {
    conn.prepare("SELECT refresh_token, client_id FROM identities WHERE user_id = ? AND refresh_token IS NOT NULL AND client_id IS NOT NULL")?
        .query_map([user], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect()
}

/// Withdraws our access to the Apple accounts of a deleted user.
pub fn revoke(config: &Config, access: &[(String, String)]) {
    for (token, client) in access {
        let Some(apple) = &config.apple else { return log!("Apple access was not revoked: Apple sign-in is off") };
        let form = [("client_id", client.as_str()), ("client_secret", &apple.client_secret(client)), ("token", token), ("token_type_hint", "refresh_token")];
        if let Err(e) = post_form(&format!("{}/revoke", apple.address), &form) {
            log!("Apple access was not revoked: {}", e.detail.escape_debug());
        }
    }
}

// ---------- Flow state ----------

pub struct Flow {
    pub provider: &'static str,
    nonce: String,
    verifier: String,
    /// The secret for the browser cookie
    pub browser: String,
    pub app_redirect: String,
    app_state: String,
    pub app_challenge: String,
    pub language: String,
}

/// A user who has signed in, and what the app has to prove to get the token
pub struct Code {
    pub user: i64,
    pub challenge: String,
}

pub fn s256(value: &str) -> String {
    URL_SAFE_NO_PAD.encode(sha256(value))
}

/// One-time secrets with a lifetime. They live in memory: a restart only means signing in again.
pub struct Once<T> {
    life: Duration,
    most: usize,
    kept: Mutex<Kept<T>>,
}

struct Kept<T> {
    items: HashMap<String, (Instant, T)>,
    /// All live equally long, so the oldest ones come first.
    queue: VecDeque<(Instant, String)>,
}

impl<T> Once<T> {
    fn new(seconds: u64, most: usize) -> Once<T> {
        Once { life: Duration::from_secs(seconds), most, kept: Mutex::new(Kept { items: HashMap::new(), queue: VecDeque::new() }) }
    }

    pub fn put(&self, value: T) -> String {
        let (key, now) = (random::<32>(), Instant::now());
        let Kept { items, queue } = &mut *self.kept.lock().unwrap_or_else(|e| e.into_inner());
        while queue.front().is_some_and(|(at, _)| queue.len() >= self.most || now.duration_since(*at) >= self.life) {
            if let Some((_, old)) = queue.pop_front() {
                items.remove(&old);
            }
        }
        items.insert(key.clone(), (now, value));
        queue.push_back((now, key.clone()));
        key
    }

    pub fn take(&self, key: &str) -> Option<T> {
        let (at, value) = self.kept.lock().unwrap_or_else(|e| e.into_inner()).items.remove(key)?;
        (at.elapsed() < self.life).then_some(value)
    }
}

pub fn flows() -> Once<Flow> {
    Once::new(FLOW_SECONDS, MAX_PENDING)
}

pub fn codes() -> Once<Code> {
    Once::new(CODE_SECONDS, MAX_PENDING)
}

fn callback_url(config: &Config, provider: &str) -> String {
    format!("{}/api/oauth/callback/{provider}", config.public_url)
}

pub fn encode(values: &[(&str, &str)]) -> String {
    form_urlencoded::Serializer::new(String::new()).extend_pairs(values).finish()
}

fn is_app(redirect: &str, config: &Config) -> bool {
    let loopback = redirect.strip_prefix("http://127.0.0.1:").and_then(|x| x.strip_suffix('/')).is_some_and(|port| (1..=5).contains(&port.len()) && port.bytes().all(|b| b.is_ascii_digit()));
    loopback || redirect == "asterleo://auth" || !redirect.is_empty() && redirect == config.web_url
}

fn is_word(text: &str, length: std::ops::RangeInclusive<usize>) -> bool {
    length.contains(&text.len()) && text.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

/// Returns the state of a new sign-in and the address of the provider to send the browser to, without that state.
pub fn start(config: &Config, p: &Provider, redirect: &str, app_state: &str, challenge: &str, language: &str) -> Option<(Flow, impl Fn(&str) -> String)> {
    if !is_app(redirect, config) || !is_word(challenge, 43..=43) || !is_word(app_state, 16..=128) {
        return None;
    }
    let flow = Flow {
        provider: p.name,
        nonce: random::<24>(),
        verifier: random::<48>(),
        browser: random::<24>(),
        app_redirect: redirect.into(),
        app_state: app_state.into(),
        app_challenge: challenge.into(),
        language: language.chars().take(10).collect(),
    };
    let (url, back) = (p.authorize_url.clone(), callback_url(config, p.name));
    let (client, nonce, check, apple) = (p.client_id.clone(), flow.nonce.clone(), s256(&flow.verifier), p.name == "apple");
    let address = move |state: &str| {
        let mut query = vec![("client_id", client.as_str()), ("response_type", "code"), ("redirect_uri", &back), ("state", state), ("nonce", &nonce)];
        // Apple sends the address only in a POST request and has no account picker.
        query.extend(if apple { &[("scope", "email"), ("response_mode", "form_post")][..] } else { &[("scope", "openid email profile"), ("code_challenge_method", "S256"), ("prompt", "select_account")] });
        if !apple {
            query.push(("code_challenge", &check));
        }
        format!("{url}?{}", encode(&query))
    };
    Some((flow, address))
}

fn exchange(config: &Config, p: &Provider, code: &str, nonce: &str, extra: &[(&str, &str)]) -> Result<Person, Refused> {
    let secret = match (&config.apple, p.name) {
        (Some(key), "apple") => key.client_secret(&p.client_id),
        _ => p.client_secret.clone(),
    };
    let form = [&[("grant_type", "authorization_code"), ("code", code), ("client_id", &p.client_id), ("client_secret", &secret)], extra].concat();
    let tokens = post_form(&p.token_url, &form)?;
    let mut person = identify(p, &claims(&text(&tokens, "id_token"))?, nonce)?;
    let refresh = text(&tokens, "refresh_token");
    if p.name == "apple" && !refresh.is_empty() {
        person.access = Some((refresh, p.client_id.clone()));
    }
    Ok(person)
}

/// Asks the provider who has signed in. Takes a while.
pub fn finish(config: &Config, p: &Provider, flow: &Flow, code: &str) -> Result<Person, Refused> {
    let back = callback_url(config, p.name);
    let extra = [("redirect_uri", back.as_str()), ("code_verifier", &flow.verifier)];
    exchange(config, p, code, &flow.nonce, if p.name == "apple" { &extra[..1] } else { &extra })
}

/// The iPhone app: Apple puts the SHA-256 of the app's [nonce] into the token.
pub fn finish_native(config: &Config, key: &AppleKey, code: &str, nonce: &str) -> Result<Person, Refused> {
    let mut p = Provider::apple(key.app.clone());
    p.token_url = format!("{}/token", key.address);
    exchange(config, &p, code, &hex(&sha256(nonce)), &[])
}

pub fn app_url(flow: &Flow, name: &str, value: &str) -> String {
    format!("{}?{}", flow.app_redirect, encode(&[(name, value), ("state", &flow.app_state)]))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The server for Cloudflare passes the same cases: cloud/test/identities.ts.
    #[test]
    fn identities() {
        let cases: Vec<Value> = serde_json::from_str(include_str!("../../../tests/identities.json")).unwrap();
        for case in &cases {
            let mut p = match case["provider"].as_str().unwrap() {
                "google" => Provider::google("client".into(), String::new()),
                "apple" => Provider::apple("client".into()),
                _ => Provider::microsoft("client".into(), String::new(), ""),
            };
            p.tenant = text(case, "tenant");
            let got = match identify(&p, &case["claims"], "n") {
                Ok(p) => json!({"person": {"subject": p.subject, "email": p.email, "verified": p.verified, "ownsDomain": p.owns_domain, "ownsMailbox": p.owns_mailbox}}),
                Err(e) => json!({"error": e.code}),
            };
            assert!(got["person"] == case["person"] && got["error"] == case["error"], "{case} {got}");
        }
        assert!(cases.len() > 40);
    }

    #[test]
    fn many_unfinished_sign_ins() {
        let once = Once::new(60, 100);
        let keys: Vec<String> = (0..150).map(|i| once.put(i)).collect();
        assert_eq!((once.take(&keys[0]), once.take(&keys[149]), once.take(&keys[149]), once.kept.lock().unwrap().items.len()), (None, Some(149), None, 99));
        let once = Once::new(0, 100);
        assert!(once.take(&once.put(1)).is_none());
        once.put(2);
        assert_eq!(once.kept.lock().unwrap().items.len(), 1);
    }

    #[test]
    fn addresses_of_apps() {
        let config = Config::new(|n| (n == "ASTERLEO_WEB_URL").then(|| "https://app.example.com".into())).unwrap();
        for (redirect, good) in [
            ("http://127.0.0.1:5555/", true), ("asterleo://auth", true), ("https://app.example.com/", true), ("", false), ("https://evil.com/", false), ("http://127.0.0.1:80@evil.com/", false),
            ("http://127.0.0.1:5555/x", false), ("http://127.0.0.1:/", false), ("http://127.0.0.1:555555/", false), ("javascript:1", false), ("asterleo://auth/x", false), ("https://app.example.com/x", false),
        ] {
            assert_eq!(is_app(redirect, &config), good, "{redirect}");
        }
    }
}
