//! Runs against server/tests/chaos.py when ASTERLEO_TEST_SERVER is set.

use asterleo_core::*;
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const CODE: &str = "/tmp/asterleo-code";

#[derive(Default)]
struct Memory(Mutex<(Option<String>, HashMap<String, [u8; 16]>)>);

impl TokenStore for Memory {
    fn token(&self) -> Option<String> {
        self.0.lock().unwrap().0.clone()
    }
    fn set_token(&self, token: Option<&str>) {
        self.0.lock().unwrap().0 = token.map(Into::into);
    }
    fn secret(&self, account: &str) -> Option<[u8; 16]> {
        self.0.lock().unwrap().1.get(account).copied()
    }
    fn set_secret(&self, secret: Option<&[u8; 16]>, account: &str) {
        let known = &mut self.0.lock().unwrap().1;
        match secret {
            Some(s) => known.insert(account.into(), *s),
            None => known.remove(account),
        };
    }
}

/// A computer. Its clock may be wrong, and its program may be closed at any moment.
struct Device {
    server: String,
    folder: std::path::PathBuf,
    tokens: Arc<Memory>,
    skew: i64,
    syncer: Arc<Syncer>,
}

fn syncer(folder: &std::path::Path, tokens: &Arc<Memory>, skew: i64, makes_keys: bool) -> Arc<Syncer> {
    let clock: Arc<dyn Fn() -> Moment + Send + Sync> = Arc::new(move || now() + skew);
    Arc::new(Syncer::new(Storage::with_clock(folder, Some(clock)), tokens.clone(), makes_keys))
}

impl Device {
    fn blank(server: &str, name: &str, skew: i64) -> Device {
        let (folder, tokens) = (std::env::temp_dir().join(format!("asterleo-{}", random_id())), Arc::new(Memory::default()));
        let syncer = syncer(&folder, &tokens, skew, true);
        syncer.sign_in(&syncer.api(server).login(name, "test-password", "rust").unwrap());
        Device { server: server.into(), folder, tokens, skew, syncer }
    }

    fn new(server: &str, skew: i64) -> Device {
        let d = Device::blank(server, "test", skew);
        match d.syncer.sync(false) {
            Ok(()) => std::fs::write(CODE, d.syncer.keys().unwrap().recovery_code()).unwrap(), // the first device has made the key
            Err(ApiError::NeedsKey) => {
                let keys = Keys::from_code(&std::fs::read_to_string(CODE).unwrap()).unwrap();
                assert!(d.syncer.unlock(&keys).unwrap(), "wrong code");
                d.syncer.sync(false).unwrap();
            }
            e => e.unwrap(),
        }
        d
    }

    fn restart(&mut self) {
        self.syncer = syncer(&self.folder, &self.tokens, self.skew, true);
    }
    fn db(&self) -> Arc<Database> {
        self.syncer.storage.read()
    }
    fn edit<T>(&self, body: impl FnOnce(&mut Database) -> T) -> T {
        self.syncer.storage.edit(body)
    }
    fn add(&self, title: &str) -> String {
        self.edit(|db| db.add_task(NewTask { title, ..NewTask::default() })).unwrap()
    }
}

impl Drop for Device {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

struct Dice(u64);

impl Dice {
    fn roll(&mut self, sides: u64) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ z >> 30).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ z >> 27).wrapping_mul(0x94D0_49BB_1331_11EB);
        (z ^ z >> 31) % sides
    }
}

fn chaos(server: &str, query: &str) {
    ureq::get(format!("{server}/chaos?{query}")).call().unwrap();
}

fn number(name: &str, usual: f64) -> f64 {
    std::env::var(name).ok().and_then(|v| v.parse().ok()).unwrap_or(usual)
}

fn wipe(d: &Device) {
    d.edit(|db| db.tasks().iter().for_each(|t| db.delete(Table::Tasks, t.id())));
}

/// One after the other: they share the server and its trouble.
#[test]
fn against_a_server() {
    let Ok(server) = std::env::var("ASTERLEO_TEST_SERVER") else { return };
    chaos(&server, "rate=0");
    errors(&server);
    two_devices(&server);
    lost_code(&server);
    one_key(&server);
    a_newer_app(&server);
    another_address(&server);
    files_arrive(&server);
    files_from_microsoft(&server);
    others_are_heard(&server);
    changes_arrive_at_once(&server);
    nothing_is_lost(&server);
    nothing_is_lost_between_people(&server);
}

struct Program(std::process::Child);

impl Drop for Program {
    fn drop(&mut self) {
        let _ = self.0.kill().and_then(|()| self.0.wait());
    }
}

