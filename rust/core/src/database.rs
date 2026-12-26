use crate::day::{later, now};
use crate::keys::{hex, named, random_id, sha256};
use crate::rows::{self, RowExt, merge, pack, same, same_rows, short_note};
use crate::{Brought, Day, Entity, Keys, ListGroup, Moment, Recurrence, Row, Step, TaskItem, TaskList, TodoData, View, merge_text};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, PartialOrd, Ord)]
pub enum Table {
    Groups,
    Lists,
    Tasks,
    Steps,
    Views,
}

impl Table {
    pub const ALL: [Table; 5] = [Table::Groups, Table::Lists, Table::Tasks, Table::Steps, Table::Views];
    pub fn name(self) -> &'static str {
        ["groups", "lists", "tasks", "steps", "views"][self as usize]
    }
    pub fn parse(name: &str) -> Option<Table> {
        Table::ALL.into_iter().find(|t| t.name() == name)
    }
}

/// Names a row on this device.
pub type RowId = (Table, String);

/// An answer of the server, see rust/server/src/sync.rs.
#[derive(Default, Debug)]
pub struct Reply {
    pub cursor: String,
    pub more: bool,
    pub reset: bool,
    pub now: Moment,
    /// The last revision that the device may have seen before the server was restored from a copy.
    pub copy: i64,
    /// Revisions of the rows that are stored now.
    pub accepted: HashMap<RowId, i64>,
    /// Rows with their revision in `rev`.
    pub items: Vec<(Table, Row)>,
    pub rejected: HashSet<RowId>,
    /// Names and revisions of rows that cannot be read.
    pub damaged: HashMap<String, i64>,
    pub digest: Option<String>,
}

#[derive(Clone, Default)]
pub struct NewTask<'a> {
    pub title: &'a str,
    /// The default list if there is none.
    pub list: Option<&'a str>,
    pub important: bool,
    pub my_day: bool,
    pub due: Option<Day>,
    pub reminder: Option<Moment>,
    pub recurrence: Option<Recurrence>,
}

type Clock = Arc<dyn Fn() -> Moment + Send + Sync>;

/// Local copy of the data with the rules for editing and merging. The apps always work with it; the server is only
/// needed for syncing.
#[derive(Clone)]
pub struct Database {
    rows: [HashMap<String, Row>; 5],
    dirty: [HashSet<String>; 5],
    /// How far this device has read the changes on the server.
    pub cursor: String,
    /// How far the clock of the server is ahead of this device, in milliseconds.
    pub clock: i64,
    /// Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or
    /// start.
    refused: HashMap<RowId, i64>,
    /// Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read.
    others: HashMap<String, i64>,
    pub server: String,
    pub username: String,
    /// Changes with every sign-in, so that a late answer to a previous user is not mixed in.
    pub session: String,
    /// Settings of this device only.
    pub settings: Row,
    pub(crate) time: Clock,
    /// There is something to save.
    pub(crate) touched: bool,
}

impl Default for Database {
    fn default() -> Self {
        Database {
            rows: Default::default(),
            dirty: Default::default(),
            cursor: String::new(),
            clock: 0,
            refused: HashMap::new(),
            others: HashMap::new(),
            server: String::new(),
            username: String::new(),
            session: String::new(),
            settings: Row::new(),
            time: Arc::new(now),
            touched: false,
        }
    }
}

/// The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with.
const LATEST: Moment = 4_102_444_800_000;
const KEEP_DELETED: i64 = 60 * 24 * 3_600_000;
const FORMAT: i64 = 3;

fn optional(value: Option<impl Into<Value>>) -> Value {
    value.map_or(Value::Null, Into::into)
}

fn fields<const N: usize>(fields: [(&str, Value); N]) -> Row {
    fields.into_iter().map(|(k, v)| (k.to_string(), v)).collect()
}

