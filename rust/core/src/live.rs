use crate::{ApiError, Row, Syncer};
use native_tls::TlsConnector;
use polling::{Event, Events, Poller};
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};
use tungstenite::client::IntoClientRequest;
use tungstenite::{Message, WebSocket};

/// Whoever waits for the bell wakes up when it rings. A ring while nobody waits is not lost.
#[derive(Default)]
struct Bell(Mutex<bool>, Condvar);

impl Bell {
    fn ring(&self) {
        *self.0.lock().unwrap() = true;
        self.1.notify_all();
    }

    fn reset(&self) {
        *self.0.lock().unwrap() = false;
    }

    /// Returns after a ring or after `limit`.
    fn wait(&self, limit: Option<Duration>) {
        let mut rung = self.0.lock().unwrap();
        let end = limit.map(|l| Instant::now() + l);
        while !*rung {
            rung = match end {
                None => self.1.wait(rung).unwrap(),
                Some(end) => {
                    let Some(left) = end.checked_duration_since(Instant::now()) else { return };
                    self.1.wait_timeout(rung, left).unwrap().0
                }
            };
        }
        *rung = false;
    }
}

type Report = Box<dyn Fn(Option<ApiError>) + Send + Sync>;
/// The id of a file and how much of it has been sent, or None if it is over
type Moved = Box<dyn Fn(&str, Option<f32>) + Send + Sync>;

struct Shared {
    syncer: Arc<Syncer>,
    report: Report,
    moved: Moved,
    /// Whether something is done for files at the moment, and when the server was asked how much room there is
    files: Mutex<(bool, Option<Instant>)>,
    /// There is something to send or to fetch.
    work: Bell,
    /// A sync has succeeded.
    connected: Bell,
    /// Ends the wait for the server.
    line: Mutex<Option<Arc<Poller>>>,
    over: Mutex<bool>,
}

/// Keeps the data of a running program up to date: sends every edit at once and hears from the server about those of others.
/// It ends when it is dropped.
pub struct Live(Arc<Shared>);

impl Live {
    pub fn start(syncer: Arc<Syncer>, report: impl Fn(Option<ApiError>) + Send + Sync + 'static, moved: impl Fn(&str, Option<f32>) + Send + Sync + 'static) -> Live {
        let shared = Arc::new(Shared { syncer, report: Box::new(report), moved: Box::new(moved), files: Mutex::default(), work: Bell::default(), connected: Bell::default(), line: Mutex::default(), over: Mutex::default() });
        for (name, body) in [("exchange", Shared::exchange as fn(&Arc<Shared>)), ("listen", Shared::listen)] {
            let shared = shared.clone();
            // They hardly need any stack, but encryption libraries do.
            thread::Builder::new().name(name.into()).stack_size(512 << 10).spawn(move || body(&shared)).expect("no more threads");
        }
        Live(shared)
    }

    pub fn nudge(&self) {
        self.0.work.ring();
    }

    /// The computer has woken up or moved to another network: the old connection may be dead without anyone noticing.
    pub fn reconnect(&self) {
        self.0.close();
        self.0.work.ring();
    }
}

impl Drop for Live {
    fn drop(&mut self) {
        *self.0.over.lock().unwrap() = true;
        self.0.close();
        self.0.work.ring();
        self.0.connected.ring();
    }
}

impl Shared {
    fn is_over(&self) -> bool {
        *self.over.lock().unwrap()
    }

    fn close(&self) {
        if let Some(line) = self.line.lock().unwrap().take() {
            let _ = line.notify();
        }
    }

    /// There is something to do for files: some wait, or it is time to ask how much room there is.
    fn has_work_for_files(&self, asked: Option<Instant>) -> bool {
        let db = self.syncer.storage.read();
        db.has_account() && (is_time(asked) || db.room.is_none() || db.next_upload().is_some())
    }

    /// Files have a thread of their own while there is something to do: a large one does not hold up the changes.
    fn files(self: &Arc<Self>) {
        let mut files = self.files.lock().unwrap();
        if self.syncer.storage.read().lacks_room() {
            files.1 = None; // the user may have deleted something
        }
        if files.0 || !self.has_work_for_files(files.1) {
            return;
        }
        let shared = self.clone();
        files.0 = thread::Builder::new().name("files".into()).stack_size(512 << 10).spawn(move || shared.keep_files()).is_ok();
    }

