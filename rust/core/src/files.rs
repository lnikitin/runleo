//! Files of tasks: how they are sealed and named, which of them a row has, and how they get to the server and back.
//! server/tools/asterleo.py explains the fields, rust/server/src/files.rs the requests.
//!
//! A file that the user adds is copied to the folder `files` next to the data file, so it can be sent later and opened at any time.
//! The field of the task is written when all of it has arrived: whoever sees the name can also get the file.

use crate::api::Who;
use crate::keys::{hex, random};
use crate::rows::{RowExt, number};
use crate::sync::Result;
use crate::{Api, ApiError, Database, Moment, Row, Syncer, Table, TaskItem, url_safe};
use aes_gcm::{Aes256Gcm, KeyInit, Nonce, aead::Aead, aead::Payload};
use base64::{Engine, prelude::BASE64_URL_SAFE_NO_PAD};
use serde_json::{Value, json};
use std::fs::{self, File};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::Duration;

/// The fields of a task with its files
pub(crate) const FILE: &str = "file/";
/// Bytes in one part
const PART: u64 = 1 << 20;
/// The server sees the length of a file rounded up to this.
const GRAIN: u64 = 1 << 14;
/// Files of one task
const MANY: usize = 100;
/// Parts that are on their way at the same time
const AT_ONCE: usize = 3;
/// What this device keeps to open it again
const KEPT: u64 = 500 << 20;

#[derive(Clone, PartialEq, Debug)]
pub struct Attachment {
    pub id: String,
    /// Every system can store it, and it does not pretend to be of another kind.
    pub name: String,
    pub size: u64,
    pub(crate) key: [u8; 32],
    pub at: Moment,
}

