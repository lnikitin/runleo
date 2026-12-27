//! The HTTP API.

use crate::accounts::{self, Device, RateLimit, Throttle};
use crate::config::Config;
use crate::db::Db;
use crate::live::Hub;
use crate::sso::{self, Code, Flow, Once, Refused};
use crate::spaces::{self, No};
use crate::sync::{self, Outcome};
use crate::{date, files, log, now_ms, pages, random, upkeep};
use axum::body::{Body, Bytes, HttpBody};
use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Extension, Path, Query, State};
use axum::http::header::{self, HeaderMap, HeaderName, HeaderValue};
use axum::http::{Method, Request, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use hyper_util::rt::{TokioIo, TokioTimer};
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::net::TcpListener;
use tokio::sync::Semaphore;
use tokio::task::spawn_blocking;
use tokio::time::timeout;
use tower_service::Service;

/// Longest body of a sync and of everything else
const MAX_BODY: u64 = 8 << 20;
const SMALL_BODY: u64 = 64 << 10;
/// Large requests that a user may send at the same time: changes, and parts of files
const MAX_LARGE: u32 = 3;
const MAX_PARTS: u32 = 6;
/// A device that sends nothing for so long has gone: the apps ask "ping" twice a minute.
const SILENCE: Duration = Duration::from_secs(120);
/// No password leads to it, but looking for one takes as long as with every other.
const NOBODYS_HASH: &str = "scrypt$16384$8$1$AAAAAAAAAAAAAAAAAAAAAA==$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
const WRONG_KEY: &str = "The data is encrypted with another key";

pub struct App {
    config: Arc<Config>,
    db: Arc<Db>,
    hub: Arc<Hub>,
    /// Failures are counted per user, so that one person cannot lock out a whole office behind the same address.
    throttle: Throttle,
    address_throttle: Throttle,
    /// Whatever the address: it can be forged or borrowed
    name_throttle: Throttle,
    /// More sign-ins at once would hold up the requests of everyone else.
    login_slots: Semaphore,
    /// scrypt takes 16 MB per call: without a limit, many sign-ins at once would use up the memory.
    scrypt_slots: Semaphore,
    /// Questions to Google, Microsoft and Apple may take seconds.
    provider_slots: Semaphore,
    requests: RateLimit<i64>,
    /// Parts of files, per user
    parts: RateLimit<i64>,
    /// Of people without an account who look at a shared list, per address
    visits: RateLimit<String>,
    /// Per address; mobile networks put many people behind one
    starts: RateLimit<String>,
    /// Large requests that are being received, per user and whether they are parts of files
    large: Mutex<HashMap<(i64, bool), u32>>,
    flows: Once<Flow>,
    codes: Once<Code>,
}

type Shared = State<Arc<App>>;

/// The address of the caller, as the limits count it
#[derive(Clone)]
struct Visitor(String);

// ---------- Refusals ----------

#[derive(Debug)]
struct Refusal {
    status: StatusCode,
    detail: String,
    /// Something that an app has to know
    more: Option<(&'static str, Value)>,
    retry_after: Option<&'static str>,
}

fn refuse(status: StatusCode, detail: impl Into<String>) -> Refusal {
    Refusal { status, detail: detail.into(), more: None, retry_after: None }
}

fn wait(seconds: &'static str) -> Refusal {
    Refusal { retry_after: Some(seconds), ..refuse(StatusCode::TOO_MANY_REQUESTS, "Too many requests") }
}

fn signed_out() -> Refusal {
    refuse(StatusCode::UNAUTHORIZED, "Sign-in required")
}

/// Names the wrong field without repeating what was in it.
fn wrong(field: &str) -> Refusal {
    refuse(StatusCode::UNPROCESSABLE_ENTITY, if field.is_empty() { "Wrong request".into() } else { format!("Wrong request: {field}") })
}

impl IntoResponse for Refusal {
    fn into_response(self) -> Response {
        let mut body = json!({"detail": self.detail});
        if let Some((name, value)) = self.more {
            body[name] = value;
        }
        let mut r = (self.status, Json(body)).into_response();
        if let Some(seconds) = self.retry_after {
            r.headers_mut().insert(header::RETRY_AFTER, HeaderValue::from_static(seconds));
        }
        r
    }
}

impl From<rusqlite::Error> for Refusal {
    fn from(e: rusqlite::Error) -> Self {
        log!("Database: {e}");
        refuse(StatusCode::INTERNAL_SERVER_ERROR, "Internal error")
    }
}

impl From<No> for Refusal {
    fn from(no: No) -> Self {
        match no {
            No::Unknown => refuse(StatusCode::NOT_FOUND, "Not Found"),
            No::Gone => refuse(StatusCode::GONE, "This list is not shared any more"),
            No::Forbidden => refuse(StatusCode::FORBIDDEN, "The link is off"),
            No::Taken => refuse(StatusCode::CONFLICT, WRONG_KEY),
            No::Full => refuse(StatusCode::INSUFFICIENT_STORAGE, "Too many members or shared lists"),
            No::Database(e) => e.into(),
        }
    }
}

type Answer<T = Response> = Result<T, Refusal>;

// ---------- Reading requests ----------

fn bearer(headers: &HeaderMap) -> Answer<String> {
    let value = headers.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).unwrap_or("");
    match value.split_once(' ') {
        Some((scheme, token)) if scheme.eq_ignore_ascii_case("bearer") && !token.is_empty() => Ok(token.into()),
        _ => Err(signed_out()),
    }
}

fn header<'a>(headers: &'a HeaderMap, name: &HeaderName) -> &'a str {
    headers.get(name).and_then(|v| v.to_str().ok()).unwrap_or("")
}

/// The body is not longer than its length says, and that has been checked in front(). Whoever sends it bit by bit does not
/// get to hold on to the connection for ever.
async fn read(mut body: Body) -> Answer<Vec<u8>> {
    let length = body.size_hint().lower().min(MAX_BODY);
    let all = async {
        let mut all = Vec::with_capacity(length as usize);
        loop {
            match std::future::poll_fn(|cx| Pin::new(&mut body).poll_frame(cx)).await {
                None => return Ok(all),
                Some(Err(_)) => return Err(refuse(StatusCode::BAD_REQUEST, "The connection has broken off")),
                Some(Ok(frame)) => all.extend_from_slice(&frame.into_data().unwrap_or_default()),
            }
        }
    };
    let patience = Duration::from_secs(if length > SMALL_BODY { 600 } else { 30 });
    timeout(patience, all).await.unwrap_or_else(|_| Err(refuse(StatusCode::REQUEST_TIMEOUT, "The request does not end")))
}

/// The fields of a small request
struct Fields(Map<String, Value>);

impl Fields {
    async fn read(body: Body) -> Answer<Fields> {
        match serde_json::from_slice(&read(body).await?) {
            Ok(Value::Object(m)) => Ok(Fields(m)),
            _ => Err(wrong("")),
        }
    }

    fn optional(&self, name: &str, longest: usize) -> Answer<Option<&str>> {
        match self.0.get(name) {
            None | Some(Value::Null) => Ok(None),
            Some(Value::String(s)) if s.chars().count() <= longest => Ok(Some(s)),
            _ => Err(wrong(name)),
        }
    }