    fn keep_files(&self) {
        let (mut pause, mut asked) = (0.3f64, self.files.lock().unwrap().1);
        loop {
            let error = self.work_for_files(&mut asked).err();
            let mut files = self.files.lock().unwrap();
            if self.is_over() || matches!(error, Some(ApiError::Unauthorized | ApiError::OldApp | ApiError::Moved(_))) || !self.has_work_for_files(asked) {
                *files = (false, asked);
                return;
            }
            drop(files);
            if error.is_some() {
                pause = (pause * 2.0).min(30.0);
                let end = Instant::now() + Duration::from_secs_f64(pause);
                while Instant::now() < end && !self.is_over() {
                    thread::sleep(Duration::from_millis(200));
                }
            }
        }
    }

    fn work_for_files(&self, asked: &mut Option<Instant>) -> Result<(), ApiError> {
        if is_time(*asked) || self.syncer.storage.read().room.is_none() {
            self.syncer.ask_room()?;
            self.syncer.tidy_files();
            *asked = Some(Instant::now());
        }
        self.syncer.send_files(&self.moved, &|| self.work.ring())
    }

    fn exchange(self: &Arc<Self>) {
        let (mut pause, mut last_check, mut failures, mut looked) = (0.0f64, None::<Instant>, 0u32, None::<Instant>);
        while !self.is_over() {
            let check = is_time(last_check);
            let start = Instant::now();
            let error = self.syncer.sync(check).err();
            if check && error.is_none() {
                last_check = Some(start);
            }
            if self.is_over() {
                return;
            }
            (self.report)(error.clone());
            // If only the server of the service does not answer, while others do, it may have another address.
            failures = if matches!(error, Some(ApiError::Offline | ApiError::NotAsterleo)) { failures + 1 } else { 0 };
            if failures >= 3 && looked.is_none_or(|t| t.elapsed() > Duration::from_secs(3600)) {
                let found = self.syncer.look_for_server();
                looked = found.map(|_| Instant::now()).or(looked);
                if found == Some(true) {
                    (pause, last_check) = (0.0, None);
                    continue;
                }
            }
            match error {
                None => {
                    pause = 0.0;
                    self.connected.ring();
                    self.files();
                    self.work.wait(None);
                    continue;
                }
                Some(ApiError::TooManyRequests) => pause = 20.0,
                Some(ApiError::NeedsKey | ApiError::OldApp | ApiError::Moved(_)) => pause = 30.0, // only the user can help
                _ => pause = (pause * 2.0).clamp(0.3, 30.0),
            }
            // Without a connection it is tried again and again. An edit does not have to wait for the next attempt.
            self.work.wait(Some(Duration::from_secs_f64(pause * (1.0 + f64::from(start.elapsed().subsec_nanos() % 1000) / 2000.0))));
        }
    }

    /// Keeps a connection open over which the server tells about changes of other devices.
    fn listen(self: &Arc<Self>) {
        let mut failures = 0u32;
        loop {
            self.connected.wait(None);
            if self.is_over() {
                return;
            }
            // Without an account it waits for the next sync, which comes after signing in.
            let Some(heard) = self.hear() else { continue };
            // If only this connection does not work, a sync at growing intervals takes its place.
            if heard {
                failures = 0;
            } else if failures > 0 {
                thread::sleep(Duration::from_millis((125u64 << failures.min(8)).min(30_000)));
            }
            failures += 1;
            self.connected.reset();
            self.work.ring();
        }
    }

    /// Returns when the connection has ended, and whether the server has said anything.
    fn hear(&self) -> Option<bool> {
        let (db, token, keys) = (self.syncer.storage.read(), self.syncer.tokens.token()?, self.syncer.keys()?);
        let mut heard = false;
        if let Some(mut line) = Line::open(&db.server, &keys.check, &token) {
            *self.line.lock().unwrap() = Some(line.poller.clone());
            // The first message comes right away. Later the server answers a ping from time to time: networks forget a silent
            // connection, some of them after half a minute.
            let mut asked = true;
            loop {
                match line.next(Duration::from_secs(if asked { 12 } else { 25 })) {
                    Next::Message(news) => {
                        (heard, asked) = (true, false);
                        if news.is_some_and(|n| self.syncer.storage.read().is_news(&n)) {
                            self.work.ring();
                        }
                    }
                    Next::Silence if !asked && line.ping() => asked = true,
                    Next::Silence | Next::End => break,
                }
                if self.line.lock().unwrap().is_none() {
                    break;
                }
            }
        }
        self.line.lock().unwrap().take();
        Some(heard)
    }
}

