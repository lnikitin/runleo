//! Import from Microsoft To Do. The device asks Microsoft itself: neither the permission nor the tasks pass through our
//! server. The rules are the same as in server/tools/import_ms_todo.py and asterleo.py.

use crate::api::fetch;
use crate::keys::named_in;
use crate::rows::{RowExt, short_note};
use crate::files::files;
use crate::{Day, Frequency, Keys, Moment, Recurrence, Row, Syncer, Table, join_text, sha256, url_safe};
use chrono::{TimeZone, Timelike};
use serde_json::{Value, json};
use std::collections::HashSet;
use std::thread;
use std::time::Duration;

/// The app registration at Microsoft that the server uses.
#[derive(Clone, PartialEq, Debug)]
pub struct TodoAccess {
    pub client: String,
    pub tenant: String,
}

/// What Microsoft had, as rows of Asterleo, and the tasks that need a look.
#[derive(Default, Clone)]
pub struct TodoData {
    /// Lists, then tasks, then steps
    pub rows: Vec<(Table, Row)>,
    /// Tasks that Asterleo repeats in a simpler way.
    pub recurrence: Vec<String>,
    /// Tasks whose files are still only at Microsoft
    pub attachments: Vec<String>,
    /// The same tasks with their places there
    pub(crate) files: Vec<(String, String)>,
}

/// Numbers of tasks.
#[derive(Default, Clone, Copy, PartialEq, Eq, Debug)]
pub struct Brought {
    pub added: usize,
    pub changed: usize,
    pub same: usize,
    pub deleted: usize,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum ImportError {
    Offline,
    /// The user has pressed Cancel, at Microsoft or here.
    Cancelled,
    /// Microsoft does not let the app read the tasks of this account.
    Refused,
    Failed(u16),
}

type Result<T> = std::result::Result<T, ImportError>;

pub struct MicrosoftToDo {
    access: TodoAccess,
    login: String,
    graph: String,
    agent: ureq::Agent,
}

const SCOPE: &str = "https://graph.microsoft.com/Tasks.Read";
const REDIRECT: &str = "asterleo://import";
const PAGE: usize = 100;
const ATTEMPTS: u32 = 6;

fn encode(text: &str) -> String {
    text.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-._~".contains(&b) { char::from(b).to_string() } else { format!("%{b:02X}") }).collect()
}

fn form(fields: &[(&str, &str)]) -> String {
    fields.iter().map(|(k, v)| format!("{k}={}", encode(v))).collect::<Vec<_>>().join("&")
}

impl MicrosoftToDo {
    pub fn new(access: TodoAccess, agent: &ureq::Agent) -> Self {
        // Automated tests ask a stand-in for Microsoft.
        let test = std::env::var("ASTERLEO_TEST_MICROSOFT").ok().filter(|_| cfg!(debug_assertions));
        match test {
            Some(address) => Self::stand_in(access, &address, agent),
            None => MicrosoftToDo { access, login: "https://login.microsoftonline.com".into(), graph: "https://graph.microsoft.com/v1.0".into(), agent: agent.clone() },
        }
    }

    /// server/tests/fake_microsoft.py
    #[doc(hidden)]
    pub fn stand_in(access: TodoAccess, address: &str, agent: &ureq::Agent) -> Self {
        MicrosoftToDo { access, login: address.into(), graph: format!("{address}/v1.0"), agent: agent.clone() }
    }

    fn base(&self) -> String {
        format!("{}/{}/oauth2/v2.0", self.login, encode(&self.access.tenant))
    }

    /// Address of the page where the user signs in at Microsoft.
    pub fn sign_in_url(&self, state: &str, verifier: &str) -> String {
        let query = form(&[
            ("client_id", &self.access.client), ("response_type", "code"), ("redirect_uri", REDIRECT), ("response_mode", "query"), ("scope", SCOPE),
            ("state", state), ("code_challenge", &url_safe(sha256(verifier))), ("code_challenge_method", "S256"), ("prompt", "select_account"),
        ]);
        format!("{}/authorize?{query}", self.base())
    }

    /// Exchanges the one-time code for a token that can only read tasks. The program forgets it after the import.
    pub fn token(&self, code: &str, verifier: &str) -> Result<String> {
        let body = form(&[
            ("client_id", &self.access.client), ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", REDIRECT), ("code_verifier", verifier), ("scope", SCOPE),
        ]);
        let (status, reply) = self.call(&format!("{}/token", self.base()), None, Some(&body))?;
        match reply.text("access_token") {
            "" => Err(if (400..500).contains(&status) { ImportError::Refused } else { ImportError::Failed(status) }),
            token => Ok(token.into()),
        }
    }