impl Database {
    pub fn has_account(&self) -> bool {
        !self.username.is_empty()
    }
    /// The secrets of different accounts are kept under these names.
    pub fn account(&self) -> String {
        format!("{} {}", self.username, self.server)
    }
    pub fn pending(&self) -> usize {
        self.dirty.iter().map(HashSet::len).sum()
    }
    pub fn revision(&self) -> i64 {
        self.cursor.split('.').next().and_then(|r| r.parse().ok()).unwrap_or(0)
    }
    pub fn row(&self, table: Table, id: &str) -> Option<&Row> {
        self.rows[table as usize].get(id)
    }

    // File

    pub fn parse(data: &[u8]) -> Option<Database> {
        let Value::Object(mut o) = serde_json::from_slice(data).ok()? else { return None };
        let (Some(Value::Object(mut tables)), Some(Value::Object(marks))) = (o.remove("rows"), o.remove("dirty")) else { return None };
        let current = o.int("format") == Some(FORMAT);
        let mut db = Database::default();
        for t in Table::ALL {
            db.dirty[t as usize] = marks.get(t.name()).and_then(Value::as_array).into_iter().flatten().filter_map(|x| x.as_str().map(Into::into)).collect();
            let Some(Value::Array(rows)) = tables.remove(t.name()) else { continue };
            for row in rows {
                let Value::Object(mut row) = row else { continue };
                if !current {
                    row.remove("base");
                }
                if row.get("id").is_some_and(Value::is_string) {
                    db.rows[t as usize].insert(row.id().into(), row);
                }
            }
        }
        db.cursor = o.text("cursor").into();
        db.others = o.get("others").and_then(Value::as_object).into_iter().flatten().filter_map(|(k, v)| Some((k.clone(), rows::number(v)?))).collect();
        if !current {
            db.start_over(); // The versions before the encryption counted the changes in another way.
        }
        db.touched = false;
        db.clock = o.int("clock").unwrap_or(0);
        db.server = o.text("server").into();
        db.username = o.text("username").into();
        db.session = o.text("session").into();
        if let Some(Value::Object(settings)) = o.remove("settings") {
            db.settings = settings;
        }
        Some(db)
    }

    pub fn data(&self) -> Vec<u8> {
        // By hand, so that the rows are not copied
        let mut out = b"{\"rows\":{".to_vec();
        for t in Table::ALL {
            out.extend(format!("{}\"{}\":[", if t == Table::Groups { "" } else { "," }, t.name()).bytes());
            for (i, row) in self.rows[t as usize].values().enumerate() {
                if i > 0 {
                    out.push(b',');
                }
                serde_json::to_writer(&mut out, row).unwrap();
            }
            out.push(b']');
        }
        let marks: Map<String, Value> = Table::ALL.iter().map(|t| (t.name().into(), self.dirty[*t as usize].iter().cloned().collect())).collect();
        let rest = json!({
            "dirty": marks, "format": FORMAT, "cursor": self.cursor, "others": self.others, "clock": self.clock, "server": self.server,
            "username": self.username, "session": self.session, "settings": self.settings,
        });
        out.extend(b"},");
        out.extend(&serde_json::to_vec(&rest).unwrap()[1..]);
        out
    }

    // Account

    pub fn signed_in(&mut self, server: &str, username: &str) {
        if self.has_account() && (server != self.server || username != self.username) {
            self.sign_out();
        }
        self.server = server.into();
        self.username = username.into();
        self.session = random_id();
        self.touched = true;
    }

    /// Forgets the user but keeps the server address and the settings of the device.
    pub fn sign_out(&mut self) {
        let old = std::mem::take(self);
        *self = Database { server: old.server, settings: old.settings, clock: old.clock, time: old.time, touched: true, ..Database::default() };
    }

    pub fn set(&mut self, key: &str, value: impl Into<Value>) {
        let value = value.into();
        if self.settings.get(key).unwrap_or(&Value::Null) == &value {
            return;
        }
        if value.is_null() {
            self.settings.remove(key);
        } else {
            self.settings.insert(key.into(), value);
        }
        self.touched = true;
    }

    // Sync

    fn may_go(&self, t: Table, id: &str) -> Option<&Row> {
        let row = self.row(t, id)?;
        (self.refused.is_empty() || self.refused.get(&(t, id.to_string())) != Some(&row.updated())).then_some(row)
    }

