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
    changes_arrive_at_once(&server);
    nothing_is_lost(&server);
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
    let start = |d: &Device| Live::start(d.syncer.clone(), |_| {});
    let (la, lb) = (start(&a), start(&b));
    thread::sleep(Duration::from_millis(1500));
    let mut times: Vec<u128> = (0..20).map(|n| {
        thread::sleep(Duration::from_millis(dice.roll(300)));
        if n % 2 == 0 { arrival("a", &a, &la, &b) } else { arrival("b", &b, &lb, &a) }
    }).collect();
    times.sort();
    println!("another device has an edit after {} ms, at most {} ms", times[10], times[19]);
    assert!(times[10] < 500 && times[19] < 1500, "{times:?}");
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
        assert_eq!((d.db().pending(), d.db().digest(&keys)), (0, db.digest(&keys)));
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