    fn text(&self, name: &str, longest: usize) -> Answer<&str> {
        self.optional(name, longest)?.ok_or_else(|| wrong(name))
    }

    fn mark(&self, name: &str) -> Answer<&str> {
        self.text(name, 32).and_then(|x| if is_hex(x) { Ok(x) } else { Err(wrong(name)) })
    }

    /// The key of a shared list, as a device names it
    fn key(&self) -> Answer<(String, i64, String)> {
        let epoch = self.0.get("epoch").and_then(Value::as_i64).filter(|n| (1..1 << 53).contains(n)).ok_or_else(|| wrong("epoch"))?;
        Ok((self.mark("key")?.into(), epoch, self.mark("word")?.into()))
    }
}

// ---------- The server ----------

impl App {
    /// The rows that come with a request about a shared list
    fn first(&self, fields: &Fields) -> Answer<spaces::First> {
        let rows: Vec<sync::Item> = fields.0.get("items").and_then(|x| serde_json::from_value(x.clone()).ok()).ok_or_else(|| wrong("items"))?;
        if rows.is_empty() || rows.len() > 100 || rows.iter().any(|x| flaw(x).is_some()) {
            return Err(wrong("items"));
        }
        Ok(spaces::First { rows, limits: self.config.limits.sync.clone() })
    }

    pub fn new(config: Arc<Config>, db: Arc<Db>) -> App {
        App {
            hub: Arc::default(),
            throttle: Throttle::new(10, 900),
            address_throttle: Throttle::new(100, 900),
            name_throttle: Throttle::new(100, 3600),
            login_slots: Semaphore::new(8),
            scrypt_slots: Semaphore::new(2),
            provider_slots: Semaphore::new(16),
            requests: RateLimit::new(config.limits.requests, 60),
            parts: RateLimit::new(1200, 60),
            visits: RateLimit::new(300, 60),
            starts: RateLimit::new(100, 600),
            large: Mutex::default(),
            flows: sso::flows(),
            codes: sso::codes(),
            config,
            db,
        }
    }

    /// Notes from time to time that the device is in use.
    fn note(self: &Arc<Self>, device: Device, token: &str) {
        if device.unseen {
            let (db, token) = (self.db.clone(), token.to_owned());
            tokio::spawn(async move { db.write(move |t| accounts::seen(t, &token)).await });
        }
    }

    /// Tells everybody who has the list open. After [rev] 0 it is not there any more.
    fn told(&self, store: i64, name: &str, users: &[i64], rev: i64) {
        users.iter().for_each(|u| self.hub.told(*u, name, rev));
        if rev == 0 { self.hub.doubt(-store) } else { self.hub.changed(-store, rev) }
    }

    async fn device(self: &Arc<Self>, headers: &HeaderMap) -> Answer<(i64, String)> {
        let token = bearer(headers)?;
        let t = token.clone();
        let device = self.db.read(move |c| Ok::<_, Refusal>(accounts::device(c, &t)?)).await?.ok_or_else(signed_out)?;
        self.note(device, &token);
        Ok((device.user, token))
    }

    async fn new_token(self: &Arc<Self>, user: i64, device_name: &str) -> Answer {
        let (name, devices) = (device_name.to_owned(), self.config.limits.devices);
        let (token, username) = self
            .db
            .write(move |t| {
                let username: String = t.query_row("SELECT username FROM users WHERE id = ? AND NOT disabled", [user], |r| r.get(0)).map_err(|_| refuse(StatusCode::UNAUTHORIZED, "The user is disabled"))?;
                Ok::<_, Refusal>((accounts::issue_token(t, user, &name, devices)?, username))
            })
            .await?;
        Ok(Json(json!({"token": token, "username": username})).into_response())
    }
}

/// A place among the large requests of a user
struct Large(Arc<App>, (i64, bool));

impl Large {
    fn begin(app: &Arc<App>, user: i64, part: bool) -> Answer<Large> {
        let mut all = app.large.lock().unwrap_or_else(|e| e.into_inner());
        let n = all.entry((user, part)).or_insert(0);
        if *n >= if part { MAX_PARTS } else { MAX_LARGE } {
            return Err(wait(if part { "1" } else { "5" }));
        }
        *n += 1;
        Ok(Large(app.clone(), (user, part)))
    }
}

impl Drop for Large {
    fn drop(&mut self) {
        let mut all = self.0.large.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(n) = all.get_mut(&self.1) {
            *n -= 1;
            if *n == 0 {
                all.remove(&self.1);
            }
        }
    }
}

pub fn router(app: Arc<App>) -> Router {
    Router::new()
        .route("/api/health", get(health))
        .route("/api/login", post(login))
        .route("/api/auth", get(auth_options))
        .route("/api/oauth/start/{provider}", get(oauth_start))
        .route("/api/oauth/callback/{provider}", get(oauth_callback))
        .route("/api/oauth/callback/apple", get(oauth_callback).post(oauth_callback_apple))
        .route("/api/oauth/token", post(oauth_token))
        .route("/api/oauth/apple", post(oauth_apple))
        .route("/api/logout", post(logout))
        .route("/api/logout/all", post(logout_all))
        .route("/api/account/delete", post(delete_account))
        .route("/api/key", post(key))
        .route("/api/sync", post(do_sync))
        .route("/api/live", get(live))
        .route("/api/files", get(file_room))
        .route("/api/files/{id}", post(file_create))
        .route("/api/files/{id}/delete", post(file_give_up))
        .route("/api/files/{id}/{n}", put(file_put).get(file_get))
        .route("/api/spaces", post(space_create))
        .route("/api/spaces/{name}", get(space_info))
        .route("/api/spaces/{name}/join", post(space_join))
        .route("/api/spaces/{name}/key", post(space_key))
        .route("/api/spaces/{name}/open", post(space_open))
        .route("/api/spaces/{name}/leave", post(space_leave))
        .route("/api/spaces/{name}/sync", post(space_sync))
        .route("/api/spaces/{name}/live", get(space_live))
        .route("/app", get(|| async { (StatusCode::PERMANENT_REDIRECT, [(header::LOCATION, "/app/")]) }))
        .route("/app/", get(web_home))
        .route("/app/{*name}", get(web))
        .route("/", get(page))
        .route("/privacy", get(page))
        .route("/terms", get(page))
        .route("/delete-account", get(page))
        .fallback(|| async { refuse(StatusCode::NOT_FOUND, "Not Found") })
        .method_not_allowed_fallback(|| async { refuse(StatusCode::METHOD_NOT_ALLOWED, "Method Not Allowed") })
        .with_state(app)
}