    /// Whether there is something to send.
    pub fn is_waiting(&self) -> bool {
        Table::ALL.iter().any(|t| self.dirty[*t as usize].iter().any(|id| self.may_go(*t, id).is_some()))
    }

    /// Rows to send. A list goes after its tasks: otherwise the other devices would think that they are to be kept.
    pub fn outgoing(&self) -> Vec<(Table, Row)> {
        self.outgoing_up_to(300, 1_000_000)
    }

    pub(crate) fn outgoing_up_to(&self, limit: usize, size: i64) -> Vec<(Table, Row)> {
        let waiting = Table::ALL.into_iter().flat_map(|t| self.dirty[t as usize].iter().filter_map(move |id| Some((t, self.may_go(t, id)?))));
        let (last, first): (Vec<_>, Vec<_>) = waiting.partition(|(t, row)| *t == Table::Lists && row.is_deleted());
        let mut room = size;
        first.into_iter().chain(last).take(limit).take_while(|(_, row)| {
            let fits = room > 0;
            room -= 300 + row.text("note").len() as i64 * 3 / 2;
            fits
        }).map(|(t, row)| (t, row.clone())).collect()
    }

    /// Takes in the answer of the server to `sent`.
    pub fn merge(&mut self, reply: &Reply, sent: &[(Table, Row)]) {
        self.touched = true;
        // The server was restored from a copy: every row is compared anew, and what it lacks is sent again.
        if reply.reset {
            self.start_over();
        }
        for (t, before) in sent {
            let name = (*t, before.id().to_string());
            if reply.rejected.contains(&name) {
                self.refused.insert(name.clone(), before.updated());
            }
            let Some(rev) = reply.accepted.get(&name) else { continue };
            let Some(row) = self.rows[*t as usize].get_mut(&name.1) else { continue };
            self.refused.remove(&name);
            row.remove("base");
            if row.updated() == before.updated() {
                self.dirty[*t as usize].remove(&name.1);
                *row = row.wire();
            } else if row.contains_key("note") && row.version() != before.version() {
                // The note that has just been accepted is what the next edit started from.
                row.insert("base".into(), before.note_base());
            }
            row.insert("rev".into(), (*rev).into());
        }
        for (t, remote) in &reply.items {
            let id = remote.id().to_string();
            let local = self.rows[*t as usize].get(&id);
            if local.is_some_and(|l| l.rev() >= remote.rev()) {
                continue;
            }
            self.refused.remove(&(*t, id.clone()));
            let edited = self.dirty[*t as usize].contains(&id); // here and not sent yet, or not compared yet
            // Later versions never have earlier stamps. If this one has, the server has given out an old version as a new one.
            let old = !edited && local.is_some_and(|l| remote.updated() < l.updated());
            if let Some(local) = local.filter(|_| edited || old) {
                let merged = merge(local, remote, !old && local.rev() > 0, old || local.rev() < 0 && remote.rev() <= reply.copy);
                if !same_rows(&merged.wire(), &remote.wire()) {
                    self.dirty[*t as usize].insert(id.clone());
                    self.rows[*t as usize].insert(id, merged);
                    continue;
                }
            }
            self.dirty[*t as usize].remove(&id);
            self.rows[*t as usize].insert(id, remote.clone());
        }
        self.cursor = reply.cursor.clone();
    }

    /// Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again.
    pub fn merge_all(&mut self, reply: &Reply, sent: &[(Table, Row)], keys: &Keys) {
        self.merge(reply, sent);
        if !self.others.is_empty() {
            for (t, row) in &reply.items {
                self.others.remove(&keys.name(*t, row.id()));
            }
        }
        if reply.damaged.is_empty() {
            return;
        }
        let here: HashMap<String, RowId> = Table::ALL.into_iter().flat_map(|t| self.rows[t as usize].keys().map(move |id| (keys.name(t, id), (t, id.clone())))).collect();
        for (name, rev) in &reply.damaged {
            if let Some((t, id)) = here.get(name) {
                self.rows[*t as usize].get_mut(id).unwrap().insert("rev".into(), (*rev).into());
                self.dirty[*t as usize].insert(id.clone());
            } else {
                self.others.insert(name.clone(), *rev);
            }
        }
    }