/// What is done from time to time
fn is_time(last: Option<Instant>) -> bool {
    last.is_none_or(|t| t.elapsed() > Duration::from_secs(6 * 3600))
}

enum Next {
    /// What it says
    Message(Option<Row>),
    Silence,
    End,
}

trait Stream: Send {
    fn socket(&self) -> &TcpStream;
    fn read(&mut self) -> tungstenite::Result<Message>;
    fn send(&mut self, message: Message) -> tungstenite::Result<()>;
}

macro_rules! stream {
    ($kind:ty, $self:ident => $socket:expr) => {
        impl Stream for WebSocket<$kind> {
            fn socket(&$self) -> &TcpStream {
                $socket
            }
            fn read(&mut self) -> tungstenite::Result<Message> {
                WebSocket::read(self)
            }
            fn send(&mut self, message: Message) -> tungstenite::Result<()> {
                WebSocket::send(self, message)
            }
        }
    };
}
stream!(TcpStream, self => self.get_ref());
stream!(native_tls::TlsStream<TcpStream>, self => self.get_ref().get_ref());

/// An open connection to the server, a WebSocket. The server sends the revisions of the last changes over it, of the account and
/// of the shared lists, right away and after every change.
struct Line {
    stream: Box<dyn Stream>,
    poller: Arc<Poller>,
}

fn would_block(e: &tungstenite::Error) -> bool {
    matches!(e, tungstenite::Error::Io(e) if e.kind() == std::io::ErrorKind::WouldBlock)
}

impl Line {
    fn open(server: &str, check: &str, token: &str) -> Option<Line> {
        let mut request = format!("ws{}/api/live?key={check}", server.strip_prefix("http")?).into_client_request().ok()?;
        request.headers_mut().insert("Authorization", format!("Bearer {token}").parse().ok()?);
        let secure = server.starts_with("https");
        let host = request.uri().host()?.trim_matches(['[', ']']).to_string();
        let port = request.uri().port_u16().unwrap_or(if secure { 443 } else { 80 });
        let limit = Duration::from_secs(10);
        let socket = (host.as_str(), port).to_socket_addrs().ok()?.find_map(|a| TcpStream::connect_timeout(&a, limit).ok())?;
        socket.set_read_timeout(Some(limit)).ok()?;
        socket.set_write_timeout(Some(limit)).ok()?;
        let _ = socket.set_nodelay(true);
        let stream: Box<dyn Stream> = if secure {
            let stream = TlsConnector::new().ok()?.connect(&host, socket).ok()?;
            Box::new(tungstenite::client(request, stream).ok()?.0)
        } else {
            Box::new(tungstenite::client(request, socket).ok()?.0)
        };
        stream.socket().set_nonblocking(true).ok()?;
        let poller = Arc::new(Poller::new().ok()?);
        // Safe: the socket is taken out of the poller before it is closed, see drop.
        unsafe { poller.add(stream.socket(), Event::none(0)).ok()? };
        Some(Line { stream, poller })
    }

    fn next(&mut self, limit: Duration) -> Next {
        let end = Instant::now() + limit;
        loop {
            match self.stream.read() {
                Ok(Message::Text(text)) => {
                    return Next::Message(serde_json::from_str(&text).ok());
                }
                Ok(Message::Close(_)) => return Next::End,
                Ok(_) => return Next::Message(None),
                Err(e) if would_block(&e) => {}
                Err(_) => return Next::End,
            }
            let mut events = Events::new();
            let left = end.saturating_duration_since(Instant::now());
            if self.poller.modify(self.stream.socket(), Event::readable(0)).is_err() || self.poller.wait(&mut events, Some(left)).is_err() {
                return Next::End;
            }
            if events.is_empty() {
                return Next::Silence; // or the program does not want to listen any more
            }
        }
    }

    fn ping(&mut self) -> bool {
        self.stream.send(Message::text("ping")).map_or_else(|e| would_block(&e), |()| true)
    }
}

impl Drop for Line {
    fn drop(&mut self) {
        let _ = self.poller.delete(self.stream.socket());
    }
}