impl Attachment {
    /// Members of a shared list may write what they like, so only what can be a file counts.
    fn parse(field: &str, v: &Value) -> Option<Attachment> {
        let id = field.strip_prefix(FILE).filter(|id| id.len() == 32 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')))?;
        let v = v.as_object()?;
        let size = v.get("size").and_then(number).filter(|n| (0..1 << 40).contains(n))? as u64;
        let key = BASE64_URL_SAFE_NO_PAD.decode(v.get("key")?.as_str()?).ok()?.try_into().ok()?;
        Some(Attachment { id: id.into(), name: file_name(v.get("name")?.as_str()?), size, key, at: v.int("at").unwrap_or(0) })
    }

    fn value(&self) -> Value {
        json!({"name": self.name, "size": self.size, "key": url_safe(self.key), "at": self.at})
    }

    /// How much room it takes on the server
    pub(crate) fn length(&self) -> u64 {
        self.size.max(1).next_multiple_of(GRAIN)
    }

    pub(crate) fn parts(&self) -> u64 {
        self.length().div_ceil(PART)
    }

    fn cipher(&self, n: u64) -> (Aes256Gcm, String) {
        (Aes256Gcm::new(&self.key.into()), format!("asterleo/file/1/{}/{n}/{}", self.id, self.length()))
    }

    /// Part `n`, of which `text` is the content. Nobody can put it in another place or into another file, or cut the file off.
    pub(crate) fn seal(&self, n: u64, mut text: Vec<u8>, nonce: [u8; 12]) -> Vec<u8> {
        text.resize((self.length() - n * PART).min(PART) as usize, 0);
        let (cipher, aad) = self.cipher(n);
        let sealed = cipher.encrypt(Nonce::from_slice(&nonce), Payload { msg: &text, aad: aad.as_bytes() }).unwrap();
        [&[1][..], &nonce, &sealed].concat()
    }

    /// None if this is not part `n` of the file.
    pub(crate) fn open(&self, n: u64, sealed: &[u8]) -> Option<Vec<u8>> {
        if sealed.len() < 29 || sealed[0] != 1 {
            return None;
        }
        let (cipher, aad) = self.cipher(n);
        let mut text = cipher.decrypt(Nonce::from_slice(&sealed[1..13]), Payload { msg: &sealed[13..], aad: aad.as_bytes() }).ok()?;
        text.truncate(self.size.saturating_sub(n * PART) as usize);
        Some(text)
    }
}

/// A name that every system can store and that does not pretend to be of another kind.
pub fn file_name(name: &str) -> String {
    let hidden = |c: char| c.is_control() || matches!(c, '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2060}' | '\u{2066}'..='\u{2069}' | '\u{feff}');
    let name: String = name.chars().filter(|c| !hidden(*c)).map(|c| if "/\\:*?\"<>|".contains(c) { '_' } else { c }).collect();
    let name = name.trim_matches([' ', '.']);
    let (mut base, kind) = match name.rsplit_once('.') {
        Some((base, kind)) if kind.chars().count() <= 16 => (base, Some(kind)),
        _ => (name, None),
    };
    while base.len() > 180 {
        base = &base[..base.char_indices().next_back().unwrap().0]; // systems count bytes
    }
    let name = base.trim_end_matches([' ', '.']).to_string() + &kind.map_or(String::new(), |k| format!(".{k}"));
    let first = name.split('.').next().unwrap_or("").to_lowercase();
    let port = |x: &str| first.strip_prefix(x).is_some_and(|n| n.len() == 1 && ('1'..='9').contains(&n.chars().next().unwrap()));
    match name.as_str() {
        "" => "file".into(),
        _ if ["con", "prn", "aux", "nul"].contains(&first.as_str()) || port("com") || port("lpt") => format!("_{name}"),
        _ => name,
    }
}

/// What people read: 1.2 and true for MB, or false for KB
pub fn size_text(size: u64) -> (String, bool) {
    if size <= 999 << 10 {
        return (size.div_ceil(1024).max(1).to_string(), false);
    }
    let tenths = (size * 10 + (1 << 19)) >> 20;
    (if tenths < 100 { format!("{}.{}", tenths / 10, tenths % 10) } else { ((size + (1 << 19)) >> 20).to_string() }, true)
}

pub(crate) fn files(row: &Row) -> Vec<Attachment> {
    let mut found: Vec<Attachment> = row.iter().filter_map(|(f, v)| Attachment::parse(f, v)).collect();
    found.sort_by(|a, b| a.at.cmp(&b.at).then_with(|| a.id.cmp(&b.id)));
    found.truncate(MANY);
    found
}

/// What the server is told: the files that this row needs.
pub(crate) fn needed(row: &Row) -> Vec<String> {
    if row.is_deleted() { Vec::new() } else { files(row).into_iter().map(|f| f.id).collect() }
}

impl TaskItem {
    pub fn files(&self) -> Vec<Attachment> {
        files(&self.0)
    }
    pub fn has_files(&self) -> bool {
        self.0.iter().any(|(f, v)| f.starts_with(FILE) && v.is_object())
    }
}

/// Why a file is not sent
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum NoRoom {
    /// It is larger than the server allows.
    TooLarge,
    /// The files of the task are.
    TaskFull,
    /// The user has no room for more files.
    Full,
    /// It cannot be read, or the disk is full.
    Unreadable,
}

impl NoRoom {
    const ALL: [(NoRoom, &str); 4] = [(NoRoom::TooLarge, "large"), (NoRoom::TaskFull, "task"), (NoRoom::Full, "full"), (NoRoom::Unreadable, "unreadable")];
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum State {
    Waiting,
    /// The task has the file, and the server hears of it with the next sync.
    Sent,
    /// The server has to hear of it.
    Cancelled,
}

const STATES: [(State, &str); 3] = [(State::Waiting, "waiting"), (State::Sent, "sent"), (State::Cancelled, "cancelled")];

/// A file that is not on the server yet
#[derive(Clone, PartialEq, Debug)]
pub struct Upload {
    pub task: String,
    pub file: Attachment,
    pub problem: Option<NoRoom>,
    pub(crate) state: State,
}

/// What the server allows, and what is taken, in bytes
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Room {
    pub used: u64,
    pub limit: u64,
    /// One file, and all files of one task
    pub file: u64,
    pub task: u64,
}

impl Database {
    pub(crate) fn parse_files(&mut self, o: &Row) {
        for x in o.get("uploads").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object) {
            let Some(file) = Attachment::parse(&format!("{FILE}{}", x.text("id")), &Value::Object(x.clone())) else { continue };
            let state = STATES.iter().find(|(_, n)| *n == x.text("state")).map_or(State::Waiting, |(s, _)| *s);
            self.uploads.push(Upload { task: x.text("task").into(), file, problem: NoRoom::ALL.iter().find(|(_, n)| *n == x.text("problem")).map(|(p, _)| *p), state });
        }
        self.room = o.get("room").and_then(Value::as_object).map(Room::parse);
    }