    /// Sets the clock by the server, which looked at its own at some moment between `asked` and now. Nobody knows when, so a
    /// slow answer changes nothing as long as the difference known so far is possible.
    pub fn set_clock(&mut self, server: Moment, asked: Moment) {
        let (now, server) = ((self.time)(), server.min(LATEST));
        let ahead = (server - asked.min(now)).min(self.clock).max(server - now);
        if ahead != self.clock {
            self.clock = ahead;
            self.touched = true;
        }
    }

    /// After everything has been read. Gives the same result on every device that does it.
    pub fn settle(&mut self) {
        let home = match self.default_list() {
            Some(list) => list.id().to_string(),
            None => {
                let id = named("default list");
                let new = json!({"name": "Tasks", "is_default": true, "deleted": false, "position": 0, "show_completed": true, "created_at": 0});
                self.write(Table::Lists, &id, new.as_object().unwrap());
                id
            }
        };
        for task in self.tasks() {
            let old = self.row(Table::Lists, task.list());
            if old.is_some_and(|l| !l.is_deleted()) {
                continue;
            }
            // The list was deleted on one device while another one added or edited a task in it.
            let at = task.0.stamp("list_id").max(old.map_or(0, |l| l.updated())) + 1;
            self.rows[Table::Tasks as usize].insert(task.id().into(), task.0.with("list_id", home.as_str().into(), at));
            self.dirty[Table::Tasks as usize].insert(task.id().into());
            self.touched = true;
        }
    }

    /// Checksum of the names and revisions, the same as on the server when both have the same data.
    pub fn digest(&self, keys: &Keys) -> String {
        let one = |name: &str, rev: i64| u64::from_be_bytes(sha256(format!("{name}/{rev}"))[..8].try_into().unwrap());
        let others = self.others.iter().map(|(name, rev)| one(name, *rev));
        let rows = Table::ALL.into_iter().flat_map(|t| self.rows[t as usize].iter().filter(|(_, r)| r.rev() > 0).map(move |(id, r)| one(&keys.name(t, id), r.rev())));
        hex(&others.chain(rows).fold(0u64, u64::wrapping_add).to_be_bytes())
    }

    /// Compares every row with the server anew.
    pub fn start_over(&mut self) {
        for t in Table::ALL {
            for (id, row) in &mut self.rows[t as usize] {
                self.dirty[t as usize].insert(id.clone());
                let rev = if row.rev() == 0 { 0 } else { -1 };
                row.insert("rev".into(), rev.into());
            }
        }
        self.others.clear();
        self.cursor.clear();
        self.touched = true;
    }

    /// Old deletions do not have to take up space on every device.
    pub fn forget_deletions(&mut self, keys: &Keys) {
        let oldest = (self.time)() - KEEP_DELETED;
        for t in Table::ALL {
            let dirty = &self.dirty[t as usize];
            let old: Vec<String> = self.rows[t as usize].iter().filter(|(id, r)| r.is_deleted() && r.updated() < oldest && !dirty.contains(*id)).map(|(id, _)| id.clone()).collect();
            for id in old {
                let row = self.rows[t as usize].remove(&id).unwrap();
                self.others.insert(keys.name(t, &id), row.rev());
                self.touched = true;
            }
        }
    }

    // Reading

    fn live(&self, t: Table, id: &str) -> Option<&Row> {
        self.row(t, id).filter(|r| !r.is_deleted())
    }

    fn all<E: Entity>(&self, t: Table) -> Vec<E> {
        let mut found: Vec<E> = self.rows[t as usize].values().filter(|r| !r.is_deleted()).map(|r| E::from(r.clone())).collect();
        found.sort_by(|a, b| a.position().total_cmp(&b.position()).then_with(|| a.id().cmp(b.id())));
        found
    }

