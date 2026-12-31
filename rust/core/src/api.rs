use crate::rows::{RowExt, number};
use crate::{Keys, Reply, Row, Table, TodoAccess};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::time::Duration;

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum ApiError {
    Offline,
    NotAsterleo,
    /// Passwords and tokens would travel through the internet without protection.
    NotProtected,
    /// The server has to be updated: it does not know this way of syncing yet. `OldApp` is the other way round.
    OldServer,
    OldApp,
    /// The server is at another address now: what it says about that, see `Syncer::follow`.
    Moved(String),
    /// The data of this account is encrypted with a key that is not on this device: it needs the recovery code.
    NeedsKey,
    WrongPassword,
    Unauthorized,
    SignInFailed,
    LimitReached,
    TooManyAttempts,
    TooManyRequests,
    /// A file is not what it was when it was added.
    Damaged,
    DiskFull,
    /// The server let the user sign in with the provider but not into Asterleo: not_allowed, no_email, disabled, failed.
    Refused(String),
    Server(u16),
}

type Result<T> = std::result::Result<T, ApiError>;

#[derive(Clone, PartialEq, Debug)]
pub struct SignIn {
    pub server: String,
    pub username: String,
    pub token: String,
}

#[derive(Clone, Default, PartialEq, Debug)]
pub struct AuthOptions {
    pub providers: Vec<String>,
    pub terms: bool,
    /// None if the server is not set up for the import from Microsoft To Do.
    pub todo: Option<TodoAccess>,
    /// The address of the web version, for links to shared lists. Empty if there is none.
    pub web: String,
}