/// What every request passes: limits, the rights of the web version, headers that keep a browser from doing more with an answer
/// than it is meant for, and the log.
async fn front(app: Arc<App>, mut router: Router, peer: SocketAddr, mut request: Request<Body>) -> Response {
    let config = &app.config;
    let forwarded: Vec<&str> = request.headers().get_all("x-forwarded-for").iter().filter_map(|v| v.to_str().ok()).collect();
    let visitor = config.proxies.visitor(peer.ip(), &forwarded.join(","));
    let (method, path) = (request.method().clone(), request.uri().path().to_owned());
    // Lets the pages of the web version, and nobody else's, talk to the server from another site.
    let origin = pages::origin(&config.web_url).filter(|o| header(request.headers(), &header::ORIGIN) == o);

    let length = header(request.headers(), &header::CONTENT_LENGTH);
    let longest = match &path {
        p if p == "/api/sync" || p.starts_with("/api/spaces/") && p.ends_with("/sync") => MAX_BODY,
        p if p.starts_with("/api/files/") && method == Method::PUT => (files::PART + files::SEAL) as u64,
        _ => SMALL_BODY,
    };
    let known = !length.is_empty() && length.bytes().all(|b| b.is_ascii_digit());
    let mut response = if origin.is_some() && method == Method::OPTIONS {
        let allow = [("Access-Control-Allow-Methods", "GET, POST, PUT"), ("Access-Control-Allow-Headers", "authorization, content-type"), ("Access-Control-Max-Age", "86400")];
        (StatusCode::NO_CONTENT, allow).into_response()
    } else if [Method::POST, Method::PUT, Method::PATCH].contains(&method) && !(known && length.parse::<u64>().is_ok_and(|n| n <= longest)) {
        refuse(if known { StatusCode::PAYLOAD_TOO_LARGE } else { StatusCode::LENGTH_REQUIRED }, "Request too large").into_response()
    } else if !config.moved.is_empty() && path.starts_with("/api/") && path != "/api/health" {
        // Nothing that comes here would ever get to the devices that have gone over already.
        Refusal { more: Some(("moved", config.moved.clone().into())), ..refuse(StatusCode::GONE, "The server has moved") }.into_response()
    } else {
        request.extensions_mut().insert(Visitor(visitor.clone()));
        router.call(request).await.unwrap_or_else(|e| match e {})
    };

    let headers = response.headers_mut();
    let mut add = |name: &'static str, value: &str| {
        if let (false, Ok(v)) = (headers.contains_key(name), HeaderValue::from_str(value)) {
            headers.insert(name, v);
        }
    };
    add("x-content-type-options", "nosniff");
    add("referrer-policy", "no-referrer");
    add("content-security-policy", "default-src 'none'; frame-ancestors 'none'");
    if config.https() {
        add("strict-transport-security", "max-age=31536000");
    }
    if let Some(origin) = origin {
        add("access-control-allow-origin", &origin);
        add("vary", "Origin");
    }
    if path != "/api/health" {
        log!("{visitor} \"{method} {path}\" {}", response.status().as_u16());
    }
    response
}

/// Serves until [stop] is over, and then lets the requests that have begun come to their end.
pub async fn serve(listener: TcpListener, app: Arc<App>, stop: impl Future<Output = ()>) {
    let router = router(app.clone());
    let mut server = hyper::server::conn::http1::Builder::new();
    // Nobody may keep a connection for themselves by never finishing a request.
    server.timer(TokioTimer::new()).header_read_timeout(Duration::from_secs(60)).max_buf_size(64 << 10);
    // Every connection holds one end of this: it hears that the server stops, and the server when the last one is gone.
    let stopping = tokio::sync::watch::Sender::new(());
    let mut stop = std::pin::pin!(stop);
    loop {
        let (stream, peer) = tokio::select! {
            () = &mut stop => break,
            accepted = listener.accept() => match accepted {
                Ok(x) => x,
                Err(e) => {
                    // Too many open files, or the caller has given up. The others go on.
                    log!("A connection was not accepted: {e}");
                    tokio::time::sleep(Duration::from_millis(100)).await;
                    continue;
                }
            },
        };
        let _ = stream.set_nodelay(true);
        let (app, router) = (app.clone(), router.clone());
        let service = hyper::service::service_fn(move |request: Request<hyper::body::Incoming>| {
            let answer = front(app.clone(), router.clone(), peer, request.map(Body::new));
            async move { Ok::<_, std::convert::Infallible>(answer.await) }
        });
        let connection = server.serve_connection(TokioIo::new(stream), service).with_upgrades();
        let mut stopping = stopping.subscribe();
        tokio::spawn(async move {
            let mut connection = std::pin::pin!(connection);
            // Whoever hangs up in the middle is no reason for an entry in the log.
            tokio::select! {
                _ = &mut connection => return,
                _ = stopping.changed() => connection.as_mut().graceful_shutdown(),
            }
            let _ = connection.await;
        });
    }
    drop(listener);
    let _ = stopping.send(());
    let _ = timeout(Duration::from_secs(5), stopping.closed()).await;
}

// ---------- Pages ----------

async fn health() -> Json<Value> {
    Json(json!({"app": "asterleo", "version": env!("CARGO_PKG_VERSION")}))
}

fn html(status: StatusCode, nonce: &str, text: String) -> Response {
    (status, [(header::CONTENT_TYPE, "text/html; charset=utf-8".to_owned()), (header::CONTENT_SECURITY_POLICY, pages::policy(nonce))], text).into_response()
}

async fn page(State(app): Shared, request: Request<Body>) -> Answer {
    let page = app.config.pages.as_ref().and_then(|p| p.get(request.uri().path())).ok_or_else(|| refuse(StatusCode::NOT_FOUND, "Not Found"))?;
    Ok(html(StatusCode::OK, &random::<16>(), page.clone()))
}

async fn web_home(app: Shared, headers: HeaderMap) -> Answer {
    web(app, Path("index.html".into()), headers).await
}

/// The web version on the same server, for those who run their own.
async fn web(State(app): Shared, Path(name): Path<String>, headers: HeaderMap) -> Answer {
    let folder = app.config.web_files.clone();
    let known = header(&headers, &header::IF_NONE_MATCH).to_owned();
    spawn_blocking(move || web_file(folder, &name, &known)).await.ok().flatten().ok_or_else(|| refuse(StatusCode::NOT_FOUND, "Not Found"))
}

fn web_file(folder: Option<PathBuf>, name: &str, known: &str) -> Option<Response> {
    let folder = folder?.canonicalize().ok()?;
    let file = folder.join(name).canonicalize().ok()?;
    if !file.starts_with(&folder) || !file.is_file() || ["_headers", "headers.json"].contains(&file.file_name()?.to_str()?) {
        return None;
    }
    let about = file.metadata().ok()?;
    let changed = about.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?.as_nanos();
    let tag = format!("\"{changed:x}-{:x}\"", about.len());
    let kind = match file.extension().and_then(|x| x.to_str()).unwrap_or("") {
        "html" => "text/html; charset=utf-8",
        "js" => "text/javascript; charset=utf-8",
        "css" => "text/css; charset=utf-8",
        "webmanifest" => "application/manifest+json",
        "json" => "application/json",
        "svg" => "image/svg+xml",
        "png" => "image/png",
        "webp" => "image/webp",
        "ico" => "image/x-icon",
        "txt" => "text/plain; charset=utf-8",
        "woff2" => "font/woff2",
        _ => "application/octet-stream",
    };
    let same = known == tag;
    let mut response = if same { StatusCode::NOT_MODIFIED.into_response() } else { std::fs::read(&file).ok()?.into_response() };
    let own: Map<String, Value> = serde_json::from_slice(&std::fs::read(folder.join("headers.json")).ok()?).ok()?;
    let own = own.iter().filter_map(|(k, v)| Some((k.as_str(), v.as_str()?)));
    for (name, value) in own.chain([("content-type", kind), ("cache-control", "no-cache"), ("etag", &tag)]) {
        response.headers_mut().insert(HeaderName::try_from(name).ok()?, HeaderValue::from_str(value).ok()?);
    }
    Some(response)
}