    pub fn groups(&self) -> Vec<ListGroup> {
        self.all(Table::Groups)
    }
    pub fn lists(&self) -> Vec<TaskList> {
        self.all(Table::Lists)
    }
    pub fn tasks(&self) -> Vec<TaskItem> {
        self.all(Table::Tasks)
    }
    pub fn steps(&self) -> Vec<Step> {
        self.all(Table::Steps)
    }
    pub fn steps_of(&self, task: &str) -> Vec<Step> {
        self.steps().into_iter().filter(|s| s.task() == task).collect()
    }
    pub fn task(&self, id: &str) -> Option<TaskItem> {
        self.live(Table::Tasks, id).cloned().map(TaskItem)
    }
    pub fn list(&self, id: &str) -> Option<TaskList> {
        self.live(Table::Lists, id).cloned().map(TaskList)
    }
    pub fn default_list(&self) -> Option<TaskList> {
        self.lists().into_iter().find(TaskList::is_default)
    }

    /// Built-in views get the same id on every device.
    fn view_id(&self, kind: &str) -> String {
        named(&format!("{}/{kind}", self.default_list().map_or("null".into(), |l| l.id().to_string())))
    }

    /// Key of the theme, the same as in the other apps.
    pub fn theme(&self, view: &View) -> Option<String> {
        match view {
            View::List(id) => self.list(id)?.color().map(Into::into),
            _ => self.live(Table::Views, &self.view_id(view.kind()))?.get("color")?.as_str().map(Into::into),
        }
    }

    // Editing

    fn write(&mut self, t: Table, id: &str, fields: &Row) {
        let empty = Row::new();
        let old = self.rows[t as usize].get(id).unwrap_or(&empty);
        // A new edit is always later than the previous one, even if the device clock is behind.
        let at = ((self.time)() + self.clock).max(old.updated() + 1);
        let row = old.edited(id, fields, at);
        self.rows[t as usize].insert(id.into(), row);
        self.dirty[t as usize].insert(id.into());
        self.touched = true;
    }

    pub(crate) fn add(&mut self, t: Table, id: &str, fields: Row) {
        let mut whole = Row::new();
        whole.insert("created_at".into(), (self.time)().into());
        whole.insert("deleted".into(), false.into());
        whole.extend(fields);
        self.write(t, id, &whole);
    }

    /// Fields that belong together are given together, even if some of them stay the same.
    pub fn edit(&mut self, t: Table, id: &str, fields: &Row) {
        let Some(old) = self.live(t, id) else { return };
        if fields.iter().any(|(f, v)| !same(old.get(f).unwrap_or(&Value::Null), v)) {
            self.write(t, id, fields);
        }
    }

    pub fn change<const N: usize>(&mut self, t: Table, id: &str, new: [(&str, Value); N]) {
        self.edit(t, id, &fields(new));
    }

    pub fn set_theme(&mut self, view: &View, key: Option<&str>) {
        if let View::List(id) = view {
            return self.change(Table::Lists, id, [("color", optional(key))]);
        }
        let id = self.view_id(view.kind());
        self.write(Table::Views, &id, &fields([("kind", view.kind().into()), ("color", optional(key)), ("deleted", false.into())]));
    }

    pub fn add_group(&mut self, name: &str) -> String {
        let (id, position) = (random_id(), bottom(&self.groups()));
        self.add(Table::Groups, &id, fields([("name", name.into()), ("position", position.into())]));
        id
    }

    pub fn add_list(&mut self, name: &str, group: Option<&str>) -> String {
        let (id, position) = (random_id(), bottom(&self.lists()));
        self.add(Table::Lists, &id, fields([("name", name.into()), ("group_id", optional(group)), ("position", position.into()), ("show_completed", true.into())]));
        id
    }

    /// None until the first sync has brought the default list.
    pub fn add_task(&mut self, new: NewTask) -> Option<String> {
        self.add_task_on(new, Day::today())
    }