/// Who asks: a device, or somebody who only has the link to a shared list and knows its word.
#[derive(Clone, Copy)]
pub(crate) enum Who<'a> {
    Token(&'a str),
    Link(&'a str),
}

/// Answers instead of a server: path, body and word -> status and answer, None without a connection
pub(crate) type StandIn = std::sync::Arc<dyn Fn(&str, Option<&Value>, Option<&str>) -> Option<(u16, Value)> + Send + Sync>;

#[derive(Clone)]
pub struct Api {
    pub server: String,
    agent: ureq::Agent,
    pub(crate) stand_in: Option<StandIn>,
}

pub(crate) fn agent() -> ureq::Agent {
    let tls = ureq::tls::TlsConfig::builder().provider(ureq::tls::TlsProvider::NativeTls).root_certs(ureq::tls::RootCerts::PlatformVerifier).build();
    ureq::Agent::config_builder()
        .tls_config(tls)
        .http_status_as_error(false)
        .timeout_connect(Some(Duration::from_secs(10)))
        .timeout_global(Some(Duration::from_secs(30)))
        // A server closes a silent connection after some time.
        .max_idle_age(Duration::from_secs(20))
        .build()
        .into()
}

/// How long a sync waits for an answer. It usually comes at once, so a request that the network has swallowed must not hold up
/// the next one for long. A connection that is only slow gets twice the time after every failure.
mod patience {
    use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
    use std::time::Duration;

    static FACTOR: AtomicU64 = AtomicU64::new(1);

    pub fn time(size: usize) -> Duration {
        Duration::from_millis((6000 + size as u64 / 16) * FACTOR.load(Relaxed))
    }

    pub fn answered() {
        FACTOR.store(1, Relaxed);
    }

    pub fn lost() {
        FACTOR.store((FACTOR.load(Relaxed) * 2).min(8), Relaxed);
    }
}

/// The same as `fetch` for a sync.
fn exchange(agent: &ureq::Agent, address: &str, headers: &[(&str, &str)], text: &str) -> Option<(u16, Vec<u8>)> {
    let request = headers.iter().fold(agent.post(address), |r, (k, v)| r.header(*k, *v)).header("Content-Type", "application/json");
    send(request, text.as_bytes())
}

fn send(request: ureq::RequestBuilder<ureq::typestate::WithBody>, text: &[u8]) -> Option<(u16, Vec<u8>)> {
    let time = Some(patience::time(text.len()));
    // An answer that has begun to come has more time: a page has up to 4 MB.
    let request = request.config().timeout_global(None).timeout_send_body(time).timeout_recv_response(time).timeout_recv_body(Some(Duration::from_secs(300))).build();
    let mut response = match request.send(text) {
        Err(ureq::Error::Timeout(_)) => {
            patience::lost();
            return None;
        }
        r => r.ok()?,
    };
    let data = response.body_mut().with_config().limit(64 << 20).read_to_vec().ok()?;
    patience::answered();
    Some((response.status().as_u16(), data))
}

/// Reads the whole answer; None if there was none.
pub(crate) fn fetch(agent: &ureq::Agent, address: &str, headers: &[(&str, &str)], body: Option<(&str, &str)>) -> Option<(u16, Option<String>, Vec<u8>)> {
    let result = match body {
        Some((kind, text)) => headers.iter().fold(agent.post(address), |r, (k, v)| r.header(*k, *v)).header("Content-Type", kind).send(text),
        None => headers.iter().fold(agent.get(address), |r, (k, v)| r.header(*k, *v)).call(),
    };
    let mut response = result.ok()?;
    let wait = response.headers().get("Retry-After").and_then(|h| h.to_str().ok()).map(Into::into);
    let data = response.body_mut().with_config().limit(64 << 20).read_to_vec().ok()?;
    Some((response.status().as_u16(), wait, data))
}

impl Api {
    pub fn new(server: &str, agent: &ureq::Agent) -> Api {
        Api { server: Self::normalize(server), agent: agent.clone(), stand_in: None }
    }

    pub fn normalize(address: &str) -> String {
        let s = address.trim().trim_end_matches('/');
        if s.is_empty() || s.contains("://") { s.into() } else { format!("https://{s}") }
    }

    /// Whether passwords and tokens may go to this address: over HTTPS, or without it if nobody on the internet can listen in,
    /// that is on this computer, in a private network and in a VPN such as Tailscale.
    pub fn is_protected(server: &str) -> bool {
        let Ok(address) = server.parse::<ureq::http::Uri>() else { return false };
        let host = address.host().unwrap_or("").trim_matches(['[', ']']).trim_end_matches('.').to_lowercase();
        if host.is_empty() || address.scheme_str() != Some("http") {
            return !host.is_empty() && address.scheme_str() == Some("https");
        }
        if let Ok(ip) = host.parse::<std::net::Ipv4Addr>() {
            return ip.is_private() || ip.is_loopback() || ip.is_link_local() || ip.octets()[0] == 100 && ip.octets()[1] & 0xc0 == 64;
        }
        if let Ok(ip) = host.parse::<std::net::Ipv6Addr>() {
            return ip.is_loopback() || ip.is_unique_local() || ip.is_unicast_link_local();
        }
        // A name without a dot belongs to the local network, unless it is a number in disguise.
        host.starts_with(|c: char| c.is_ascii_lowercase()) && !host.contains('.') || [".local", ".lan", ".home.arpa", ".internal", ".ts.net"].iter().any(|x| host.ends_with(x))
    }

    pub(crate) fn call(&self, path: &str, body: Option<Value>, who: Option<Who>) -> Result<Row> {
        if let Some(stand_in) = &self.stand_in {
            let word = if let Some(Who::Link(word)) = who { Some(word) } else { None };
            let (status, reply) = stand_in(path, body.as_ref(), word).ok_or(ApiError::Offline)?;
            return Self::judge(path, status, reply);
        }
        if !self.server.starts_with("http") {
            return Err(ApiError::NotAsterleo);
        }
        if !Self::is_protected(&self.server) {
            return Err(if self.server.starts_with("http://") { ApiError::NotProtected } else { ApiError::NotAsterleo });
        }
        let name = who.map(|w| match w {
            Who::Token(token) => format!("Bearer {token}"),
            Who::Link(word) => format!("Link {word}"),
        });
        let headers: Vec<(&str, &str)> = name.iter().map(|b| ("Authorization", b.as_str())).collect();
        let text = body.map(|b| b.to_string());
        let address = format!("{}/api/{path}", self.server);
        let answer = match &text {
            Some(text) if path == "key" || path.ends_with("sync") => exchange(&self.agent, &address, &headers, text),
            _ => fetch(&self.agent, &address, &headers, text.as_deref().map(|t| ("application/json", t))).map(|(status, _, data)| (status, data)),
        };
        let (status, data) = answer.ok_or(ApiError::Offline)?;
        Self::judge(path, status, serde_json::from_slice(&data).unwrap_or(Value::Null))
    }

    /// Sends a sealed part of a file, or gets it.
    pub(crate) fn part(&self, id: &str, n: u64, token: &str, data: Option<&[u8]>) -> Result<Vec<u8>> {
        if !Self::is_protected(&self.server) {
            return Err(ApiError::NotProtected);
        }
        let (path, token) = (format!("files/{id}/{n}"), format!("Bearer {token}"));
        let address = format!("{}/api/{path}", self.server);
        let answer = match data {
            Some(data) => send(self.agent.put(address).header("Authorization", token).header("Content-Type", "application/octet-stream"), data),
            None => fetch(&self.agent, &address, &[("Authorization", &token)], None).map(|(status, _, data)| (status, data)),
        };
        let (status, data) = answer.ok_or(ApiError::Offline)?;
        if status == 200 {
            return Ok(data);
        }
        Self::judge(&path, status, serde_json::from_slice(&data).unwrap_or(Value::Null)).map(|_| Vec::new())
    }

    fn judge(path: &str, status: u16, reply: Value) -> Result<Row> {
        let Value::Object(reply) = reply else {
            // A proxy answers instead of a server that is being restarted.
            return Err(if (502..=504).contains(&status) { ApiError::Offline } else { ApiError::NotAsterleo });
        };
        if let Some(moved) = reply.get("moved").and_then(Value::as_str).filter(|_| status == 410) {
            return Err(ApiError::Moved(moved.into()));
        }
        Err(match status {
            200 => return Ok(reply),
            401 if path == "login" => ApiError::WrongPassword,
            401 if path == "oauth/token" => ApiError::SignInFailed,
            401 => ApiError::Unauthorized,
            409 if !path.starts_with("files") => ApiError::NeedsKey,
            426 => ApiError::OldApp,
            413 => ApiError::LimitReached,
            429 if path == "login" => ApiError::TooManyAttempts,
            429 => ApiError::TooManyRequests,
            _ => ApiError::Server(status),
        })
    }

    pub fn auth_options(&self) -> Result<AuthOptions> {
        let r = match self.call("auth", None, None) {
            Err(ApiError::Server(404)) => return Ok(AuthOptions::default()), // servers before version 1.1 accept only passwords
            r => r?,
        };
        let providers = r.get("providers").and_then(Value::as_array).ok_or(ApiError::NotAsterleo)?;
        let todo = r.get("todo").and_then(Value::as_object).map(|t| TodoAccess { client: t.text("client").into(), tenant: t.text("tenant").into() });
        Ok(AuthOptions { providers: providers.iter().filter_map(|p| p.as_str().map(Into::into)).collect(), terms: r.flag("terms"), todo, web: r.text("web").into() })
    }

    fn sign_in(&self, path: &str, body: Value) -> Result<SignIn> {
        let r = self.call(path, Some(body), None)?;
        let (token, username) = (r.text("token"), r.text("username"));
        if token.is_empty() || username.is_empty() {
            return Err(ApiError::NotAsterleo);
        }
        Ok(SignIn { server: self.server.clone(), username: username.into(), token: token.into() })
    }

    pub fn login(&self, username: &str, password: &str, device: &str) -> Result<SignIn> {
        self.sign_in("login", json!({"username": username, "password": password, "device_name": device}))
    }

    /// Finishes a sign-in in the browser with the one-time code.
    pub fn exchange(&self, code: &str, verifier: &str, device: &str) -> Result<SignIn> {
        self.sign_in("oauth/token", json!({"code": code, "verifier": verifier, "device_name": device}))
    }

    pub fn sign_out(&self, token: &str, everywhere: bool) -> Result<()> {
        self.call(if everywhere { "logout/all" } else { "logout" }, Some(json!({})), Some(Who::Token(token))).map(drop)
    }

    pub fn delete_account(&self, token: &str) -> Result<()> {
        self.call("account/delete", Some(json!({})), Some(Who::Token(token))).map(drop)
    }

    /// Address that opens the sign-in page of `provider`. All values are safe in an address.
    pub fn start_url(&self, provider: &str, state: &str, challenge: &str, language: &str) -> String {
        format!("{}/api/oauth/start/{provider}?redirect=asterleo%3A%2F%2Fauth&state={state}&challenge={challenge}&lang={language}", self.server)
    }

    /// Tells the server which key this device has made, if it is the first one of the account, and returns the mark of the
    /// key in use. With `replaces` the user starts over because that key is lost: the server deletes all rows.
    pub(crate) fn key(&self, token: &str, check: Option<&str>, replaces: Option<&str>) -> Result<Option<String>> {
        match self.call("key", Some(json!({"check": check, "replaces": replaces})), Some(Who::Token(token))) {
            Err(ApiError::Server(404)) => Err(ApiError::OldServer),
            r => Ok(r?.get("check").and_then(Value::as_str).map(Into::into)),
        }
    }

    /// The rows of the account, or with `list` those of a shared list
    pub(crate) fn sync(&self, list: Option<&str>, keys: &Keys, cursor: &str, changes: &[(Table, Row)], who: Who, check: bool, tell: bool) -> Result<Reply> {
        let (mut names, mut items) = (HashMap::new(), Vec::new());
        for (t, row) in changes {
            let name = keys.name(*t, row.id());
            let mut item = json!({"id": name, "rev": row.rev().max(0), "data": keys.seal(*t, row)});
            let files = if *t == Table::Tasks { crate::files::needed(row) } else { Vec::new() };
            if !files.is_empty() {
                item["files"] = json!(files);
            }
            items.push(item);
            names.insert(name, (*t, row.id().to_string()));
        }
        let path = list.map_or("sync".into(), |id| format!("spaces/{id}/sync"));
        let mut request = json!({"protocol": 3, "key": keys.check, "cursor": cursor, "items": items, "check": check});
        if tell {
            request["tell"] = true.into(); // the phones of the others should hear of it
        }
        let r = self.call(&path, Some(request), Some(who))?;
        let part = |name: &str| r.get(name).and_then(Value::as_object).into_iter().flatten().filter_map(|(k, v)| Some((names.get(k)?.clone(), v)));
        let mut reply = Reply {
            cursor: r.get("cursor").and_then(Value::as_str).ok_or(ApiError::NotAsterleo)?.into(),
            more: r.flag("more"),
            reset: r.flag("reset"),
            now: r.int("now").unwrap_or(0),
            copy: r.int("copy").unwrap_or(0),
            accepted: part("accepted").filter_map(|(row, rev)| Some((row, number(rev)?))).collect(),
            rejected: part("rejected").map(|(row, _)| row).collect(),
            digest: r.get("digest").and_then(Value::as_str).map(Into::into),
            ends: r.text("ends").into(),
            ..Reply::default()
        };
        for x in r.get("items").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object) {
            let rev = x.int("rev").unwrap_or(0);
            // Rows of other tables have no business there.
            let mine = |t: &Table| if list.is_some() { Table::SHARED.contains(t) } else { Table::ACCOUNT.contains(t) };
            if let Some((t, mut row)) = keys.open(x.text("id"), x.text("data")).filter(|(t, _)| mine(t)) {
                row.insert("rev".into(), rev.into());
                reply.items.push((t, row));
            } else if Keys::is_newer(x.text("data")) {
                reply.newer.insert(x.text("id").into(), rev);
            } else {
                reply.damaged.insert(x.text("id").into(), rev);
            }
        }
        Ok(reply)
    }
}