// ---------- Sign-in with a password ----------

async fn login(State(app): Shared, Extension(Visitor(address)): Extension<Visitor>, body: Body) -> Answer {
    let fields = Fields::read(body).await?;
    let (username, password) = (fields.text("username", 100)?.trim().to_owned(), fields.text("password", 1000)?.to_owned());
    let device_name = fields.optional("device_name", 1000)?.unwrap_or("");
    let name = username.to_lowercase();
    let key = format!("{address} {name}");
    let _slot = app.login_slots.try_acquire().map_err(|_| refuse(StatusCode::TOO_MANY_REQUESTS, "Too many people are signing in, try again in a minute"))?;
    if !(app.throttle.attempt(&key) && app.address_throttle.attempt(&address) && app.name_throttle.attempt(&name)) {
        return Err(refuse(StatusCode::TOO_MANY_REQUESTS, "Too many attempts, try again in 15 minutes"));
    }
    let user = app.db.read(move |c| Ok::<_, Refusal>(accounts::find_user(c, &username)?)).await?;
    // Somebody without a password takes as long as everybody else.
    let stored = user.as_ref().map(|u| u.password_hash.clone()).filter(|h| !h.is_empty()).unwrap_or(NOBODYS_HASH.into());
    let slot = app.scrypt_slots.acquire().await;
    let right = spawn_blocking(move || accounts::verify_password(&password, &stored)).await.unwrap_or(false);
    drop(slot);
    let user = user.filter(|u| right && !u.disabled && !u.password_hash.is_empty()).ok_or_else(|| refuse(StatusCode::UNAUTHORIZED, "Wrong username or password"))?;
    app.throttle.succeeded(&key, true);
    app.address_throttle.succeeded(&address, false);
    app.name_throttle.succeeded(&name, false);
    app.new_token(user.id, device_name).await
}

// ---------- Sign-in with Google, Microsoft or Apple ----------

/// Which sign-in buttons the app should show, whether there are terms to accept, how to import from Microsoft To Do, and where the
/// links to shared lists lead.
async fn auth_options(State(app): Shared) -> Json<Value> {
    let c = &app.config;
    // With this app registration the apps ask Microsoft for the lists in To Do. They do it themselves: neither the
    // permission nor the tasks pass through this server.
    let todo = c.todo_import.as_ref().map(|(client, tenant)| json!({"client": client, "tenant": tenant}));
    Json(json!({"providers": c.providers.iter().map(|p| p.name).collect::<Vec<_>>(), "apple": c.apple.is_some(), "terms": c.pages.is_some(), "todo": todo, "web": c.web_url, "protocols": protocols(c)}))
}

fn private(mut response: Response) -> Response {
    response.headers_mut().insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

fn redirect(url: &str) -> Response {
    (StatusCode::FOUND, [(header::LOCATION, url)]).into_response()
}

fn cookie_name(state: &str) -> String {
    format!("asterleo_{}", state.chars().take(16).collect::<String>())
}

async fn oauth_start(State(app): Shared, Path(provider): Path<String>, Extension(Visitor(address)): Extension<Visitor>, Query(q): Query<HashMap<String, String>>) -> Answer {
    if !app.starts.allow(address) {
        return Err(refuse(StatusCode::TOO_MANY_REQUESTS, "Too many sign-ins from this network, try again in 10 minutes"));
    }
    let p = app.config.providers.iter().find(|p| p.name == provider).ok_or_else(|| refuse(StatusCode::NOT_FOUND, "This sign-in method is off"))?;
    let part = |name: &str| q.get(name).map_or("", |x| x.as_str());
    let language = Some(part("lang")).filter(|x| !x.is_empty()).unwrap_or("en");
    let (flow, address) = sso::start(&app.config, p, part("redirect"), part("state"), part("challenge"), language).ok_or_else(|| refuse(StatusCode::BAD_REQUEST, "bad request"))?;
    let browser = flow.browser.clone();
    let state = app.flows.put(flow);
    let mut response = redirect(&address(&state));
    // Ties the sign-in to this browser: the callback address does not work in anyone else's.
    let cookie = format!(
        "{}={browser}; HttpOnly; Max-Age={}; Path=/api/oauth; SameSite={}{}",
        cookie_name(&state),
        sso::FLOW_SECONDS,
        if p.name == "apple" { "none" } else { "lax" }, // Apple returns with a POST request from its own site
        if app.config.https() { "; Secure" } else { "" }
    );
    response.headers_mut().insert(header::SET_COOKIE, HeaderValue::from_str(&cookie).map_err(|_| wrong("state"))?);
    Ok(private(response))
}

async fn oauth_callback(State(app): Shared, Path(provider): Path<HashMap<String, String>>, Query(q): Query<HashMap<String, String>>, headers: HeaderMap) -> Answer {
    finish(app, provider.get("provider").map_or("apple", |x| x), q, headers).await
}

async fn oauth_callback_apple(State(app): Shared, headers: HeaderMap, body: Body) -> Answer {
    let form = form_urlencoded::parse(&read(body).await?).into_owned().collect();
    finish(app, "apple", form, headers).await
}

async fn finish(app: Arc<App>, provider: &str, q: HashMap<String, String>, headers: HeaderMap) -> Answer {
    let part = |name: &str| q.get(name).cloned().unwrap_or_default();
    let (state, code, error) = (part("state"), part("code"), part("error"));
    let cookie = cookie_name(&state);
    let cookies = headers.get_all(header::COOKIE).iter().filter_map(|v| v.to_str().ok()).flat_map(|v| v.split(';')).filter_map(|c| c.trim().split_once('='));
    let browser: Option<String> = cookies.filter(|(n, _)| *n == cookie).map(|(_, v)| v.trim_matches('"').to_owned()).next();
    let p = app.config.providers.iter().find(|p| p.name == provider).cloned();
    let (Some(flow), Some(p)) = (app.flows.take(&state).filter(|f| f.provider == provider && browser.as_ref() == Some(&f.browser)), p) else {
        let nonce = random::<16>();
        let language: String = header(&headers, &header::ACCEPT_LANGUAGE).chars().take(2).collect();
        return Ok(private(html(StatusCode::BAD_REQUEST, &nonce, pages::end_of_sign_in(&language, None, &nonce))));
    };
    let flow = Arc::new(flow);
    let result = if !error.is_empty() || code.is_empty() {
        let cancelled = ["access_denied", "user_cancelled_authorize"].contains(&error.as_str());
        Err(Refused { code: if cancelled { "cancelled" } else { "failed" }, detail: format!("provider error: {}", error.chars().take(100).collect::<String>()) })
    } else {
        let (config, flow) = (app.config.clone(), flow.clone());
        who(&app, p.name, move || sso::finish(&config, &p, &flow, &code)).await
    };
    let url = match result {
        Ok(user) => sso::app_url(&flow, "code", &app.codes.put(Code { user, challenge: flow.app_challenge.clone() })),
        Err(e) => {
            log!("{provider} sign-in refused ({}): {}", e.code, e.detail.escape_debug());
            sso::app_url(&flow, "error", e.code)
        }
    };
    let mut response = if url.starts_with("http") {
        redirect(&url)
    } else {
        let nonce = random::<16>();
        html(StatusCode::OK, &nonce, pages::end_of_sign_in(&flow.language, Some(&url), &nonce))
    };
    if let Ok(gone) = HeaderValue::from_str(&format!("{cookie}=\"\"; Max-Age=0; Path=/api/oauth; SameSite=lax")) {
        response.headers_mut().insert(header::SET_COOKIE, gone);
    }
    Ok(private(response))
}

/// [ask] asks the provider who has signed in. Returns their account, which is created if it is allowed and not there yet.
async fn who(app: &Arc<App>, provider: &'static str, ask: impl FnOnce() -> Result<sso::Person, Refused> + Send + 'static) -> Result<i64, Refused> {
    let slot = app.provider_slots.acquire().await;
    let person = spawn_blocking(ask).await.unwrap_or_else(|_| Err(Refused { code: "failed", detail: "the program has a mistake here".into() }))?;
    drop(slot);
    let config = app.config.clone();
    app.db.write(move |t| sso::sign_in(t, provider, &person, &config.allowed)).await
}

async fn oauth_token(State(app): Shared, body: Body) -> Answer {
    let fields = Fields::read(body).await?;
    let (code, verifier, device_name) = (fields.text("code", 200)?, fields.text("verifier", 200)?, fields.optional("device_name", 1000)?.unwrap_or(""));
    let found = app.codes.take(code).filter(|c| c.challenge == sso::s256(verifier));
    let code = found.ok_or_else(|| refuse(StatusCode::UNAUTHORIZED, "The sign-in code is invalid or has expired"))?;
    app.new_token(code.user, device_name).await
}

/// Sign in with Apple on an iPhone, where the system itself asks the user.
async fn oauth_apple(State(app): Shared, Extension(Visitor(address)): Extension<Visitor>, body: Body) -> Answer {
    let fields = Fields::read(body).await?;
    let (code, nonce, device_name) = (fields.text("code", 2000)?.to_owned(), fields.text("nonce", 200)?.to_owned(), fields.optional("device_name", 1000)?.unwrap_or(""));
    if nonce.chars().count() < 20 {
        return Err(wrong("nonce"));
    }
    if !app.starts.allow(address) {
        return Err(refuse(StatusCode::TOO_MANY_REQUESTS, "Too many sign-ins from this network, try again in 10 minutes"));
    }
    if app.config.apple.is_none() {
        return Err(refuse(StatusCode::NOT_FOUND, "This sign-in method is off"));
    }
    let config = app.config.clone();
    let ask = move || config.apple.as_ref().map_or_else(|| unreachable!("checked before"), |key| sso::finish_native(&config, key, &code, &nonce));
    let user = who(&app, "apple", ask).await.map_err(|e| {
        log!("apple sign-in refused ({}): {}", e.code, e.detail.escape_debug());
        refuse(StatusCode::FORBIDDEN, e.code)
    })?;
    app.new_token(user, device_name).await
}

// ---------- The account ----------

fn done() -> Response {
    Json(json!({"ok": true})).into_response()
}

async fn logout(State(app): Shared, headers: HeaderMap) -> Answer {
    let (token, hub) = (bearer(&headers)?, app.hub.clone());
    if let Some(user) = app.db.write(move |t| Ok::<_, Refusal>(accounts::revoke_token(t, &token)?)).await? {
        // The app closes its live connection itself as soon as it has this answer. If it does not, that is done here.
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs(3)).await;
            hub.doubt(user);
        });
    }
    Ok(done())
}