    pub(crate) fn save_files(&self) -> (Value, Value) {
        let one = |u: &Upload| {
            let mut v = u.file.value();
            let more = v.as_object_mut().unwrap();
            more.insert("id".into(), u.file.id.as_str().into());
            more.insert("task".into(), u.task.as_str().into());
            more.insert("state".into(), STATES.iter().find(|(s, _)| *s == u.state).unwrap().1.into());
            if let Some(problem) = u.problem {
                more.insert("problem".into(), NoRoom::ALL.iter().find(|(p, _)| *p == problem).unwrap().1.into());
            }
            v
        };
        (self.uploads.iter().map(one).collect(), self.room.map_or(Value::Null, |r| json!({"used": r.used, "limit": r.limit, "file": r.file, "task": r.task})))
    }

    /// Whether the server keeps files. Until it has said so, nobody knows.
    pub fn allows_files(&self) -> bool {
        self.room.is_some_and(|r| r.limit > 0)
    }

    /// Files of this task that are still on their way
    pub fn uploads_of<'a>(&'a self, task: &'a str) -> impl Iterator<Item = &'a Upload> {
        self.uploads.iter().filter(move |u| u.task == task && u.state == State::Waiting)
    }

    /// The task has this file, or has had it, or it is on its way.
    pub(crate) fn knows_file(&self, task: &str, id: &str) -> bool {
        self.uploads.iter().any(|u| u.file.id == id) || self.main.row(Table::Tasks, task).is_some_and(|r| r.contains_key(&format!("{FILE}{id}")))
    }

    /// How many files are about to be sent
    pub fn waiting_files(&self) -> usize {
        self.uploads.iter().filter(|u| u.state == State::Waiting && u.problem.is_none()).count()
    }

    /// Files wait because there was no room for them.
    pub(crate) fn lacks_room(&self) -> bool {
        self.uploads.iter().any(|u| u.problem == Some(NoRoom::Full))
    }

    /// Whether a file of this size may be added to the task.
    pub fn check_file(&self, task: &str, size: u64) -> std::result::Result<(), NoRoom> {
        let Some(room) = self.room else { return Ok(()) };
        let own: Vec<u64> = self.task(task).iter().flat_map(TaskItem::files).map(|f| f.size).chain(self.uploads_of(task).map(|u| u.file.size)).collect();
        let waiting: u64 = self.uploads.iter().filter(|u| u.state == State::Waiting).map(|u| u.file.length()).sum();
        if size > room.file {
            Err(NoRoom::TooLarge)
        } else if own.iter().sum::<u64>() + size > room.task || own.len() >= MANY {
            Err(NoRoom::TaskFull)
        } else if room.used + waiting + size > room.limit {
            Err(NoRoom::Full)
        } else {
            Ok(())
        }
    }