    fn call(&self, address: &str, token: Option<&str>, body: Option<&str>) -> Result<(u16, Row)> {
        self.load(address, token, body).map(|(status, data)| (status, serde_json::from_slice(&data).unwrap_or_default()))
    }

    fn load(&self, address: &str, token: Option<&str>, body: Option<&str>) -> Result<(u16, Vec<u8>)> {
        let bearer = token.map(|t| format!("Bearer {t}"));
        let mut headers: Vec<(&str, &str)> = Vec::new();
        if let Some(bearer) = &bearer {
            headers.extend([("Authorization", bearer.as_str()), ("Prefer", "outlook.timezone=\"UTC\", outlook.body-content-type=\"text\"")]);
        }
        for attempt in 0..=ATTEMPTS {
            match fetch(&self.agent, address, &headers, body.map(|b| ("application/x-www-form-urlencoded", b))) {
                Some((429 | 500 | 502 | 503 | 504, wait, _)) if attempt < ATTEMPTS => {
                    let wait = wait.and_then(|w| w.parse().ok()).unwrap_or(f64::from(1 << attempt));
                    thread::sleep(Duration::from_secs_f64(wait.clamp(0.0, 60.0)));
                }
                Some((status, _, data)) => return Ok((status, data)),
                // The code works only once: the request for the token is not repeated.
                None if body.is_some() || attempt == ATTEMPTS => break,
                None => thread::sleep(Duration::from_millis(500 << attempt)),
            }
        }
        Err(ImportError::Offline)
    }

    /// None if Microsoft does not understand the question.
    fn pages(&self, first: String, token: &str) -> Result<Option<Vec<Row>>> {
        let (mut rows, mut next) = (Vec::new(), Some(first));
        while let Some(address) = next {
            if !address.starts_with(&format!("{}/", self.graph)) {
                return Err(ImportError::Failed(0)); // the token goes to Microsoft only
            }
            let (status, mut reply) = self.call(&address, Some(token), None)?;
            match status {
                200 => {}
                400 => return Ok(None),
                401 | 403 | 404 => return Err(ImportError::Refused),
                _ => return Err(ImportError::Failed(status)),
            }
            next = reply.get("@odata.nextLink").and_then(Value::as_str).map(Into::into);
            if let Some(Value::Array(values)) = reply.remove("value") {
                rows.extend(values.into_iter().filter_map(|v| if let Value::Object(o) = v { Some(o) } else { None }));
            }
        }
        Ok(Some(rows))
    }

    /// Microsoft sometimes leaves out the link to the next page of lists, so it is asked for the rest until nothing new comes.
    fn lists(&self, token: &str) -> Result<Vec<Row>> {
        let (mut lists, mut known) = (Vec::new(), HashSet::new());
        loop {
            let skip = if lists.is_empty() { String::new() } else { format!("&$skip={}", lists.len()) };
            let found = self.pages(format!("{}/me/todo/lists?$top={PAGE}{skip}", self.graph), token)?.unwrap_or_default();
            let new: Vec<Row> = found.into_iter().filter(|l| known.insert(l.id().to_string())).collect();
            if new.is_empty() {
                return Ok(lists);
            }
            lists.extend(new);
        }
    }

    /// All lists with their tasks and steps. `progress` gets the number of lists read, of all lists and of tasks, and
    /// returns false if the user does not want to go on.
    pub fn read(&self, token: &str, progress: impl Fn(usize, usize, usize) -> bool) -> Result<Vec<Row>> {
        let (mut lists, mut count) = (self.lists(token)?, 0);
        let all = lists.len();
        for (i, list) in lists.iter_mut().enumerate() {
            if !progress(i, all, count) {
                return Err(ImportError::Cancelled);
            }
            let base = format!("{}/me/todo/lists/{}/tasks", self.graph, encode(list.id()));
            let tasks = match self.pages(format!("{base}?$top={PAGE}&$expand=checklistItems"), token)? {
                Some(tasks) => tasks,
                None => {
                    let mut tasks = self.pages(format!("{base}?$top={PAGE}"), token)?.ok_or(ImportError::Failed(400))?;
                    for task in &mut tasks {
                        let steps = self.pages(format!("{base}/{}/checklistItems", encode(task.id())), token)?.unwrap_or_default();
                        task.insert("checklistItems".into(), steps.into());
                    }
                    tasks
                }
            };
            count += tasks.len();
            list.insert("tasks".into(), tasks.into());
        }
        if progress(all, all, count) { Ok(lists) } else { Err(ImportError::Cancelled) }
    }