async fn logout_all(State(app): Shared, headers: HeaderMap) -> Answer {
    let ((user, _), hub) = (app.device(&headers).await?, app.hub.clone());
    app.db.write_then(move |t| Ok::<_, Refusal>(accounts::sign_out_everywhere(t, user)?), move |()| hub.doubt(user)).await?;
    Ok(done())
}

async fn delete_account(State(app): Shared, headers: HeaderMap) -> Answer {
    let ((user, _), hub) = (app.device(&headers).await?, app.hub.clone());
    let access = app
        .db
        .write_then(
            move |t| {
                let access = sso::access_to_revoke(t, user)?;
                spaces::forget(t, user)?;
                files::forget(t, user)?;
                t.execute("DELETE FROM users WHERE id = ?", [user])?;
                Ok::<_, Refusal>(access)
            },
            move |access| {
                hub.doubt(user);
                access
            },
        )
        .await?;
    app.sweep();
    if !access.is_empty() {
        let config = app.config.clone();
        spawn_blocking(move || sso::revoke(&config, &access));
    }
    Ok(done())
}

fn is_hex(text: &str) -> bool {
    text.len() == 32 && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Which key the rows of the user are encrypted with. The first device sets it, see sync::key.
async fn key(State(app): Shared, headers: HeaderMap, body: Body) -> Answer {
    let ((user, token), fields) = (app.device(&headers).await?, Fields::read(body).await?);
    let (check, replaces) = (fields.optional("check", 32)?.map(str::to_owned), fields.optional("replaces", 100)?.map(str::to_owned));
    if check.as_ref().is_some_and(|c| !is_hex(c)) {
        return Err(wrong("check"));
    }
    let hub = app.hub.clone();
    let body = move |t: &rusqlite::Transaction| {
        let store = accounts::device(t, &token)?.ok_or_else(signed_out)?.store;
        Ok::<_, Refusal>(sync::key(t, store, check.as_deref(), replaces.as_deref())?)
    };
    let check = app
        .db
        .write_then(body, move |(check, news)| {
            if news.is_some() {
                hub.doubt(user);
            }
            check
        })
        .await?;
    Ok(Json(json!({"check": check})).into_response())
}

// ---------- Sync ----------

/// The versions of the protocol that this server speaks today
fn protocols(config: &Config) -> Vec<i64> {
    let today = date(now_ms());
    sync::PROTOCOLS.into_iter().filter(|p| !config.ends.iter().any(|(n, last)| n == p && *last < today)).collect()
}

fn parse(text: &[u8], protocols: &[i64]) -> Answer<sync::Request> {
    #[derive(Deserialize)]
    struct Version {
        #[serde(default)]
        protocol: i64,
    }
    // Older versions sent the data without encryption, and in another form.
    let version: Version = serde_json::from_slice(text).map_err(|_| wrong(""))?;
    if !protocols.contains(&version.protocol) {
        return Err(Refusal { more: Some(("protocols", json!(protocols))), ..refuse(StatusCode::UPGRADE_REQUIRED, "Update the app") });
    }
    let r: sync::Request = serde_json::from_slice(text).map_err(|_| wrong("items"))?;
    if r.key.chars().count() > 100 || r.cursor.chars().count() > 100 {
        return Err(wrong(if r.key.len() > 100 { "key" } else { "cursor" }));
    }
    if r.items.len() > 1000 {
        return Err(wrong("items"));
    }
    match r.items.iter().enumerate().find_map(|(n, x)| Some((n, flaw(x)?))) {
        Some((n, field)) => Err(wrong(&format!("items.{n}.{field}"))),
        None => Ok(r),
    }
}

/// The field of a row that cannot be right
fn flaw(x: &sync::Item) -> Option<&'static str> {
    let is_data = |b: u8| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'=');
    match x {
        x if !is_hex(&x.id) => Some("id"),
        x if !(0..1 << 53).contains(&x.rev) => Some("rev"),
        x if !x.data.bytes().all(is_data) => Some("data"),
        x if x.files.len() > files::MANY || !x.files.iter().all(|f| is_hex(f)) => Some("files"),
        _ => None,
    }
}