    pub(crate) fn add_upload(&mut self, task: &str, name: &str, size: u64, known: Option<(String, [u8; 32])>) -> Attachment {
        let last = self.task(task).iter().flat_map(TaskItem::files).map(|f| f.at).chain(self.uploads_of(task).map(|u| u.file.at)).max().unwrap_or(0);
        let (id, key) = known.unwrap_or_else(|| (hex(&random::<16>()), random()));
        let file = Attachment { id, name: file_name(name), size, key, at: (self.time)().max(last + 1) };
        self.uploads.push(Upload { task: task.into(), file: file.clone(), problem: None, state: State::Waiting });
        self.touched = true;
        file
    }

    /// Everything of the file is on the server.
    fn arrived(&mut self, id: &str) {
        let Some(n) = self.uploads.iter().position(|u| u.file.id == id && u.state == State::Waiting) else { return };
        let Upload { task, file, .. } = self.uploads[n].clone();
        let there = self.task(&task).is_some();
        self.uploads[n].state = if there { State::Sent } else { State::Cancelled };
        self.touched = true;
        if there {
            self.apply(Table::Tasks, &task, Row::from_iter([(format!("{FILE}{id}"), file.value())]));
        }
    }

    pub fn remove_file(&mut self, task: &str, id: &str) {
        if let Some(u) = self.uploads.iter_mut().find(|u| u.file.id == id && u.state == State::Waiting) {
            u.state = State::Cancelled;
            self.touched = true;
        } else if self.task(task).is_some_and(|t| t.files().iter().any(|f| f.id == id)) {
            self.apply(Table::Tasks, task, Row::from_iter([(format!("{FILE}{id}"), Value::Null)]));
        }
    }

    /// The user wants to try again to send it.
    pub fn retry_file(&mut self, id: &str) {
        for u in self.uploads.iter_mut().filter(|u| u.file.id == id) {
            u.problem = None;
            self.touched = true;
        }
    }

    /// The next one that something can be done about
    pub(crate) fn next_upload(&self) -> Option<Upload> {
        let can_go = |u: &&Upload| match u.state {
            State::Waiting => u.problem.is_none() || self.task(&u.task).is_none(),
            State::Cancelled => true,
            State::Sent => {
                let place = self.place(Table::Tasks, &u.task);
                self.store(place.as_deref()).is_none_or(|s| !s.dirty[Table::Tasks as usize].contains(&u.task))
            }
        };
        self.uploads.iter().find(can_go).cloned()
    }

    fn drop_upload(&mut self, id: &str) {
        self.uploads.retain(|u| u.file.id != id);
        self.touched = true;
    }
}

impl Room {
    fn parse(o: &Row) -> Room {
        let n = |f: &str| o.int(f).unwrap_or(0).max(0) as u64;
        Room { used: n("used"), limit: n("limit"), file: n("file"), task: n("task") }
    }
}

/// Runs `body` for each of the parts, a few of them at once, until one fails for good.
fn each_part(parts: Vec<u64>, total: u64, progress: &(dyn Fn(f32) + Sync), body: impl Fn(u64) -> Result<()> + Sync) -> Result<()> {
    let (next, done, failure) = (AtomicUsize::new(0), AtomicUsize::new((total as usize).saturating_sub(parts.len())), Mutex::new(None));
    let work = || {
        while let Some(n) = parts.get(next.fetch_add(1, Ordering::Relaxed)) {
            let mut result = body(*n);
            for pause in [1, 2, 4] {
                if !matches!(result, Err(ApiError::Offline | ApiError::TooManyRequests)) || failure.lock().unwrap().is_some() {
                    break;
                }
                thread::sleep(Duration::from_secs(pause));
                result = body(*n);
            }
            if let Err(e) = result {
                failure.lock().unwrap().get_or_insert(e);
            }
            if failure.lock().unwrap().is_some() {
                return;
            }
            progress((done.fetch_add(1, Ordering::Relaxed) + 1) as f32 / total as f32);
        }
    };
    thread::scope(|s| {
        for _ in 1..AT_ONCE.min(parts.len()) {
            s.spawn(work);
        }
        work();
    });
    failure.into_inner().unwrap().map_or(Ok(()), Err)
}

impl Syncer {
    fn files_folder(&self) -> PathBuf {
        self.storage.folder().join("files")
    }