    pub(crate) fn add_task_on(&mut self, new: NewTask, today: Day) -> Option<String> {
        let list = match new.list {
            Some(list) => list.to_string(),
            None => self.default_list()?.id().into(),
        };
        let due = new.due.or(new.recurrence.is_some().then_some(today));
        let position = self.tasks().iter().map(Entity::position).fold(1.0, f64::min) - 1.0;
        let id = random_id();
        self.add(Table::Tasks, &id, fields([
            ("list_id", list.into()),
            ("title", new.title.into()),
            ("note", "".into()),
            ("is_completed", false.into()),
            ("is_important", new.important.into()),
            ("my_day", optional(new.my_day.then(|| today.iso()))),
            ("due_date", optional(due.map(Day::iso))),
            ("reminder_at", optional(new.reminder)),
            ("recurrence", optional(new.recurrence.map(|r| r.anchored(due.unwrap()).encode()))),
            ("position", position.into()),
        ]));
        Some(id)
    }

    pub fn add_step(&mut self, title: &str, task: &str) -> String {
        let (id, position) = (random_id(), bottom(&self.steps_of(task)));
        self.add(Table::Steps, &id, fields([("task_id", task.into()), ("title", title.into()), ("is_completed", false.into()), ("position", position.into())]));
        id
    }

    /// `from` is the text that the user started from. Another one may have come since then.
    pub fn set_note(&mut self, id: &str, text: &str, from: &str) {
        let Some(task) = self.task(id) else { return };
        let new = short_note(&merge_text(from, task.note(), text));
        if new != task.note() {
            self.write(Table::Tasks, id, &fields([("note", new.into())]));
        }
    }

    pub fn set_my_day(&mut self, id: &str, on: bool) {
        self.change(Table::Tasks, id, [("my_day", optional(on.then(|| Day::today().iso())))]);
    }

    pub fn set_reminder(&mut self, id: &str, at: Option<Moment>) {
        self.change(Table::Tasks, id, [("reminder_at", optional(at))]);
    }

    pub fn set_recurrence(&mut self, id: &str, rule: Option<Recurrence>) {
        self.set_recurrence_on(id, rule, Day::today());
    }

    pub(crate) fn set_recurrence_on(&mut self, id: &str, rule: Option<Recurrence>, today: Day) {
        let Some(task) = self.task(id) else { return };
        let due = task.due().unwrap_or(today);
        match rule {
            None => self.change(Table::Tasks, id, [("recurrence", Value::Null)]),
            Some(rule) => self.change(Table::Tasks, id, [("recurrence", rule.anchored(due).encode().into()), ("due_date", due.iso().into())]),
        }
    }

    pub fn set_due(&mut self, id: &str, due: Option<Day>) {
        let Some(task) = self.task(id) else { return };
        // No recurrence without a due date; a new due date supplies the day of the month.
        let rule = due.and_then(|due| Some(Recurrence { day: None, ..task.recurrence()? }.anchored(due).encode()));
        self.change(Table::Tasks, id, [("due_date", optional(due.map(Day::iso))), ("recurrence", optional(rule))]);
    }

    pub fn set_done(&mut self, id: &str, done: bool) {
        self.set_done_at(id, done, (self.time)());
    }

    pub(crate) fn set_done_at(&mut self, id: &str, done: bool, now: Moment) {
        let Some(task) = self.task(id).filter(|t| t.is_done() != done) else { return };
        let rule = task.recurrence().filter(|_| done);
        let mut new = fields([("is_completed", done.into()), ("completed_at", optional(done.then_some(now)))]);
        if rule.is_some() {
            new.insert("recurrence".into(), Value::Null);
        }
        self.write(Table::Tasks, id, &new);
        let Some(rule) = rule else { return };
        let today = Day::at(now);
        let due = task.due().unwrap_or(today);
        let next = rule.next(due, today);
        // Same id on every device: completing the task twice offline creates no duplicate.
        let next_id = named(&format!("{id}/{}", next.iso()));
        if self.row(Table::Tasks, &next_id).is_some() {
            return;
        }
        let mut copy = task.0.clone();
        copy.extend(fields([
            ("is_completed", false.into()),
            ("completed_at", Value::Null),
            ("my_day", Value::Null),
            ("due_date", next.iso().into()),
            ("reminder_at", optional(task.reminder().map(|r| later(r, next - due, &chrono::Local)))),
            ("recurrence", rule.anchored(due).encode().into()),
            ("created_at", now.into()),
        ]));
        self.write(Table::Tasks, &next_id, &copy);
        // The note goes on from here: if another device has made the same task, the two notes have a common past.
        let new = &self.rows[Table::Tasks as usize][&next_id];
        let mut stamps = new.stamps();
        stamps.insert("note".into(), task.0.stamp("note"));
        let row = pack(&next_id, new.fields(), &stamps, &task.0.was());
        self.rows[Table::Tasks as usize].insert(next_id.clone(), row);
        for step in self.steps_of(id) {
            let mut copy = step.0.clone();
            copy.extend(fields([("task_id", next_id.as_str().into()), ("is_completed", false.into())]));
            self.write(Table::Steps, &named(&format!("{next_id}/{}", step.id())), &copy);
        }
    }