/// Who asks: a device, or somebody who only has the link to a shared list.
#[derive(Clone)]
enum Who {
    Device(String),
    Visitor { word: String, address: String },
}

impl Who {
    fn new(headers: &HeaderMap, address: String) -> Answer<Who> {
        match header(headers, &header::AUTHORIZATION).split_once(' ') {
            Some((scheme, word)) if scheme.eq_ignore_ascii_case("link") => Ok(Who::Visitor { word: word.into(), address }),
            _ => Ok(Who::Device(bearer(headers)?)),
        }
    }
}

struct Synced {
    device: Option<Device>,
    store: i64,
    /// Whose devices want to hear of the change
    users: Vec<i64>,
    reply: Box<sync::Reply>,
}

/// None if the request has to be repeated in a transaction that may write
fn answer(app: &App, t: &rusqlite::Transaction, who: &Who, space: Option<&str>, r: &sync::Request, writing: bool) -> Answer<Option<Synced>> {
    let (device, store, user) = match who {
        Who::Device(token) => {
            let device = accounts::device(t, token)?.ok_or_else(signed_out)?;
            if !app.requests.allow(device.user) {
                return Err(wait("20"));
            }
            (Some(device), space.map_or(Ok(device.store), |name| spaces::store(t, device.user, name))?, device.user)
        }
        Who::Visitor { word, address } => {
            if !app.visits.allow(address.clone()) {
                return Err(wait("20"));
            }
            if !r.items.is_empty() {
                return Err(signed_out());
            }
            (None, spaces::visit(t, space.ok_or_else(signed_out)?, word)?, 0)
        }
    };
    match sync::sync(t, store, user, r, &app.config.limits.sync, now_ms(), writing)? {
        Outcome::Done(mut reply) => {
            reply.ends = app.config.ends.iter().find(|(n, _)| *n == r.protocol).map(|(_, last)| last.clone());
            let users = if space.is_some() && reply.news.is_some() { spaces::users(t, store)? } else { Vec::new() };
            Ok(Some(Synced { device, store, users, reply }))
        }
        Outcome::WrongKey => Err(refuse(StatusCode::CONFLICT, WRONG_KEY)),
        Outcome::NeedsWriting => Ok(None),
    }
}

fn to_json(reply: &sync::Reply) -> Vec<u8> {
    serde_json::to_vec(reply).unwrap_or_default()
}

async fn do_sync(State(app): Shared, Extension(Visitor(address)): Extension<Visitor>, headers: HeaderMap, body: Body) -> Answer {
    synced(app, Who::new(&headers, address)?, None, headers, body).await
}

async fn space_sync(State(app): Shared, Path(name): Path<String>, Extension(Visitor(address)): Extension<Visitor>, headers: HeaderMap, body: Body) -> Answer {
    synced(app, Who::new(&headers, address)?, Some(name), headers, body).await
}

async fn synced(app: Arc<App>, who: Who, space: Option<String>, headers: HeaderMap, body: Body) -> Answer {
    // Only a signed-in device may send much: its token is checked before the request is read.
    let large = if body.size_hint().lower() > SMALL_BODY { Some(Large::begin(&app, app.device(&headers).await?.0, false)?) } else { None };
    let text = read(body).await?;
    let spoken = protocols(&app.config);
    let parsed = if large.is_some() { spawn_blocking(move || parse(&text, &spoken)).await.unwrap_or_else(|_| Err(wrong(""))) } else { parse(&text, &spoken) };
    let request = match parsed {
        Ok(r) => Arc::new(r),
        Err(e) => {
            app.device(&headers).await?; // a stranger learns nothing else
            return Err(e);
        }
    };
    let mut done = None;
    if request.items.is_empty() {
        let (a, w, space, request) = (app.clone(), who.clone(), space.clone(), request.clone());
        done = app.db.read(move |t| Ok::<_, Refusal>(answer(&a, t, &w, space.as_deref(), &request, false)?.map(|x| (x.device, to_json(&x.reply))))).await?;
    }
    let (device, text) = match done {
        Some(x) => x,
        None => {
            let (a, b, w, name) = (app.clone(), app.clone(), who.clone(), space.clone());
            let body = move |t: &rusqlite::Transaction| answer(&a, t, &w, name.as_deref(), &request, true)?.ok_or_else(|| refuse(StatusCode::INTERNAL_SERVER_ERROR, "Internal error"));
            let after = move |x: Synced| {
                if let Some(device) = x.device.filter(|_| !x.reply.unknown.is_empty()) {
                    b.find_files(x.store, device.user, x.reply.unknown.clone());
                }
                match (x.reply.news, &space, x.device) {
                    (Some(rev), Some(name), _) => b.told(x.store, name, &x.users, rev),
                    (Some(rev), None, Some(device)) => b.hub.changed(device.user, rev),
                    _ => {}
                }
                (x.device, to_json(&x.reply))
            };
            app.db.write_then(body, after).await?
        }
    };
    if let (Some(device), Who::Device(token)) = (device, &who) {
        app.note(device, token);
    }
    Ok(([(header::CONTENT_TYPE, "application/json")], Bytes::from(text)).into_response())
}

// ---------- Files ----------

impl From<files::No> for Refusal {
    fn from(no: files::No) -> Self {
        match no {
            files::No::TooLarge => refuse(StatusCode::PAYLOAD_TOO_LARGE, "The file is too large"),
            files::No::Full => refuse(StatusCode::INSUFFICIENT_STORAGE, "There is no room for more files"),
            files::No::Taken => refuse(StatusCode::CONFLICT, "Another file has this name"),
            files::No::Busy => wait("5"),
            files::No::Database(e) => e.into(),
        }
    }
}

impl App {
    /// Erases what is not in the database any more.
    fn sweep(self: &Arc<Self>) {
        let app = self.clone();
        tokio::spawn(async move { upkeep::sweep(&app.db, &app.config).await });
    }

    /// The database was put back from a copy that does not know these files, but they may still be on the disk.
    fn find_files(&self, store: i64, user: i64, unknown: Vec<(String, String)>) {
        let (db, config) = (self.db.clone(), self.config.clone());
        tokio::spawn(async move {
            let root = config.files.clone();
            let found: Vec<_> = spawn_blocking(move || unknown.into_iter().filter_map(|(item, id)| files::found(&root, &id).map(|size| (item, id, size))).collect()).await.unwrap_or_default();
            if !found.is_empty() {
                let _ = db.write(move |t| found.iter().try_for_each(|(item, id, size)| files::take_back(t, store, user, item, id, *size))).await;
            }
        });
    }