    /// Where a file is on this device, if it is
    pub fn local_file(&self, f: &Attachment) -> Option<PathBuf> {
        let path = self.files_folder().join(&f.id).join(&f.name);
        fs::metadata(&path).is_ok_and(|m| m.len() == f.size).then_some(path)
    }

    /// Adds a file to a task. It is sent by send_files().
    pub fn add_file(&self, task: &str, source: &Path) -> std::result::Result<Attachment, NoRoom> {
        let bad = |_| NoRoom::Unreadable;
        let mut content = File::open(source).map_err(bad)?;
        if !content.metadata().map_err(bad)?.is_file() {
            return Err(NoRoom::Unreadable);
        }
        self.add_content(task, &source.file_name().unwrap_or_default().to_string_lossy(), content.metadata().map_err(bad)?.len(), &mut content)
    }

    /// The user may have deleted files in the meantime, here or on another device: only the server knows how much room there is now.
    pub(crate) fn check_room(&self, task: &str, size: u64) -> std::result::Result<(), NoRoom> {
        match self.storage.read().check_file(task, size) {
            Err(NoRoom::Full) if self.ask_room().is_ok() => self.storage.read().check_file(task, size),
            known => known,
        }
    }

    pub fn add_content(&self, task: &str, name: &str, size: u64, content: &mut dyn Read) -> std::result::Result<Attachment, NoRoom> {
        self.check_room(task, size)?;
        self.add_known(task, name, content, None)
    }

    /// `known`: the id and the key, if they are not up to chance
    pub(crate) fn add_known(&self, task: &str, name: &str, content: &mut dyn Read, known: Option<(String, [u8; 32])>) -> std::result::Result<Attachment, NoRoom> {
        let partial = self.files_folder().join(format!("{}.tmp", hex(&random::<8>())));
        let copied = (|| {
            fs::create_dir_all(self.files_folder())?;
            let mut out = File::create(&partial)?;
            let size = std::io::copy(content, &mut out)?;
            out.sync_all()?;
            Ok::<_, std::io::Error>(size)
        })();
        let added = copied.map_err(|_| NoRoom::Unreadable).and_then(|size| {
            self.storage.edit(|db| {
                db.check_file(task, size)?;
                let file = db.add_upload(task, name, size, known);
                // Before the data file is saved: an upload in it always has its content.
                if self.keep(&partial, &file).is_err() {
                    db.drop_upload(&file.id);
                    return Err(NoRoom::Unreadable);
                }
                Ok(file)
            })
        });
        let _ = fs::remove_file(&partial);
        added
    }

    /// Puts the complete content where it belongs. It cannot be changed there by mistake: nobody would send the changes.
    fn keep(&self, partial: &Path, f: &Attachment) -> std::io::Result<PathBuf> {
        let folder = self.files_folder().join(&f.id);
        fs::create_dir_all(&folder)?;
        let path = folder.join(&f.name);
        fs::rename(partial, &path)?;
        if let Ok(about) = fs::metadata(&path) {
            let mut rights = about.permissions();
            rights.set_readonly(true);
            let _ = fs::set_permissions(&path, rights);
        }
        Ok(path)
    }

    fn forget_local(&self, id: &str) {
        let folder = self.files_folder().join(id);
        for f in fs::read_dir(&folder).into_iter().flatten().flatten() {
            if let Ok(about) = f.metadata() {
                let mut rights = about.permissions();
                #[allow(clippy::permissions_set_readonly_false)] // Windows does not delete it otherwise
                rights.set_readonly(false);
                let _ = fs::set_permissions(f.path(), rights);
            }
        }
        let _ = fs::remove_dir_all(folder);
    }