/// What the others do in a shared list is told once, and joining it is no news.
fn others_are_heard(server: &str) {
    let person = |skew: i64, heard: bool| {
        let name = format!("h{}{}", now() % 1_000_000_000, random_id());
        chaos(server, &format!("user={name}"));
        let (mut d, news) = (Device::blank(server, &name, skew), Arc::new(Mutex::new(Vec::<Activity>::new())));
        if heard {
            let news = news.clone();
            Arc::get_mut(&mut d.syncer).unwrap().heard = Some(Box::new(move |all| news.lock().unwrap().extend(all)));
        }
        d.syncer.sync(false).unwrap();
        (d, news)
    };
    let ((lev, _), (anna, news)) = (person(0, false), person(-3 * 3_600_000, true));
    let list = lev.edit(|db| db.add_list("Ремонт", None));
    let add = |d: &Device, title: &str, assignee: Option<&str>| d.edit(|db| db.add_task(NewTask { title, list: Some(&list), assignee, ..NewTask::default() })).unwrap();
    let paint = add(&lev, "Купить краску", None);
    lev.syncer.share(&list, "Лев").unwrap();
    anna.syncer.join(&Link::find(&lev.syncer.link(&list).unwrap()).unwrap(), "Анна").unwrap();
    lev.syncer.sync(false).unwrap();
    anna.syncer.sync(false).unwrap();
    let heard = || {
        lev.syncer.sync(false).unwrap();
        anna.syncer.sync(false).unwrap();
        std::mem::take(&mut *news.lock().unwrap()).into_iter().map(|a| (a.deed, a.who, a.title)).collect::<Vec<_>>()
    };
    assert_eq!(heard(), []);
    let (me, walls) = (anna.db().member(&list), add(&lev, "Измерить стены", None));
    thread::sleep(Duration::from_millis(5));
    let door = add(&lev, "Дверь", Some(&me));
    let said = |deed, title: &str| (deed, "Лев".to_string(), title.to_string());
    assert_eq!(heard(), [said(Deed::Added, "Измерить стены"), said(Deed::Assigned, "Дверь")]);
    lev.edit(|db| db.set_done(&paint, true));
    thread::sleep(Duration::from_millis(5));
    lev.edit(|db| {
        db.assign(&walls, Some(&me));
        db.set_note(&door, "white", "");
    });
    assert_eq!(heard(), [said(Deed::Completed, "Купить краску"), said(Deed::Assigned, "Измерить стены")]);
    add(&anna, "Кисти", None); // her own doing, and nothing that is news
    lev.edit(|db| db.change(Table::Tasks, &door, [("title", "Белая дверь".into())]));
    assert_eq!(heard(), []);
    assert_eq!(anna.db().latest_activity(now() - 60_000).map(|a| a.title), Some("Измерить стены".into()));
}

/// A device that is out of date does not write over what it cannot read, and goes on with everything else.
fn a_newer_app(server: &str) {
    let (a, b) = (Device::new(server, 0), Device::new(server, 0));
    let task = a.add("Old");
    a.syncer.sync(false).unwrap();
    b.syncer.sync(false).unwrap();
    let (keys, token) = (a.syncer.keys().unwrap(), a.tokens.token().unwrap());
    let name = keys.name(Table::Tasks, &task);
    let send = |items: serde_json::Value| -> serde_json::Value {
        let body = serde_json::json!({"protocol": 3, "key": keys.check, "cursor": "", "items": items}).to_string();
        let mut r = ureq::post(format!("{server}/api/sync")).header("Authorization", format!("Bearer {token}")).send(&body).unwrap();
        serde_json::from_str(&r.body_mut().read_to_string().unwrap()).unwrap()
    };
    let stored = || send(serde_json::json!([]))["items"].as_array().unwrap().iter().find(|x| x["id"] == name).unwrap().clone();
    let later = "Ag".to_string() + &"A".repeat(82);
    let new = format!("{:032x}", now());
    send(serde_json::json!([{"id": name, "rev": stored()["rev"], "data": later}, {"id": new, "rev": 0, "data": later}]));
    b.edit(|db| db.change(Table::Tasks, &task, [("title", "Mine".into())]));
    b.syncer.sync(true).unwrap();
    let other = b.add("Other");
    b.syncer.sync(true).unwrap();
    assert!(stored()["data"] == later && b.db().is_behind() && b.db().pending() == 1 && b.db().task(&task).unwrap().title() == "Mine");
    a.syncer.sync(true).unwrap();
    assert!(a.db().task(&other).is_some() && a.db().task(&task).unwrap().title() == "Old");
    // Even an app that starts again and compares everything leaves it alone.
    let mut b = b;
    b.restart();
    b.syncer.sync(true).unwrap();
    assert!(stored()["data"] == later && b.db().is_behind());
    // The newer app has written the row the old way again: now both changes come together.
    let mut row = a.db().main.row(Table::Tasks, &task).unwrap().clone();
    row.insert("note".into(), "from the new app".into());
    send(serde_json::json!([{"id": name, "rev": stored()["rev"], "data": keys.seal(Table::Tasks, &row)}]));
    b.syncer.sync(true).unwrap();
    a.syncer.sync(true).unwrap();
    assert!(a.db().task(&task).unwrap().title() == "Mine" && b.db().pending() == 0);
    // The one that nobody here knows is still there; the server forgets it for the next tests.
    let rev = send(serde_json::json!([]))["items"].as_array().unwrap().iter().find(|x| x["id"] == new).unwrap()["rev"].clone();
    send(serde_json::json!([{"id": new, "rev": rev, "data": "AQ=="}]));
    b.syncer.sync(true).unwrap();
    assert!(!b.db().is_behind());
}