    async fn mover(self: &Arc<Self>, headers: &HeaderMap, id: &str) -> Answer<i64> {
        let (user, _) = self.device(headers).await?;
        if !is_hex(id) {
            return Err(wrong("id"));
        }
        if self.parts.allow(user) { Ok(user) } else { Err(wait("5")) }
    }
}

fn no_file() -> Refusal {
    refuse(StatusCode::NOT_FOUND, "There is no such file")
}

fn disk(e: &std::io::Error) -> Refusal {
    log!("Files: {e}");
    refuse(StatusCode::INTERNAL_SERVER_ERROR, "Internal error")
}

/// How much room the user has, and how much of it is taken
async fn file_room(State(app): Shared, headers: HeaderMap) -> Answer {
    let ((user, _), limits) = (app.device(&headers).await?, app.config.limits.files.clone());
    if !app.requests.allow(user) {
        return Err(wait("20"));
    }
    let (file, (used, limit)) = (limits.file, app.db.read(move |t| Ok::<_, Refusal>(files::usage(t, user, &limits)?)).await?);
    Ok(Json(json!({"used": used, "limit": limit, "file": file, "task": file})).into_response())
}

async fn file_create(State(app): Shared, Path(id): Path<String>, headers: HeaderMap, body: Body) -> Answer {
    let (user, fields) = (app.mover(&headers, &id).await?, Fields::read(body).await?);
    let size = fields.0.get("size").and_then(Value::as_i64).filter(|n| (1..1 << 53).contains(n)).ok_or_else(|| wrong("size"))?;
    let limits = app.config.limits.files.clone();
    let have = app.db.write(move |t| Ok::<_, Refusal>(files::create(t, user, &id, size, &limits)?)).await?;
    app.sweep();
    Ok(Json(json!({"have": have})).into_response())
}

async fn file_put(State(app): Shared, Path((id, n)): Path<(String, i64)>, headers: HeaderMap, body: Body) -> Answer {
    let user = app.mover(&headers, &id).await?;
    let _place = Large::begin(&app, user, true)?;
    let file = id.clone();
    let expected = app.db.read(move |t| Ok::<_, Refusal>(files::expected(t, user, &file, n)?)).await?.ok_or_else(no_file)?;
    if body.size_hint().lower() != expected as u64 {
        return Err(wrong("length"));
    }
    let data = read(body).await?;
    let (root, file) = (app.config.files.clone(), id.clone());
    spawn_blocking(move || files::write(&root, &file, n, &data)).await.map_err(|_| no_file())?.map_err(|e| disk(&e))?;
    let file = id.clone();
    if !app.db.write(move |t| Ok::<_, Refusal>(files::arrived(t, &file, n)?)).await? {
        let root = app.config.files.clone();
        spawn_blocking(move || files::erase(&root, vec![id]));
        return Err(no_file());
    }
    Ok(done())
}

async fn file_get(State(app): Shared, Path((id, n)): Path<(String, i64)>, headers: HeaderMap) -> Answer {
    let user = app.mover(&headers, &id).await?;
    let file = id.clone();
    if !app.db.read(move |t| Ok::<_, Refusal>(files::readable(t, user, &file)?)).await? {
        return Err(no_file());
    }
    let root = app.config.files.clone();
    let data = spawn_blocking(move || files::read(&root, &id, n)).await.map_err(|_| no_file())?.map_err(|e| if e.kind() == std::io::ErrorKind::NotFound { no_file() } else { disk(&e) })?;
    Ok(([(header::CONTENT_TYPE, "application/octet-stream"), (header::CACHE_CONTROL, "no-store")], data).into_response())
}

async fn file_give_up(State(app): Shared, Path(id): Path<String>, headers: HeaderMap) -> Answer {
    let user = app.mover(&headers, &id).await?;
    app.db.write(move |t| Ok::<_, Refusal>(files::give_up(t, user, &id)?)).await?;
    app.sweep();
    Ok(done())
}

// ---------- Shared lists ----------

/// Devices make the names up: they look like 3f2b8c1e-....
fn is_name(text: &str) -> bool {
    text.len() == 36 && text.bytes().enumerate().all(|(i, b)| if [8, 13, 18, 23].contains(&i) { b == b'-' } else { matches!(b, b'0'..=b'9' | b'a'..=b'f') })
}

impl App {
    /// Runs [body] for a signed-in user, in a transaction that may write.
    async fn act<T: Send + 'static, R: Send + 'static>(
        self: &Arc<Self>, headers: &HeaderMap, body: impl FnOnce(&rusqlite::Transaction, i64) -> Result<T, No> + Send + 'static, after: impl FnOnce(&App, T) -> R + Send + 'static,
    ) -> Answer<R> {
        let ((user, _), app) = (self.device(headers).await?, self.clone());
        if !self.requests.allow(user) {
            return Err(wait("20"));
        }
        self.db.write_then(move |t| Ok::<_, Refusal>(body(t, user)?), move |x| after(&app, x)).await
    }
}

fn info(x: spaces::Info) -> Response {
    Json(x).into_response()
}

/// Does it, tells everybody of whom it says so, and answers with what the user may know of the list.
async fn change(app: &Arc<App>, headers: &HeaderMap, name: String, act: impl Fn(&rusqlite::Transaction, i64) -> spaces::Answer<(i64, Vec<i64>)> + Send + 'static) -> Answer {
    let list = name.clone();
    let body = move |t: &rusqlite::Transaction, user| {
        let (store, users) = act(t, user)?;
        let rev: i64 = t.query_row("SELECT rev FROM stores WHERE id = ?", [store], |r| r.get(0))?;
        Ok((store, users, rev, spaces::info(t, user, &name)?))
    };
    let after = move |app: &App, (store, users, rev, x): (i64, Vec<i64>, i64, _)| {
        app.told(store, &list, &users, rev);
        app.hub.doubt(-store); // the link may lead nowhere now
        info(x)
    };
    app.act(headers, body, after).await
}

async fn space_create(State(app): Shared, headers: HeaderMap, body: Body) -> Answer {
    let fields = Fields::read(body).await?;
    let (name, me) = (fields.text("id", 36)?.to_owned(), fields.mark("member")?.to_owned());
    if !is_name(&name) {
        return Err(wrong("id"));
    }
    let ((check, epoch, word), first) = (fields.key()?, app.first(&fields)?);
    change(&app, &headers, name.clone(), move |t, user| spaces::create(t, user, &name, &spaces::Key { check: &check, epoch, word: &word }, &me, first.clone())).await
}

async fn space_info(State(app): Shared, Path(name): Path<String>, headers: HeaderMap) -> Answer {
    let (user, _) = app.device(&headers).await?;
    if !app.requests.allow(user) {
        return Err(wait("20"));
    }
    Ok(info(app.db.read(move |t| Ok::<_, Refusal>(spaces::info(t, user, &name)?)).await?))
}

async fn space_join(State(app): Shared, Path(name): Path<String>, headers: HeaderMap, body: Body) -> Answer {
    let fields = Fields::read(body).await?;
    let (word, me, first) = (fields.text("word", 100)?.to_owned(), fields.mark("member")?.to_owned(), app.first(&fields)?);
    change(&app, &headers, name.clone(), move |t, user| spaces::join(t, user, &name, &word, &me, first.clone())).await
}