    /// Sends what is waiting, one file after the other. An upload that has been broken off goes on where it was. `progress` gets the id and
    /// a part of 1, and None when the file is over; `arrived` is called when there is something for the next sync.
    pub fn send_files(&self, progress: &(dyn Fn(&str, Option<f32>) + Sync), arrived: &dyn Fn()) -> Result<()> {
        let mut changed = false;
        while let Some(u) = self.storage.read().next_upload() {
            let Some(token) = self.tokens.token() else { return Ok(()) };
            let (db, id) = (self.storage.read(), u.file.id.as_str());
            let api = self.api(&db.server);
            let needed = || db.task(&u.task).is_some_and(|t| t.files().iter().any(|f| f.id == id));
            match u.state {
                State::Waiting if db.task(&u.task).is_some() => {
                    let result = self.send_file(&api, &token, &u.file, &|part| progress(id, Some(part)));
                    progress(id, None);
                    let problem = match result {
                        Ok(true) => {
                            self.storage.edit(|db| db.arrived(id));
                            arrived();
                            None
                        }
                        Ok(false) => None, // cancelled
                        Err(ApiError::LimitReached) => Some(NoRoom::TooLarge),
                        Err(ApiError::Server(507)) => Some(NoRoom::Full),
                        Err(ApiError::Damaged) => Some(NoRoom::Unreadable),
                        Err(e) => return Err(e),
                    };
                    if let Some(problem) = problem {
                        self.storage.edit(|db| {
                            db.touched = true;
                            db.uploads.iter_mut().filter(|u| u.file.id == id).for_each(|u| u.problem = Some(problem));
                        });
                    }
                }
                State::Sent if needed() => self.storage.edit(|db| db.drop_upload(id)),
                // Cancelled, or somebody has deleted the task in the meantime.
                _ => {
                    match api.call(&format!("files/{id}/delete"), Some(json!({})), Some(Who::Token(&token))) {
                        Ok(_) | Err(ApiError::Server(_)) => {}
                        Err(e) => return Err(e),
                    }
                    self.storage.edit(|db| db.drop_upload(id));
                    if !needed() {
                        self.forget_local(id);
                    }
                }
            }
            changed = true;
        }
        if changed { self.ask_room() } else { Ok(()) }
    }

    /// False if the user has cancelled it.
    fn send_file(&self, api: &Api, token: &str, f: &Attachment, progress: &(dyn Fn(f32) + Sync)) -> Result<bool> {
        let path = self.local_file(f).ok_or(ApiError::Damaged)?;
        let r = api.call(&format!("files/{}", f.id), Some(json!({"size": f.length()})), Some(Who::Token(token)))?;
        let have = r.get("have").and_then(Value::as_str).filter(|h| h.len() as u64 == f.parts()).ok_or(ApiError::NotAsterleo)?;
        let waits = || self.storage.read().uploads.iter().any(|u| u.file.id == f.id && u.state == State::Waiting);
        let missing: Vec<u64> = have.bytes().zip(0..).filter(|(b, _)| *b != b'1').map(|(_, n)| n).collect();
        progress(1.0 - missing.len() as f32 / f.parts() as f32);
        let cancelled = Mutex::new(false);
        each_part(missing, f.parts(), progress, |n| {
            if !waits() {
                *cancelled.lock().unwrap() = true;
            }
            if *cancelled.lock().unwrap() {
                return Ok(());
            }
            let mut text = Vec::new();
            let read = File::open(&path).and_then(|mut x| {
                x.seek(SeekFrom::Start(n * PART))?;
                x.take(PART).read_to_end(&mut text)
            });
            if read.is_err() || text.len() as u64 != f.size.saturating_sub(n * PART).min(PART) {
                return Err(ApiError::Damaged);
            }
            api.part(&f.id, n, token, Some(&f.seal(n, text, random()))).map(drop)
        })?;
        Ok(!cancelled.into_inner().unwrap())
    }