/// The user's own server has moved: the program says so, and goes over when the user agrees.
fn another_address(server: &str) {
    use std::io::{Read, Write};
    let a = Device::new(server, 0);
    let old = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", old.local_addr().unwrap());
    let body = serde_json::json!({"detail": "The server has moved", "moved": server}).to_string();
    thread::spawn(move || {
        for mut s in old.incoming().flatten() {
            let _ = s.read(&mut [0; 65536]);
            let _ = write!(s, "HTTP/1.1 410 Gone\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
            // The rest of the request: closing before it is read would look like a broken connection.
            let _ = s.shutdown(std::net::Shutdown::Write);
            let _ = s.set_read_timeout(Some(Duration::from_millis(500)));
            while s.read(&mut [0; 65536]).is_ok_and(|n| n > 0) {}
        }
    });
    a.syncer.move_to(&address);
    let task = a.add("On the way");
    let error = a.syncer.sync(false).unwrap_err();
    assert_eq!(error, ApiError::Moved(server.into()));
    assert_eq!(a.db().notice(Some(&error), Day::parse("2027-01-01").unwrap()), Some(Notice::Moved(server.into())));
    // Nobody can know that about the server of the public service without the signature of its operator.
    let mut public = Syncer::new(Storage::new(a.syncer.storage.folder()), a.syncer.tokens.clone(), true);
    public.public = address.clone();
    assert_eq!(public.sync(false), Err(ApiError::OldApp));
    assert_eq!(public.auth_options(&address), (address.clone(), Err(ApiError::OldApp)));
    assert_eq!(a.syncer.auth_options(&address), (address.clone(), Err(ApiError::Moved(server.into()))));
    a.syncer.move_to(server);
    a.syncer.sync(true).unwrap();
    let b = Device::new(server, 0);
    assert!(a.db().pending() == 0 && b.db().task(&task).is_some());
}

/// The import brings the files of To Do, but only once, and not those that the user has removed here.
fn files_from_microsoft(server: &str) {
    const PORT: &str = "18087";
    let _microsoft = Program(std::process::Command::new("python3").args(["../../server/tests/fake_microsoft.py", PORT]).stderr(std::process::Stdio::null()).spawn().unwrap());
    while std::net::TcpStream::connect(format!("127.0.0.1:{PORT}")).is_err() {
        thread::sleep(Duration::from_millis(50));
    }
    let (a, b) = (Device::new(server, 0), Device::new(server, 0));
    wipe(&a);
    a.syncer.ask_room().unwrap();
    let source = |d: &Device| MicrosoftToDo::stand_in(TodoAccess { client: "client".into(), tenant: "common".into() }, &format!("http://127.0.0.1:{PORT}"), &d.syncer.agent);
    let import = |d: &Device| {
        let lists = source(d).read("plain", |_, _, _| true).unwrap();
        let mut data = convert(&lists, d.db().default_list().unwrap().id(), &chrono::Utc);
        d.edit(|db| db.bring(&data, true));
        assert_eq!(data.attachments.len(), 1);
        let added = d.syncer.bring_files(&source(d), "plain", &mut data, |_, _| true);
        (added, data.attachments.len())
    };
    assert_eq!(import(&a), (3, 0));
    let rent = |d: &Device| d.db().tasks().into_iter().find(|t| t.title() == "Оплатить аренду").unwrap();
    assert_eq!(import(&a), (0, 0)); // they are on their way
    a.syncer.sync(false).unwrap();
    a.syncer.send_files(&|_, _| (), &|| ()).unwrap();
    a.syncer.sync(false).unwrap();
    assert_eq!(import(&a), (0, 0));
    b.syncer.sync(false).unwrap();
    let files = rent(&b).files();
    let mut names: Vec<_> = files.iter().map(|f| (f.name.as_str(), f.size)).collect();
    names.sort_unstable();
    assert_eq!(names, [("Квитанция_ март.jpg", 40_000), ("Пустой.txt", 0), ("Счёт 42.pdf", 2_900_000)]);
    let bill = files.iter().find(|f| f.name == "Счёт 42.pdf").unwrap();
    let content = std::fs::read(b.syncer.fetch_file(bill, &|_| ()).unwrap()).unwrap();
    assert!(content == "Счёт 42.pdf".as_bytes().iter().cycle().take(2_900_000).copied().collect::<Vec<_>>());
    let task = rent(&b);
    b.edit(|db| db.remove_file(task.id(), &bill.id));
    b.syncer.sync(false).unwrap();
    assert_eq!((import(&b), rent(&b).files().len()), ((0, 0), 2));
    wipe(&b);
    b.syncer.sync(false).unwrap();
}

/// Files are sent and opened over a bad connection, and the program is closed in the middle.
fn files_arrive(server: &str) {
    let (mut a, b) = (Device::new(server, 0), Device::new(server, 0));
    wipe(&a);
    a.syncer.ask_room().unwrap();
    let before = a.db().room.unwrap().used;
    assert!(a.db().allows_files() && a.db().check_file("", (50 << 20) + 1) == Err(NoRoom::TooLarge));
    let tasks: Vec<String> = (0..3).map(|n| a.add(&format!("File {n}"))).collect();
    let content = |n: usize| -> Vec<u8> { (0..[0, 5, 2_500_000][n]).map(|i: usize| (i * i % 251 + n) as u8).collect() };
    let files: Vec<Attachment> = (0..3).map(|n| a.syncer.add_content(&tasks[n], &format!("{n}.bin"), 0, &mut &content(n)[..]).unwrap()).collect();
    let source = a.folder.join("Copy.txt");
    std::fs::write(&source, "copy").unwrap();
    let copy = a.syncer.add_file(&tasks[1], &source).unwrap();
    std::fs::remove_file(&source).unwrap();
    assert_eq!(a.syncer.add_file(&tasks[1], &source), Err(NoRoom::Unreadable));
    a.syncer.sync(false).unwrap();
    b.syncer.sync(false).unwrap();
    assert!(b.db().task(&tasks[2]).unwrap().files().is_empty()); // not before it has arrived
    let keep = |what: &mut dyn FnMut() -> bool| (0..500).any(|_| what() || { thread::sleep(Duration::from_millis(20)); false });
    chaos(server, "rate=0.3");
    let shown = Mutex::new(Vec::new());
    let _ = a.syncer.send_files(&|id, part| shown.lock().unwrap().push((id.to_string(), part)), &|| ());
    a.restart();
    assert!(keep(&mut || a.syncer.send_files(&|id, part| shown.lock().unwrap().push((id.to_string(), part)), &|| ()).is_ok() && a.syncer.sync(false).is_ok() && a.db().uploads.is_empty()));
    assert!(shown.lock().unwrap().iter().any(|(id, part)| *id == files[2].id && part.is_some_and(|p| p > 0.3 && p < 1.0)));
    assert!(keep(&mut || b.syncer.sync(false).is_ok() && b.db().task(&tasks[1]).is_some_and(|t| t.files().len() == 2)));
    for (n, f) in files.iter().enumerate() {
        assert_eq!(b.db().task(&tasks[n]).unwrap().files()[0], *f);
        let mut path = None;
        assert!(keep(&mut || { path = b.syncer.fetch_file(f, &|_| ()).ok(); path.is_some() }), "{n}");
        assert!(std::fs::read(path.unwrap()).unwrap() == content(n), "{n}");
    }
    chaos(server, "rate=0");
    a.syncer.ask_room().unwrap();
    assert_eq!(a.db().room.unwrap().used - before, 4 * (16 << 10) - (16 << 10) + 153 * (16 << 10));
    // One is removed, one goes with its task, and one is cancelled before it is sent.
    a.edit(|db| {
        db.remove_file(&tasks[1], &copy.id);
        db.delete(Table::Tasks, &tasks[2]);
    });
    let cancelled = a.syncer.add_content(&tasks[0], "no", 2, &mut &b"no"[..]).unwrap();
    a.edit(|db| db.remove_file(&tasks[0], &cancelled.id));
    a.syncer.sync(false).unwrap();
    a.syncer.send_files(&|_, _| (), &|| ()).unwrap();
    b.syncer.sync(false).unwrap();
    assert_eq!((a.db().room.unwrap().used - before, a.db().uploads.len(), b.db().task(&tasks[1]).unwrap().files().len()), (2 * (16 << 10), 0, 1));
    let mut unknown = copy.clone();
    unknown.id = "0".repeat(32);
    assert_eq!(b.syncer.fetch_file(&unknown, &|_| ()), Err(ApiError::Server(404)));
    let copies = |d: &Device| std::fs::read_dir(d.folder.join("files")).unwrap().count();
    assert_eq!(copies(&b), 3); // those that were opened
    b.syncer.tidy_files();
    assert_eq!(copies(&b), 2);
    b.syncer.sign_out(false);
    assert_eq!(copies(&b), 0);
    println!("files have arrived over a bad connection");
}

fn errors(server: &str) {
    let d = Device::new(server, 0);
    let api = d.syncer.api(server);
    assert_eq!(api.login("test", "no", ""), Err(ApiError::WrongPassword));
    assert_eq!(api.exchange("x", "y", ""), Err(ApiError::SignInFailed));
    assert_eq!(d.syncer.api("http://127.0.0.1:1").auth_options(), Err(ApiError::Offline));
    assert!(api.auth_options().is_ok());
    d.tokens.set_token(Some("expired"));
    assert_eq!(d.syncer.sync(false), Err(ApiError::Unauthorized));
    assert!(d.tokens.token().is_none() && d.db().has_account()); // the data stays, the program asks to sign in again
}

fn two_devices(server: &str) {
    let (a, b) = (Device::new(server, 0), Device::new(server, 0));
    let id = a.edit(|db| {
        let list = db.add_list("Поездка", None);
        db.set_theme(&View::MyDay, Some("space"));
        let rule = Some(Recurrence::every(Frequency::Yearly));
        let id = db.add_task(NewTask { title: "Билеты", list: Some(&list), due: Some(Day::new(2026, 12, 31)), recurrence: rule, ..NewTask::default() }).unwrap();
        db.add_step("Паспорт", &id);
        id
    });
    a.syncer.sync(false).unwrap();
    b.syncer.sync(false).unwrap();
    let got = b.db();
    assert_eq!(got.task(&id).unwrap().recurrence().unwrap().day, Some(31));
    assert_eq!((got.steps_of(&id)[0].title(), got.theme(&View::MyDay).as_deref()), ("Паспорт", Some("space")));
    // Both finish the task offline: one next occurrence appears.
    let before = got.tasks().len();
    for d in [&a, &b] {
        d.edit(|db| db.set_done(&id, true));
    }
    for d in [&a, &b, &a] {
        d.syncer.sync(false).unwrap();
    }
    assert_eq!((a.db().tasks().len(), a.db().tasks()), (before + 1, b.db().tasks()));
    // The program and its connector sync at the same moment.
    let connector = syncer(&a.folder, &a.tokens, 0, false);
    a.add("Одна");
    thread::scope(|s| [&a.syncer, &connector].map(|x| s.spawn(|| x.sync(false).unwrap())).map(|t| t.join().unwrap()));
    b.syncer.sync(false).unwrap();
    assert_eq!(a.db().tasks(), b.db().tasks());
    wipe(&a);
    a.syncer.sync(false).unwrap();
}

fn lost_code(server: &str) {
    let (a, b) = (Device::new(server, 0), Device::new(server, 0));
    a.add("Паспорт");
    a.syncer.sync(false).unwrap();
    assert!(!b.syncer.unlock(&Keys::random()).unwrap());
    // The user starts over on one device; the other one needs the new code and keeps its tasks.
    b.syncer.sync(false).unwrap();
    let offline = a.add("Без сети");
    b.syncer.replace_key().unwrap();
    b.syncer.sync(false).unwrap();
    assert_eq!(b.db().settings[CODE_SAVED], false);
    for _ in 0..2 {
        assert_eq!(a.syncer.sync(false), Err(ApiError::NeedsKey));
    }
    assert!(a.syncer.keys().is_none());
    let keys = b.syncer.keys().unwrap();
    std::fs::write(CODE, keys.recovery_code()).unwrap();
    assert!(a.syncer.unlock(&keys).unwrap());
    for d in [&a, &b] {
        d.syncer.sync(true).unwrap();
    }
    assert!(b.db().task(&offline).is_some());
    wipe(&a);
    a.syncer.sync(false).unwrap();
}

/// Right after the first sign-in several syncs start at once. All of them must use the same key.
fn one_key(server: &str) {
    for n in 0..3 {
        let name = format!("r{}{n}", now() % 1_000_000_000);
        chaos(server, &format!("user={name}"));
        let d = Device::blank(server, &name, 0);
        thread::scope(|s| (0..4).for_each(|_| drop(s.spawn(|| d.syncer.sync(false).unwrap()))));
        let first = d.syncer.keys().unwrap().check;
        // The user starts over while syncs are running.
        let syncer = &d.syncer;
        thread::scope(|s| (0..4).for_each(|n| drop(s.spawn(move || if n == 1 { syncer.replace_key().unwrap() } else { syncer.sync(false).unwrap() }))));
        let second = Device::blank(server, &name, 0);
        assert_eq!(second.syncer.sync(false), Err(ApiError::NeedsKey));
        let keys = d.syncer.keys().unwrap();
        assert!(keys.check != first && second.syncer.unlock(&keys).unwrap());
    }
}

fn arrival(title: &str, from: &Device, live: &Live, to: &Device) -> u128 {
    let start = Instant::now();
    let id = from.add(title);
    live.nudge();
    while to.db().task(&id).is_none() {
        thread::sleep(Duration::from_millis(2));
        assert!(start.elapsed().as_secs() < 30, "{title} has not arrived");
    }
    start.elapsed().as_millis()
}

fn changes_arrive_at_once(server: &str) {
    let (a, b, mut dice) = (Device::new(server, 0), Device::new(server, 0), Dice(1));
    let start = |d: &Device| Live::start(d.syncer.clone(), |_| {}, |_, _| {});
    let (la, lb) = (start(&a), start(&b));
    thread::sleep(Duration::from_millis(1500));
    let mut times: Vec<u128> = (0..20).map(|n| {
        thread::sleep(Duration::from_millis(dice.roll(300)));
        if n % 2 == 0 { arrival("a", &a, &la, &b) } else { arrival("b", &b, &lb, &a) }
    }).collect();
    times.sort();
    println!("another device has an edit after {} ms, at most {} ms", times[10], times[19]);
    assert!(times[10] < 500 && times[19] < 1500, "{times:?}");
    // The network swallows a request, and nobody notices for some time.
    chaos(server, "swallow=1");
    let lost = arrival("lost", &a, &la, &b);
    println!("after a lost request it is there after {lost} ms");
    assert!((5000..9000).contains(&lost), "{lost}");
    // A third of the requests fail: it takes longer, but it never stops.
    chaos(server, "rate=0.35");
    let mut times: Vec<u128> = (0..12).map(|_| arrival("bad", &a, &la, &b)).collect();
    times.sort();
    println!("on a bad connection after {} ms, at most {} ms", times[6], times[11]);
    // The server is away for a while and comes back.
    chaos(server, "copy&restore&rate=0");
    arrival("after a restart", &b, &lb, &a);
    la.reconnect();
    lb.reconnect();
    assert!(arrival("after a change of the network", &a, &la, &b) < 5000);
    drop((la, lb));
    wipe(&a);
    a.syncer.sync(false).unwrap();
}

/// Five devices edit the same tasks while requests get lost, programs are closed, clocks are wrong and the server is
/// restored from a copy. At the end everyone must have the same data and every edit.
fn nothing_is_lost(server: &str) {
    let mut dice = Dice(number("ASTERLEO_TEST_SEED", 7.0) as u64);
    let mut devices: Vec<Device> = [0, 40 * 60_000, -3 * 3_600_000, 700, -86_400_000].into_iter().map(|skew| Device::new(server, skew)).collect();
    wipe(&devices[0]);
    // Few tasks: the devices often change the same one.
    (0..8).for_each(|n| drop(devices[0].add(&format!("start {n}"))));
    devices.iter().for_each(|d| d.syncer.sync(false).unwrap());

    let mut written: HashMap<(String, &str), Vec<(Moment, String)>> = HashMap::new();
    let (mut deleted, mut edited) = (HashMap::<String, Moment>::new(), HashMap::<String, Moment>::new());
    let mut lines: HashMap<String, HashSet<String>> = HashMap::new();
    let (mut removed, mut syncs): (Vec<(usize, TaskItem)>, Vec<thread::JoinHandle<()>>) = (Vec::new(), Vec::new());
    let (began, length) = (now(), (number("ASTERLEO_TEST_SECONDS", 20.0) * 1000.0) as i64);
    let (mut n, mut copied, mut restored) = (0, false, false);
    chaos(server, "rate=0.45");
    while now() < began + length {
        n += 1;
        let k = dice.roll(5) as usize;
        let (at, tasks) = (now(), devices[k].db().tasks());
        let mut wrote = |id: &str, field: &'static str, value: String| {
            written.entry((id.into(), field)).or_default().push((at, value));
            edited.insert(id.into(), at);
        };
        if !tasks.is_empty() {
            let (d, i) = (&devices[k], dice.roll(tasks.len() as u64) as usize);
            let (t, id) = (&tasks[i], tasks[i].id());
            match dice.roll(12) {
                0 | 1 if tasks.len() < 12 => wrote(&d.add(&format!("new {n}")), "title", format!("new {n}")),
                2 | 3 => {
                    d.edit(|db| db.change(Table::Tasks, id, [("title", format!("title {n}").into())]));
                    wrote(id, "title", format!("title {n}"));
                }
                4 => {
                    d.edit(|db| db.change(Table::Tasks, id, [("is_important", (!t.is_important()).into())]));
                    wrote(id, "important", (!t.is_important()).to_string());
                }
                5 => {
                    let due = Day::new(2027, 1, 1) + n;
                    d.edit(|db| db.set_due(id, Some(due)));
                    wrote(id, "due", due.iso());
                }
                6 | 7 => {
                    let line = format!("line {n}");
                    let text = if t.note().is_empty() { line.clone() } else { format!("{}\n{line}", t.note()) };
                    d.edit(|db| db.set_note(id, &text, t.note()));
                    edited.insert(id.into(), at);
                    lines.entry(id.into()).or_default().insert(line);
                }
                8 => {
                    d.edit(|db| db.set_done(id, !t.is_done()));
                    wrote(id, "done", (!t.is_done()).to_string());
                }
                9 if dice.roll(4) == 0 => {
                    // Moving a task is not an edit that brings it back, but undoing the deletion is.
                    d.edit(|db| db.reorder(Table::Tasks, tasks.clone(), i, 0));
                    removed.push((k, d.db().task(id).unwrap_or(t.clone())));
                    d.edit(|db| db.delete(Table::Tasks, id));
                    deleted.insert(id.into(), at);
                }
                10 if dice.roll(3) == 0 => devices[k].restart(),
                11 if !removed.is_empty() && dice.roll(2) == 0 => {
                    let (k, before) = removed.pop().unwrap();
                    if devices[k].db().task(before.id()).is_none() {
                        devices[k].edit(|db| db.restore(&before));
                        edited.insert(before.id().into(), at);
                    }
                }
                _ => {}
            }
        }
        // Often the next edit comes before the sync has finished.
        if dice.roll(3) > 0 {
            let (s, check) = (devices[k].syncer.clone(), dice.roll(10) == 0);
            syncs.push(thread::spawn(move || drop(s.sync(check))));
        }
        thread::sleep(Duration::from_millis(dice.roll(60)));
        let part = (now() - began) as f64 / length as f64;
        if !copied && part > 0.35 {
            chaos(server, "copy");
            copied = true;
        }
        if !restored && part > 0.7 {
            chaos(server, "restore");
            restored = true;
        }
    }
    syncs.into_iter().for_each(|s| s.join().unwrap());
    chaos(server, "rate=0");
    for _ in 0..3 {
        devices.iter().for_each(|d| d.syncer.sync(true).unwrap());
    }
    let (db, keys) = (devices[0].db(), devices[0].syncer.keys().unwrap());
    println!("{n} actions, {} tasks", db.tasks().len());
    for d in &devices {
        assert_eq!((d.db().pending(), d.db().main.digest(&keys)), (0, db.main.digest(&keys)));
        assert_eq!(d.db().tasks(), db.tasks(), "{}", d.server);
    }
    // Two devices may set the same field almost at once; which of them is later is known only up to the clocks.
    let close = 2500;
    for ((id, field), writes) in written.iter().filter(|((id, _), _)| !deleted.contains_key(id)) {
        let t = db.task(id).unwrap_or_else(|| panic!("task {id} is lost: {writes:?}"));
        let value = match *field {
            "title" => t.title().to_string(),
            "important" => t.is_important().to_string(),
            "due" => t.due().map(Day::iso).unwrap_or_default(),
            _ => t.is_done().to_string(),
        };
        let last = writes.last().unwrap().0;
        assert!(writes.iter().any(|(at, v)| *at >= last - close && *v == value), "{field} of {id} is {value}, not {writes:?}");
    }
    for (id, expected) in lines.iter().filter(|(id, _)| !deleted.contains_key(*id)) {
        let task = db.task(id).unwrap();
        let note: HashSet<String> = task.note().split('\n').map(Into::into).collect();
        assert!(note.is_superset(expected), "{:?} are not in the note of {id}", expected - &note);
    }
    for (id, at) in &deleted {
        let later = edited.get(id).copied().unwrap_or(0);
        assert!(later <= at + close || db.task(id).is_some(), "{id} was edited after it had been deleted");
        assert!(later >= at - close || db.task(id).is_none(), "{id} was deleted");
    }
}