/// A new key for a list, sealed for each of the members who stay.
async fn space_key(State(app): Shared, Path(name): Path<String>, headers: HeaderMap, body: Body) -> Answer {
    let fields = Fields::read(body).await?;
    let ((check, epoch, word), first) = (fields.key()?, app.first(&fields)?);
    let what: spaces::Change = serde_json::from_value(Value::Object(fields.0)).map_err(|_| wrong(""))?;
    if what.envelopes.values().any(|x| x.len() > 200) {
        return Err(wrong("envelopes"));
    }
    change(&app, &headers, name.clone(), move |t, user| spaces::rekey(t, user, &name, &spaces::Key { check: &check, epoch, word: &word }, &what, first.clone())).await
}

/// Switches the link on or off.
async fn space_open(State(app): Shared, Path(name): Path<String>, headers: HeaderMap, body: Body) -> Answer {
    let on = Fields::read(body).await?.0.get("open").and_then(Value::as_bool).ok_or_else(|| wrong("open"))?;
    let body = move |t: &rusqlite::Transaction, user| Ok((spaces::open(t, user, &name, on)?, spaces::info(t, user, &name)?));
    app.act(&headers, body, |app, (store, x)| {
        app.hub.doubt(-store);
        info(x)
    })
    .await
}

async fn space_leave(State(app): Shared, Path(name): Path<String>, headers: HeaderMap) -> Answer {
    let list = name.clone();
    let after = move |app: &App, (store, users, closed): (i64, Vec<i64>, bool)| {
        if closed {
            app.told(store, &list, &users, 0);
        }
        done()
    };
    let body = move |t: &rusqlite::Transaction, user| {
        let (store, users) = spaces::leave(t, user, &name)?;
        let closed = t.query_row("SELECT count(*) FROM spaces WHERE store = ? AND closed IS NOT NULL", [store], |r| r.get::<_, bool>(0))?;
        Ok((store, users, closed))
    };
    app.act(&headers, body, after).await
}

// ---------- Live ----------

/// What a live connection is told when it opens: whose it is, the last change, and the last changes of the shared lists
type Look = (i64, i64, HashMap<String, i64>);

/// A browser cannot set headers here, so it sends the token as the second subprotocol: "asterleo, TOKEN".
fn spoken(headers: &HeaderMap) -> Answer<String> {
    match header(headers, &header::SEC_WEBSOCKET_PROTOCOL).split_once(',') {
        Some((_, token)) if !token.trim().is_empty() => Ok(token.trim().to_owned()),
        _ => bearer(headers),
    }
}

/// Sends {"rev": N}, the revision of the last change, at once and after every change, and with it {"spaces": {NAME: N}} for the
/// shared lists that have changed, 0 for one that is not there any more. Answers "ping" with "pong".
async fn live(State(app): Shared, Query(q): Query<HashMap<String, String>>, headers: HeaderMap, ws: WebSocketUpgrade) -> Answer {
    let (token, key) = (spoken(&headers)?, q.get("key").cloned().unwrap_or_default());
    let look = move |c: &rusqlite::Transaction| {
        let device = accounts::device(c, &token)?.ok_or_else(signed_out)?;
        let (now, rev): (Option<String>, i64) = c.query_row("SELECT key_check, rev FROM stores WHERE id = ?", [device.store], |r| Ok((r.get(0)?, r.get(1)?)))?;
        if now.as_ref() == Some(&key) { Ok((device.user, rev, spaces::revs(c, device.user)?)) } else { Err(refuse(StatusCode::CONFLICT, WRONG_KEY)) }
    };
    watch(app, ws, look).await
}

/// The same for somebody who only has the link to a shared list: {"rev": N}
async fn space_live(State(app): Shared, Path(name): Path<String>, Extension(Visitor(address)): Extension<Visitor>, headers: HeaderMap, ws: WebSocketUpgrade) -> Answer {
    let word = spoken(&headers)?;
    if !app.visits.allow(address) {
        return Err(wait("20"));
    }
    let look = move |c: &rusqlite::Transaction| {
        let store = spaces::visit(c, &name, &word)?;
        Ok((-store, c.query_row("SELECT rev FROM stores WHERE id = ?", [store], |r| r.get(0))?, HashMap::new()))
    };
    watch(app, ws, look).await
}

async fn watch(app: Arc<App>, ws: WebSocketUpgrade, look: impl Fn(&rusqlite::Transaction) -> Answer<Look> + Send + Sync + 'static) -> Answer {
    let look = Arc::new(look);
    let look = move |app: Arc<App>| {
        let look = look.clone();
        async move { app.db.read(move |c| look(c)).await }
    };
    let (user, _, _) = look(app.clone()).await?;
    let mut seat = app.hub.join(user, app.config.limits.connections).ok_or_else(|| refuse(StatusCode::TOO_MANY_REQUESTS, "Too many open connections"))?;
    // From here on nothing slips by: what changes before the next look is found by it, and what changes later waits in the seat.
    let mut doubts = seat.news.borrow().doubts;
    let (_, mut rev, mut fresh) = look(app.clone()).await?;
    // There may be thousands of these connections, and each carries a few bytes.
    let ws = ws.protocols(["asterleo"]).read_buffer_size(1024).write_buffer_size(0).max_write_buffer_size(64 << 10).max_message_size(1024).max_frame_size(1024);
    Ok(ws.on_upgrade(move |mut socket: WebSocket| async move {
        let (mut news, mut sent) = (true, HashMap::<String, i64>::new());
        loop {
            if news {
                let text = if fresh.is_empty() { json!({"rev": rev}) } else { json!({"rev": rev, "spaces": fresh}) };
                if send(&mut socket, text.to_string()).await.is_err() {
                    return;
                }
                sent.extend(fresh.drain());
            }
            news = false;
            tokio::select! {
                changed = seat.news.changed() => {
                    let now = seat.news.borrow_and_update().clone();
                    if changed.is_err() {
                        return;
                    }
                    if now.doubts != doubts {
                        doubts = now.doubts;
                        match look(app.clone()).await {
                            Ok((_, r, s)) => (rev, fresh) = (r, s),
                            Err(_) => {
                                // Signed out, or there is another key: the app asks and finds out.
                                let _ = timeout(Duration::from_secs(10), socket.send(Message::Close(Some(CloseFrame { code: 4401, reason: "".into() })))).await;
                                return;
                            }
                        }
                    }
                    rev = rev.max(now.rev);
                    for (name, r) in now.spaces {
                        let known = fresh.entry(name).or_insert(r);
                        *known = if r == 0 { 0 } else { r.max(*known) };
                    }
                    fresh.retain(|name, r| sent.get(name).is_none_or(|old| *r > *old || *r == 0 && *old != 0));
                    news = true;
                }
                heard = timeout(SILENCE, socket.recv()) => match heard {
                    Ok(Some(Ok(Message::Text(t)))) if t.as_str() == "ping" => if send(&mut socket, "pong".into()).await.is_err() { return },
                    Ok(Some(Ok(_))) => {}
                    _ => return,
                }
            }
        }
    }))
}

async fn send(socket: &mut WebSocket, text: String) -> Result<(), ()> {
    timeout(Duration::from_secs(20), socket.send(Message::Text(text.into()))).await.map_err(|_| ())?.map_err(|_| ())
}