    /// Ids, names and sizes of the files of a task. The sizes are not exact.
    fn files(&self, token: &str, task: &str) -> Result<Vec<(String, String, u64)>> {
        let found = self.pages(format!("{}/me/todo/{task}/attachments", self.graph), token)?.unwrap_or_default();
        let files = found.iter().filter(|f| f.get("@odata.type").and_then(Value::as_str).is_none_or(|t| t.ends_with("taskFileAttachment")));
        Ok(files.map(|f| (f.id().to_string(), f.text("name").to_string(), f.int("size").unwrap_or(0).max(0) as u64)).collect())
    }

    fn content(&self, token: &str, task: &str, file: &str) -> Result<Vec<u8>> {
        match self.load(&format!("{}/me/todo/{task}/attachments/{}/$value", self.graph, encode(file)), Some(token), None)? {
            (200, data) => Ok(data),
            (401 | 403 | 404, _) => Err(ImportError::Refused),
            (status, _) => Err(ImportError::Failed(status)),
        }
    }
}

impl Syncer {
    /// Brings the files of the tasks in `data`, which are here already, and returns how many. They are sent to the server like any other
    /// file. `data.attachments` keeps the tasks whose files have not all come. `progress` is asked before each file: it gets the number of
    /// tasks and returns false if the user does not want to go on.
    pub fn bring_files(&self, microsoft: &MicrosoftToDo, token: &str, data: &mut TodoData, progress: impl Fn(usize, usize) -> bool) -> usize {
        let _ = self.ask_room();
        let Some(keys) = self.keys().filter(|_| self.storage.read().allows_files()) else { return 0 };
        let (mut added, mut left, mut goes_on) = (0, Vec::new(), true);
        for (i, (task, place)) in data.files.iter().enumerate() {
            let db = self.storage.read();
            if db.main.live(Table::Tasks, task).is_none() {
                // A deleted one has no files if the user brings it back. What happens to a task in a shared list is up to its members.
                if db.task(task).is_none() && db.main.row(Table::Tasks, task).is_some_and(|r| files(r).is_empty()) {
                    left.push(task.clone());
                }
                continue;
            }
            drop(db);
            let next = || progress(i, data.files.len());
            let all = goes_on && next() && self.bring_files_of(microsoft, token, &keys, task, place, &mut added, &next).unwrap_or_else(|e| {
                goes_on = e != ImportError::Offline;
                false
            });
            if !all {
                left.push(task.clone());
            }
        }
        data.attachments = left;
        added
    }

    /// False if there was no room for some of them.
    #[allow(clippy::too_many_arguments)]
    fn bring_files_of(&self, microsoft: &MicrosoftToDo, token: &str, keys: &Keys, task: &str, place: &str, added: &mut usize, next: &dyn Fn() -> bool) -> Result<bool> {
        let mut all = true;
        for (source, name, size) in microsoft.files(token, place)? {
            let (id, key) = keys.file(&source);
            // Here already, or the user has removed it here.
            if self.storage.read().knows_file(task, &id) {
                continue;
            }
            let came = next() && self.check_room(task, size).is_ok() && {
                let content = microsoft.content(token, place, &source)?;
                self.add_known(task, &name, &mut content.as_slice(), Some((id, key))).is_ok()
            };
            *added += usize::from(came);
            all &= came;
        }
        Ok(all)
    }
}

// Conversion

fn id_of(source: &str) -> String {
    named_in(source, 0x6f1c1d0e_4a57_4c55_9d5b_0f6f3f0f2a11)
}

/// Date and time as Microsoft writes them: 2026-03-01T01:30:00.1234567, sometimes with a Z.
struct Written {
    day: Day,
    /// Milliseconds after midnight
    time: i64,
}

impl Written {
    fn parse(text: &str) -> Option<Written> {
        let day = Day::parse(text)?;
        let time = text.split('T').nth(1)?.split('Z').next()?;
        let (clock, fraction) = time.split_once('.').unwrap_or((time, ""));
        let clock: Vec<i64> = clock.split(':').filter_map(|x| x.parse().ok()).collect();
        let [hours, minutes, ..] = clock[..] else { return None };
        let fraction = format!("{fraction}000").get(..3).and_then(|f| f.parse().ok()).unwrap_or(0);
        Some(Written { day, time: (hours * 60 + minutes) * 60_000 + clock.get(2).unwrap_or(&0) * 1000 + fraction })
    }