/// Three people with two devices each, on a bad connection: they share lists, join them, change the secret and edit the same tasks.
/// The server is restored from a copy in between.
fn nothing_is_lost_between_people(server: &str) {
    chaos(server, "rate=0");
    let mut dice = Dice(number("ASTERLEO_TEST_SEED", 7.0) as u64 + 1000);
    let mut devices: Vec<Device> = Vec::new();
    for (n, skew) in [(0, [0, 40 * 60_000]), (1, [-3 * 3_600_000, 700]), (2, [0, -86_400_000])] {
        let name = format!("p{}{n}", now() % 1_000_000_000);
        chaos(server, &format!("user={name}"));
        let first = Device::blank(server, &name, skew[0]);
        first.syncer.sync(false).unwrap();
        let second = Device::blank(server, &name, skew[1]);
        assert!(second.syncer.unlock(&first.syncer.keys().unwrap()).unwrap());
        second.syncer.sync(false).unwrap();
        devices.extend([first, second]);
    }
    let lists: Vec<String> = ["Поездка", "Дом"].iter().map(|name| devices[0].edit(|db| db.add_list(name, None))).collect();
    let add = |d: &Device, list: &str, title: &str| d.edit(|db| db.add_task(NewTask { title, list: Some(list), ..NewTask::default() })).unwrap();
    for (n, list) in lists.iter().enumerate() {
        (0..3).for_each(|k| drop(add(&devices[0], list, &format!("start {n}{k}"))));
    }
    let join = |d: &Device, by: &Device, list: &str| -> Option<()> {
        let link = Link::find(&by.syncer.link(list).ok()?).unwrap();
        d.syncer.join(&link, "Гость").ok()
    };
    devices[0].syncer.share(&lists[0], "Лев").unwrap();
    devices[1].syncer.sync(false).unwrap();
    for n in [2, 4] {
        join(&devices[n], &devices[0], &lists[0]).unwrap();
        devices[n + 1].syncer.sync(false).unwrap();
        assert_eq!(devices[n + 1].db().open(&View::List(lists[0].clone()), Day::today()).len(), 3);
    }
    let look = devices[2].syncer.look(&Link::find(&devices[0].syncer.link(&lists[0]).unwrap()).unwrap()).unwrap();
    assert_eq!((look.name.as_str(), look.people.len(), look.tasks.len()), ("Поездка", 3, 3));

    let (mut titles, mut lines) = (HashMap::<String, Vec<(Moment, String)>>::new(), HashMap::<String, HashSet<String>>::new());
    let (mut moved, mut syncs) = (HashSet::<String>::new(), Vec::<thread::JoinHandle<()>>::new());
    let (began, length) = (now(), (number("ASTERLEO_TEST_SECONDS", 20.0) * 1000.0) as i64);
    let (mut n, mut copied, mut restored, mut deeds) = (0, false, false, [0; 3]);
    chaos(server, "rate=0.3");
    while now() < began + length {
        n += 1;
        let k = dice.roll(6) as usize;
        let (at, d) = (now(), &devices[k]);
        let (tasks, mine) = (d.db().tasks(), d.db().lists());
        let list = mine[dice.roll(mine.len() as u64) as usize].id().to_string();
        if let Some(t) = tasks.get(dice.roll(tasks.len().max(1) as u64) as usize) {
            match dice.roll(24) {
                0..=2 if tasks.len() < 20 => drop(titles.insert(add(d, &list, &format!("new {n}")), vec![(at, format!("new {n}"))])),
                3..=7 => {
                    d.edit(|db| db.change(Table::Tasks, t.id(), [("title", format!("title {n}").into())]));
                    titles.entry(t.id().into()).or_default().push((at, format!("title {n}")));
                }
                8..=11 => {
                    let line = format!("line {n}");
                    d.edit(|db| db.set_note(t.id(), &format!("{}\n{line}", t.note()), t.note()));
                    lines.entry(t.id().into()).or_default().insert(line);
                }
                12 | 13 => d.edit(|db| db.set_done(t.id(), !t.is_done())),
                14 => d.edit(|db| db.change(Table::Tasks, t.id(), [("is_important", (!t.is_important()).into())])),
                15 if t.list() != list && dice.roll(2) == 0 => {
                    d.edit(|db| db.change(Table::Tasks, t.id(), [("list_id", list.as_str().into())]));
                    moved.insert(t.id().into()); // if others edit it in the old place at that moment, it stays there for them, too
                }
                16 => devices[k].restart(),
                17 | 18 if k < 2 => deeds[0] += usize::from(d.syncer.share(&lists[1], "Лев").is_ok()),
                19 | 20 if k > 1 && devices[0].db().shared.contains_key(&lists[1]) && !d.db().shared.contains_key(&lists[1]) => deeds[1] += usize::from(join(d, &devices[0], &lists[1]).is_some()),
                21 if k < 2 => deeds[2] += usize::from(d.syncer.remove(&lists[0], &[]).is_ok()),
                _ => {}
            }
        }
        if dice.roll(3) > 0 {
            let (s, check) = (devices[k].syncer.clone(), dice.roll(10) == 0);
            syncs.push(thread::spawn(move || drop(s.sync(check))));
        }
        thread::sleep(Duration::from_millis(dice.roll(60)));
        let part = (now() - began) as f64 / length as f64;
        if !copied && part > 0.35 {
            chaos(server, "copy");
            copied = true;
        }
        if !restored && part > 0.7 {
            chaos(server, "restore");
            restored = true;
        }
    }
    syncs.into_iter().for_each(|s| s.join().unwrap());
    chaos(server, "rate=0");
    for _ in 0..4 {
        devices.iter().for_each(|d| d.syncer.sync(true).unwrap());
    }
    println!("{n} actions with shared lists: shared {}, joined {}, new secrets {}", deeds[0], deeds[1], deeds[2]);
    // Whoever has missed a new secret on the way gets a new link.
    for (n, d) in devices.iter().enumerate() {
        for list in d.db().shared.iter().filter(|(_, s)| s.locked).map(|(id, _)| id.clone()) {
            println!("device {n} needs a new link");
            join(d, &devices[0], &list).unwrap();
        }
    }
    for _ in 0..4 {
        devices.iter().for_each(|d| d.syncer.sync(true).unwrap());
    }
    for pair in devices.chunks(2) {
        assert_eq!(pair[0].db().tasks(), pair[1].db().tasks());
        assert_eq!(pair[0].db().lists(), pair[1].db().lists());
    }
    let common = |t: &TaskItem| (t.id().to_string(), t.title().to_string(), t.note().to_string(), t.is_done());
    for list in &lists {
        let all: Vec<(usize, Vec<_>)> = devices.iter().enumerate().filter(|(_, d)| d.db().shared.contains_key(list)).map(|(n, d)| (n, d.db().tasks().iter().filter(|t| t.list() == list && !moved.contains(t.id())).map(common).collect())).collect();
        for x in all.windows(2) {
            let other: Vec<_> = x[0].1.iter().filter(|t| !x[1].1.contains(t)).chain(x[1].1.iter().filter(|t| !x[0].1.contains(t))).collect();
            assert!(x[0].1 == x[1].1, "devices {} and {}: {other:?}", x[0].0, x[1].0);
        }
    }
    assert!(devices[4].db().shared.contains_key(&lists[0]) && devices.iter().all(|d| d.db().pending() == 0));
    let found: HashMap<String, TaskItem> = devices.iter().flat_map(|d| d.db().tasks()).map(|t| (t.id().into(), t)).collect();
    for (id, writes) in titles.iter().filter(|(id, _)| !moved.contains(*id)) {
        let t = found.get(id).unwrap_or_else(|| panic!("{id} is lost: {writes:?}"));
        assert!(writes.iter().any(|(at, x)| *at >= writes.last().unwrap().0 - 2500 && x == t.title()), "{} instead of {writes:?}", t.title());
    }
    for (id, expected) in lines.iter().filter(|(id, _)| !moved.contains(*id)) {
        let note: HashSet<String> = found[id].note().split('\n').map(Into::into).collect();
        assert!(note.is_superset(expected), "{:?} are not in the note of {id}", expected - &note);
    }
}