    pub fn delete(&mut self, t: Table, id: &str) {
        self.change(t, id, [("deleted", true.into())]);
    }

    pub fn restore(&mut self, task: &TaskItem) {
        let mut row = task.0.clone();
        row.insert("deleted".into(), false.into());
        self.write(Table::Tasks, task.id(), &row);
    }

    pub fn delete_list(&mut self, id: &str) {
        for task in self.tasks().iter().filter(|t| t.list() == id) {
            self.delete(Table::Tasks, task.id());
        }
        self.delete(Table::Lists, id);
    }

    /// The lists of the group stay.
    pub fn delete_group(&mut self, id: &str) {
        for list in self.lists().iter().filter(|l| l.group() == Some(id)) {
            self.change(Table::Lists, list.id(), [("group_id", Value::Null)]);
        }
        self.delete(Table::Groups, id);
    }

    /// Adds what another app had. The rows have the same id at every import and the time of their last change there. What has
    /// been deleted here stays deleted, unless the user asks to `restore` it.
    pub fn bring(&mut self, data: &TodoData, restore: bool) -> Brought {
        let mut result = Brought::default();
        for (t, new) in &data.rows {
            let (id, count) = (new.id(), usize::from(*t == Table::Tasks));
            let mut whole = fields([("deleted", false.into()), ("todo", crate::import::marks(new, *t).into())]);
            whole.extend(new.clone());
            match self.row(*t, id) {
                None => {
                    self.rows[*t as usize].insert(id.into(), whole);
                    self.dirty[*t as usize].insert(id.into());
                    self.touched = true;
                    result.added += count;
                }
                Some(old) if old.is_deleted() => {
                    if restore {
                        self.write(*t, id, &whole);
                        result.added += count;
                    } else {
                        result.deleted += count;
                    }
                }
                Some(old) => {
                    let new = crate::import::imported(old, new, *t);
                    if !new.is_empty() {
                        self.write(*t, id, &new);
                    }
                    if new.keys().any(|f| f != "todo") { result.changed += count } else { result.same += count }
                }
            }
        }
        result
    }

    /// Moves an item to position `to` in the displayed order, counted without the item itself.
    pub fn reorder<E: Entity>(&mut self, t: Table, mut shown: Vec<E>, from: usize, to: usize) {
        let item = shown.remove(from);
        shown.insert(to, item);
        let previous = to.checked_sub(1).map(|i| shown[i].position());
        let next = shown.get(to + 1).map(Entity::position);
        let position = match (previous, next) {
            (Some(a), Some(b)) if b - a < 1e-6 => {
                for (i, x) in shown.iter().enumerate() {
                    self.write(t, x.id(), &fields([("position", (i as f64).into())]));
                }
                return;
            }
            (Some(a), Some(b)) => (a + b) / 2.0,
            (Some(a), None) => a + 1.0,
            (None, b) => b.unwrap_or(0.0) - 1.0,
        };
        self.write(t, shown[to].id(), &fields([("position", position.into())]));
    }
}

fn bottom<E: Entity>(items: &[E]) -> f64 {
    items.iter().map(Entity::position).fold(0.0, f64::max) + 1.0
}