    /// Microsoft is asked for UTC and answers in UTC.
    fn utc(&self) -> Moment {
        i64::from(self.day.0) * 86_400_000 + self.time
    }
}

fn written(row: &Row, field: &str) -> Option<Written> {
    Written::parse(row.get(field)?.as_object()?.text("dateTime"))
}

fn created(row: &Row, field: &str) -> Option<Moment> {
    Written::parse(row.text(field)).map(|w| w.utc())
}

/// To Do keeps a date as the midnight of the place where the user has chosen it.
fn date<Z: TimeZone>(w: Written, local: &Z) -> Day {
    if w.time < 60_000 {
        return w.day;
    }
    let at = w.utc();
    if local.timestamp_millis_opt(at).single().is_some_and(|t| t.hour() == 0 && t.minute() == 0) {
        return Day::at_in(at, local);
    }
    Day(((at + 43_200_000) / 86_400_000) as i32) // chosen in another time zone
}

/// The text of a page. Only what To Do writes itself has to come out well.
fn plain(html: &str) -> String {
    let (mut out, mut rest) = (String::new(), html);
    while let Some(start) = rest.find('<') {
        out += &rest[..start];
        let Some(end) = rest[start..].find('>') else {
            out += &rest[start..];
            rest = "";
            break;
        };
        let tag = rest[start + 1..start + end].to_ascii_lowercase();
        rest = &rest[start + end + 1..];
        let name: String = tag.chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '/').collect();
        match name.as_str() {
            "head" | "style" | "script" => {
                let close = rest.to_ascii_lowercase().find(&format!("</{name}>"));
                rest = close.map_or("", |i| &rest[i + name.len() + 3..]);
            }
            "br" | "br/" | "/p" | "/div" | "/li" | "/tr" | "/h1" | "/h2" | "/h3" | "/h4" | "/h5" | "/h6" => out.push('\n'),
            _ => {}
        }
    }
    out += rest;
    [("nbsp", " "), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("#39", "'"), ("amp", "&")].iter().fold(out, |text, (name, sign)| text.replace(&format!("&{name};"), sign))
}

fn note(body: Option<&Row>) -> String {
    let Some(body) = body else { return String::new() };
    let text = body.text("content").replace("\r\n", "\n");
    short_note(if body.text("contentType") == "html" { plain(&text) } else { text }.trim())
}

/// The rule and whether it says exactly the same.
fn recurrence(v: Option<&Row>) -> (Option<Recurrence>, bool) {
    let Some(p) = v.and_then(|v| v.get("pattern")?.as_object()) else { return (None, true) };
    let kind = p.text("type");
    let frequency = match kind {
        "daily" => Frequency::Daily,
        "weekly" => Frequency::Weekly,
        "absoluteMonthly" | "relativeMonthly" => Frequency::Monthly,
        "absoluteYearly" | "relativeYearly" => Frequency::Yearly,
        _ => return (None, false),
    };
    let names = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"];
    let days = p.get("daysOfWeek").and_then(Value::as_array).into_iter().flatten().filter(|_| frequency == Frequency::Weekly);
    let days = days.filter_map(|d| names.iter().position(|n| d.as_str().is_some_and(|d| d.eq_ignore_ascii_case(n)))).map(|i| i as i32 + 1);
    let rule = Recurrence::new(frequency, p.int("interval").unwrap_or(1) as i32, days);
    let day = p.int("dayOfMonth").filter(|d| *d > 0 && kind.starts_with("absolute")).map(|d| d as i32);
    let end = v.and_then(|v| v.get("range")?.as_object()?.get("type")?.as_str()).unwrap_or("noEnd");
    (Some(Recurrence { day, ..rule }), !kind.starts_with("relative") && end == "noEnd")
}

fn items(row: &Row, field: &str) -> Vec<Row> {
    row.get(field).and_then(Value::as_array).into_iter().flatten().filter_map(|x| x.as_object().cloned()).collect()
}