    /// Gets a file from the server if it is not here yet.
    pub fn fetch_file(&self, f: &Attachment, progress: &(dyn Fn(f32) + Sync)) -> Result<PathBuf> {
        if let Some(path) = self.local_file(f) {
            return Ok(path);
        }
        let token = self.tokens.token().ok_or(ApiError::Unauthorized)?;
        let api = self.api(&self.storage.read().server);
        let partial = self.files_folder().join(format!("{}.tmp", hex(&random::<8>())));
        let full = |_| ApiError::DiskFull;
        let result = (|| {
            fs::create_dir_all(self.files_folder()).map_err(full)?;
            let out = File::create(&partial).map_err(full)?;
            out.set_len(f.size).map_err(full)?;
            let out = Mutex::new(out);
            each_part((0..f.parts()).collect(), f.parts(), progress, |n| {
                let part = api.part(&f.id, n, &token, None)?;
                let is_newer = part.first().is_some_and(|b| *b != 1); // sealed by a newer app
                let text = f.open(n, &part).ok_or(if is_newer { ApiError::OldApp } else { ApiError::Damaged })?;
                let mut out = out.lock().unwrap();
                out.seek(SeekFrom::Start(n * PART)).and_then(|_| out.write_all(&text)).map_err(full)
            })?;
            drop(out);
            self.keep(&partial, f).map_err(full)
        })();
        let _ = fs::remove_file(&partial);
        result
    }

    /// Asks the server how much room there is.
    pub fn ask_room(&self) -> Result<()> {
        let Some(token) = self.tokens.token() else { return Ok(()) };
        let db = self.storage.read();
        let room = match self.api(&db.server).call("files", None, Some(Who::Token(&token))) {
            Ok(r) => Some(Room::parse(&r)),
            Err(ApiError::Server(404)) => None, // an older server
            Err(e) => return Err(e),
        };
        if db.room != room {
            self.storage.edit(|now| {
                if now.session == db.session {
                    if room.zip(now.room).is_some_and(|(new, old)| new.used < old.used || new.limit > old.limit) {
                        now.uploads.iter_mut().filter(|u| u.problem == Some(NoRoom::Full)).for_each(|u| u.problem = None);
                    }
                    now.room = room;
                    now.touched = true;
                }
            });
        }
        Ok(())
    }

    /// Deletes the copies of files that no task has any more, and the oldest ones if they take up much space.
    pub fn tidy_files(&self) {
        let db = self.storage.read();
        let waiting: Vec<&str> = db.uploads.iter().map(|u| u.file.id.as_str()).collect();
        let known: std::collections::HashSet<String> = db.tasks().iter().flat_map(TaskItem::files).map(|f| f.id).collect();
        let mut kept = Vec::new();
        for entry in fs::read_dir(self.files_folder()).into_iter().flatten().flatten() {
            let (id, Ok(about)) = (entry.file_name().to_string_lossy().to_string(), entry.metadata()) else { continue };
            let changed = about.modified().ok();
            if !about.is_dir() {
                if changed.is_some_and(|t| t.elapsed().is_ok_and(|t| t.as_secs() > 24 * 3600)) {
                    let _ = fs::remove_file(entry.path()); // the program was stopped in the middle
                }
            } else if waiting.contains(&id.as_str()) {
            } else if known.contains(&id) {
                let size: u64 = fs::read_dir(entry.path()).into_iter().flatten().flatten().filter_map(|f| Some(f.metadata().ok()?.len())).sum();
                kept.push((changed, id, size));
            } else {
                self.forget_local(&id);
            }
        }
        kept.sort_by_key(|x| std::cmp::Reverse(x.0));
        let mut size = 0;
        for (_, id, more) in kept {
            size += more;
            if size > KEPT {
                self.forget_local(&id);
            }
        }
    }

    pub(crate) fn forget_files(&self) {
        for entry in fs::read_dir(self.files_folder()).into_iter().flatten().flatten() {
            self.forget_local(&entry.file_name().to_string_lossy());
            let _ = fs::remove_file(entry.path());
        }
    }
}