/// `home` is the default list of Asterleo.
pub fn convert<Z: TimeZone>(lists: &[Row], home: &str, local: &Z) -> TodoData {
    let mut data = TodoData::default();
    let (mut all_lists, mut all_tasks, mut all_steps) = (Vec::new(), Vec::new(), Vec::new());
    for (i, list) in lists.iter().enumerate() {
        let (kind, tasks) = (list.text("wellknownListName"), items(list, "tasks"));
        if kind == "flaggedEmails" && tasks.is_empty() {
            continue; // everybody has this list, and few use it
        }
        let list_id = if kind == "defaultList" { home.to_string() } else { id_of(list.id()) };
        if kind != "defaultList" {
            // Microsoft does not say when a list was changed.
            all_lists.push(json!({"id": list_id, "name": list.text("displayName"), "position": i + 1, "show_completed": true, "created_at": 1, "updated_at": 1}));
        }
        // To Do puts new tasks at the top.
        let mut tasks: Vec<(Moment, Row)> = tasks.into_iter().map(|t| (created(&t, "createdDateTime").unwrap_or(0), t)).collect();
        tasks.sort_by_key(|(at, _)| std::cmp::Reverse(*at));
        for (n, (at, t)) in tasks.iter().enumerate() {
            let task = id_of(t.id());
            let changed = created(t, "lastModifiedDateTime").unwrap_or(*at);
            let done = t.text("status") == "completed";
            let (rule, exact) = recurrence(t.get("recurrence").and_then(Value::as_object));
            if !exact {
                data.recurrence.push(task.clone());
            }
            if t.flag("hasAttachments") {
                data.attachments.push(task.clone());
                data.files.push((task.clone(), format!("lists/{}/tasks/{}", encode(list.id()), encode(t.id()))));
            }
            all_tasks.push(json!({
                "id": task, "list_id": list_id, "title": t.text("title"), "note": note(t.get("body").and_then(Value::as_object)),
                "is_completed": done, "is_important": t.text("importance") == "high",
                "completed_at": done.then(|| written(t, "completedDateTime").map_or(changed, |w| w.utc())),
                "due_date": written(t, "dueDateTime").map(|w| date(w, local).iso()),
                "reminder_at": written(t, "reminderDateTime").filter(|_| t.flag("isReminderOn")).map(|w| w.utc()),
                "recurrence": rule.map(|r| r.encode()), "position": n, "created_at": at, "updated_at": changed,
            }));
            let mut steps: Vec<(Moment, Row)> = items(t, "checklistItems").into_iter().map(|s| (created(&s, "createdDateTime").unwrap_or(0), s)).collect();
            steps.sort_by_key(|(at, _)| *at);
            all_steps.extend(steps.iter().enumerate().map(|(k, (_, s))| {
                json!({"id": id_of(&format!("{}/{}", t.id(), s.id())), "task_id": task, "title": s.text("displayName"), "is_completed": s.flag("isChecked"),
                       "position": k, "created_at": at, "updated_at": changed})
            }));
        }
    }
    for (t, rows) in [(Table::Lists, all_lists), (Table::Tasks, all_tasks), (Table::Steps, all_steps)] {
        data.rows.extend(rows.into_iter().filter_map(|r| if let Value::Object(r) = r { Some((t, r)) } else { None }));
    }
    data
}

// A repeated import

/// What belongs together. A repeated import looks at each of these parts on its own.
fn parts(t: Table) -> &'static [&'static [&'static str]] {
    match t {
        Table::Lists => &[&["name"]],
        Table::Tasks => &[&["title"], &["note"], &["is_completed", "completed_at"], &["is_important"], &["due_date", "recurrence"], &["reminder_at"]],
        _ => &[&["title"], &["is_completed"]],
    }
}

fn mark(row: &Row, part: &[&str]) -> String {
    let texts: Vec<String> = part.iter().filter(|f| **f != "completed_at").map(|f| match row.get(*f) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Bool(b)) => u8::from(*b).to_string(),
        Some(Value::Number(_)) => row.int(f).unwrap_or(0).to_string(),
        _ => String::new(),
    }).collect();
    url_safe(&sha256(texts.join("/"))[..3])
}

/// The field `todo`: four characters for each part as it was in the other app.
pub(crate) fn marks(row: &Row, t: Table) -> String {
    parts(t).iter().map(|p| mark(row, p)).collect()
}

/// The fields that a repeated import changes in this row. What has been changed only here stays. If a part has been
/// changed in both apps, the later change wins, but of two notes nothing is lost.
pub(crate) fn imported(old: &Row, new: &Row, t: Table) -> Row {
    let (before, now, mut fields) = (old.text("todo"), marks(new, t), Row::new());
    for (i, part) in parts(t).iter().enumerate() {
        let (was, there, here) = (before.get(i * 4..i * 4 + 4).unwrap_or(""), &now[i * 4..i * 4 + 4], mark(old, part));
        if there == was || there == here {
            continue;
        }
        if was == here || new.stamp(part[0]) > old.stamp(part[0]) {
            fields.extend(part.iter().map(|f| (f.to_string(), new.get(*f).cloned().unwrap_or(Value::Null))));
        }
        if part[0] == "note" && was != here {
            fields.insert("note".into(), short_note(&join_text(old.text("note"), new.text("note"))).into());
        }
    }
    if now != before {
        fields.insert("todo".into(), now.into());
    }
    fields
}
