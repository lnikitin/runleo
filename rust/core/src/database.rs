use crate::day::{later, now};
use crate::keys::{named, random_id};
use crate::rows::{RowExt, pack, same, short_note};
use crate::shared::Shared;
use crate::store::Store;
use crate::{Brought, Day, Entity, Keys, ListGroup, Moment, Recurrence, Reply, Row, RowId, Step, Table, TaskItem, TaskList, TodoData, View, merge_text};
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::sync::Arc;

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
    /// A member of the list, if it is shared
    pub assignee: Option<&'a str>,
}

type Clock = Arc<dyn Fn() -> Moment + Send + Sync>;

/// Local copy of the data with the rules for editing and merging. The apps always work with it; the server is only
/// needed for syncing.
#[derive(Clone)]
pub struct Database {
    /// The rows of the account
    pub main: Store,
    /// Shared lists by their ids
    pub shared: BTreeMap<String, Shared>,
    /// Edits of rows that have moved into a shared list on another device in the meantime. They follow the row.
    pub(crate) moving: BTreeMap<RowId, Row>,
    /// Files that are not on the server yet
    pub uploads: Vec<crate::Upload>,
    /// Room for files on the server, as far as it is known
    pub room: Option<crate::Room>,
    /// How far the clock of the server is ahead of this device, in milliseconds.
    pub clock: i64,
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
            main: Store::new(&Table::ACCOUNT),
            shared: BTreeMap::new(),
            moving: BTreeMap::new(),
            uploads: Vec::new(),
            room: None,
            clock: 0,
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
const FORMAT: i64 = 3;

pub(crate) fn optional(value: Option<impl Into<Value>>) -> Value {
    value.map_or(Value::Null, Into::into)
}

pub(crate) fn fields<const N: usize>(fields: [(&str, Value); N]) -> Row {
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
    /// Edits that the server does not have yet
    pub fn pending(&self) -> usize {
        self.main.pending() + self.shared.values().map(|s| s.store.pending()).sum::<usize>() + self.waiting_files()
    }

    // File

    pub fn parse(data: &[u8]) -> Option<Database> {
        let Value::Object(mut o) = serde_json::from_slice(data).ok()? else { return None };
        let current = o.int("format") == Some(FORMAT);
        let mut db = Database { main: Store::parse(&mut o, &Table::ACCOUNT, current)?, ..Database::default() };
        for (id, s) in o.remove("shared").and_then(|x| if let Value::Object(x) = x { Some(x) } else { None }).into_iter().flatten() {
            if let Some(s) = Shared::parse(s) {
                db.shared.insert(id, s);
            }
        }
        for x in o.get("moving").and_then(Value::as_array).into_iter().flatten() {
            if let (Some(t), Some(row)) = (x[0].as_str().and_then(Table::parse), x[1].as_object()) {
                db.moving.insert((t, row.id().into()), row.clone());
            }
        }
        db.parse_files(&o);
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
        let mut out = b"{".to_vec();
        self.main.save(&mut out);
        out.extend(b"\"shared\":{");
        for (n, (id, s)) in self.shared.iter().enumerate() {
            out.extend(format!("{}{}:", if n == 0 { "" } else { "," }, json!(id)).bytes());
            s.save(&mut out);
        }
        let (uploads, room) = self.save_files();
        let rest = json!({
            "uploads": uploads, "room": room,
            "format": FORMAT, "clock": self.clock, "server": self.server, "username": self.username, "session": self.session, "settings": self.settings,
            "moving": self.moving.iter().map(|((t, _), row)| json!([t.name(), row])).collect::<Vec<_>>(),
        });
        out.extend(b"},");
        out.extend(&serde_json::to_vec(&rest).unwrap()[1..]);
        out
    }

    /// There is something to save.
    pub(crate) fn is_touched(&self) -> bool {
        self.touched || self.main.touched || self.shared.values().any(|s| s.store.touched)
    }

    pub(crate) fn saved(&mut self) {
        self.touched = false;
        self.main.touched = false;
        self.shared.values_mut().for_each(|s| s.store.touched = false);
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

    /// `None` are the rows of the account.
    pub(crate) fn store(&self, place: Option<&str>) -> Option<&Store> {
        place.map_or(Some(&self.main), |id| self.shared.get(id).map(|s| &s.store))
    }

    pub(crate) fn store_mut(&mut self, place: Option<&str>) -> Option<&mut Store> {
        match place {
            None => Some(&mut self.main),
            Some(id) => self.shared.get_mut(id).map(|s| &mut s.store),
        }
    }

    /// Whether there is something to send or to read.
    pub fn is_waiting(&self, place: Option<&str>) -> bool {
        self.store(place).is_some_and(|s| s.is_waiting(|t, id| self.is_held(place, t, id)))
    }

    pub fn outgoing(&self, place: Option<&str>) -> Vec<(Table, Row)> {
        self.store(place).map_or(Vec::new(), |s| s.outgoing(|t, id| self.is_held(place, t, id), 300, 1_000_000))
    }

    /// Takes in the answer of the server to `sent`.
    pub fn merge(&mut self, place: Option<&str>, reply: &Reply, sent: &[(Table, Row)], keys: &Keys) {
        let late = if place.is_none() { self.late(reply) } else { Vec::new() };
        if let Some(s) = self.store_mut(place) {
            s.merge_all(reply, sent, keys);
        }
        if place.is_none() {
            self.set("ends", if reply.ends.is_empty() { Value::Null } else { reply.ends.as_str().into() });
        }
        self.follow_moves(late);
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
        self.join_late();
        let home = match self.home() {
            Some(list) => list.id().to_string(),
            None => {
                let id = named("default list");
                let new = json!({"name": "Tasks", "is_default": true, "deleted": false, "position": 0, "show_completed": true, "created_at": 0});
                self.write(None, Table::Lists, &id, new.as_object().unwrap());
                id
            }
        };
        let tasks: Vec<Row> = self.main.all_live(Table::Tasks).cloned().collect();
        for task in tasks {
            let old = self.main.row(Table::Lists, task.text("list_id"));
            if old.is_some_and(|l| !l.is_deleted() || self.main.live(Table::Spaces, l.text("moved")).is_some()) {
                continue; // or the list is shared, and the task follows it as soon as it is here
            }
            // The list was deleted on one device while another one added or edited a task in it.
            let at = task.stamp("list_id").max(old.map_or(0, |l| l.updated())) + 1;
            self.main.put(Table::Tasks, task.with("list_id", home.as_str().into(), at));
        }
    }

    // Reading

    fn all<E: Entity>(&self, t: Table) -> Vec<E> {
        let mut found: Vec<E> = self.main.all_live(t).cloned().chain(self.shared_rows(t)).map(E::from).collect();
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
        self.seen(Table::Tasks, id).map(TaskItem)
    }
    pub fn list(&self, id: &str) -> Option<TaskList> {
        self.seen(Table::Lists, id).map(TaskList)
    }
    pub fn default_list(&self) -> Option<TaskList> {
        self.home().cloned().map(TaskList)
    }
    fn home(&self) -> Option<&Row> {
        let position = |r: &Row| r.get("position").and_then(Value::as_f64).unwrap_or(0.0);
        self.main.all_live(Table::Lists).filter(|r| r.flag("is_default")).min_by(|a, b| position(a).total_cmp(&position(b)).then_with(|| a.id().cmp(b.id())))
    }

    /// Built-in views get the same id on every device.
    pub(crate) fn view_id(&self, kind: &str) -> String {
        named(&format!("{}/{kind}", self.default_list().map_or("null".into(), |l| l.id().to_string())))
    }

    /// Key of the theme, the same as in the other apps.
    pub fn theme(&self, view: &View) -> Option<String> {
        match view {
            View::List(id) => self.list(id)?.color().map(Into::into),
            _ => self.main.live(Table::Views, &self.view_id(view.kind()))?.get("color")?.as_str().map(Into::into),
        }
    }

    // Editing

    pub(crate) fn write(&mut self, place: Option<&str>, t: Table, id: &str, fields: &Row) {
        let now = (self.time)() + self.clock;
        if let Some(s) = self.store_mut(place) {
            s.write(t, id, fields, now);
        }
    }

    pub(crate) fn add(&mut self, place: Option<&str>, t: Table, id: &str, fields: Row) {
        let mut whole = Row::new();
        whole.insert("created_at".into(), (self.time)().into());
        whole.insert("deleted".into(), false.into());
        whole.extend(fields);
        self.write(place, t, id, &whole);
    }

    /// Fields that belong together are given together, even if some of them stay the same.
    pub fn edit(&mut self, t: Table, id: &str, fields: &Row) {
        let Some(old) = self.seen(t, id) else { return };
        if fields.iter().any(|(f, v)| !same(old.get(f).unwrap_or(&Value::Null), v)) {
            self.apply(t, id, fields.clone());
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
        self.write(None, Table::Views, &id, &fields([("kind", view.kind().into()), ("color", optional(key)), ("deleted", false.into())]));
    }

    pub fn add_group(&mut self, name: &str) -> String {
        let (id, position) = (random_id(), bottom(&self.groups()));
        self.add(None, Table::Groups, &id, fields([("name", name.into()), ("position", position.into())]));
        id
    }

    pub fn add_list(&mut self, name: &str, group: Option<&str>) -> String {
        let (id, position) = (random_id(), bottom(&self.lists()));
        self.add(None, Table::Lists, &id, fields([("name", name.into()), ("group_id", optional(group)), ("position", position.into()), ("show_completed", true.into())]));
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
        let position = self.new_position();
        let id = random_id();
        let mut row = fields([
            ("title", new.title.into()),
            ("note", "".into()),
            ("is_completed", false.into()),
            ("is_important", new.important.into()),
            ("my_day", optional(new.my_day.then(|| today.iso()))),
            ("due_date", optional(due.map(Day::iso))),
            ("reminder_at", optional(new.reminder)),
            ("recurrence", optional(new.recurrence.map(|r| r.anchored(due.unwrap()).encode()))),
            ("position", position.into()),
        ]);
        if let Some(place) = self.shared_list(&list) {
            let me = self.member(&place);
            if let Some(member) = new.assignee {
                row.extend(fields([("assigned_to", member.into()), ("assigned_by", me.as_str().into())]));
            }
            row.insert("created_by".into(), me.into());
        }
        self.put_task(&id, &list, row);
        Some(id)
    }

    /// Only for a task in a shared list
    pub fn assign(&mut self, id: &str, member: Option<&str>) {
        let me = self.task(id).and_then(|t| Some(self.member(&self.shared_list(t.list())?)));
        self.change(Table::Tasks, id, [("assigned_to", optional(member)), ("assigned_by", optional(me))]);
    }

    pub fn add_step(&mut self, title: &str, task: &str) -> String {
        let (id, position) = (random_id(), bottom(&self.steps_of(task)));
        self.put_step(&id, task, fields([("title", title.into()), ("is_completed", false.into()), ("position", position.into())]));
        id
    }

    /// `from` is the text that the user started from. Another one may have come since then.
    pub fn set_note(&mut self, id: &str, text: &str, from: &str) {
        let Some(task) = self.task(id) else { return };
        let new = short_note(&merge_text(from, task.note(), text));
        if new != task.note() {
            let place = self.place(Table::Tasks, id);
            self.write(place.as_deref(), Table::Tasks, id, &fields([("note", new.into())]));
        }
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
        let Some(rule) = task.recurrence().filter(|_| done) else { return self.finish(id, done, now, None) };
        let today = Day::at(now);
        let due = task.due().unwrap_or(today);
        let next = rule.next(due, today);
        // Same id on every device: completing the task twice offline creates no duplicate.
        let next_id = named(&format!("{id}/{}", next.iso()));
        let new = fields([
            ("is_completed", false.into()),
            ("completed_at", Value::Null),
            ("my_day", Value::Null),
            ("due_date", next.iso().into()),
            ("reminder_at", optional(task.reminder().map(|r| later(r, next - due, &chrono::Local)))),
            ("recurrence", rule.anchored(due).encode().into()),
            ("created_at", now.into()),
        ]);
        self.finish(id, done, now, Some((&next_id, new)));
    }

    /// Ticks a task off. If it repeats, `next` are the id of the next one and the fields that are different there.
    pub(crate) fn finish(&mut self, id: &str, done: bool, now: Moment, next: Option<(&str, Row)>) {
        let place = self.place(Table::Tasks, id);
        let here = place.as_deref();
        let Some(old) = self.store(here).and_then(|s| s.live(Table::Tasks, id)).cloned() else { return };
        let mut new = fields([("is_completed", done.into()), ("completed_at", optional(done.then_some(now)))]);
        if next.is_some() {
            new.insert("recurrence".into(), Value::Null);
        }
        if let Some(list) = here {
            new.insert("completed_by".into(), optional(done.then(|| self.member(list))));
        }
        self.write(here, Table::Tasks, id, &new);
        let Some((next, mut new)) = next else { return };
        if self.store(here).is_some_and(|s| s.row(Table::Tasks, next).is_none()) {
            if here.is_some() {
                // The reminder and the star of a shared task are a matter of each member, see `follow`.
                new.retain(|f, _| !crate::shared::PERSONAL.contains(&f.as_str()));
                new.extend(fields([("from", id.into()), ("completed_by", Value::Null)]));
            }
            let mut copy = old.clone();
            copy.extend(new);
            self.write(here, Table::Tasks, next, &copy);
            // The note goes on from here: if another device has made the same task, the two notes have a common past.
            let store = self.store_mut(here).unwrap();
            let new = &store.rows[Table::Tasks as usize][next];
            let mut stamps = new.stamps();
            stamps.insert("note".into(), old.stamp("note"));
            let row = pack(next, new.fields(), &stamps, &old.was());
            store.put(Table::Tasks, row);
            let steps: Vec<Row> = store.all_live(Table::Steps).filter(|s| s.text("task_id") == id).cloned().collect();
            for step in steps {
                let mut copy = step.clone();
                copy.extend(fields([("task_id", next.into()), ("is_completed", false.into())]));
                self.write(here, Table::Steps, &named(&format!("{next}/{}", step.id())), &copy);
            }
        }
        if let Some(list) = here {
            self.follow(list);
        }
    }

    pub fn delete(&mut self, t: Table, id: &str) {
        self.change(t, id, [("deleted", true.into())]);
    }

    pub fn restore(&mut self, task: &TaskItem) {
        let (mut row, place) = (task.0.clone(), self.shared_list(task.list()));
        row.insert("deleted".into(), false.into());
        if place.is_some() {
            row.retain(|f, _| !crate::shared::PERSONAL.contains(&f.as_str()));
        }
        self.write(place.as_deref(), Table::Tasks, task.id(), &row);
    }

    /// A list of the account. A shared one is left instead, see `Syncer::leave`.
    pub fn delete_list(&mut self, id: &str) {
        if self.shared_list(id).is_some() {
            return;
        }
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
            if self.place(*t, id).is_some() {
                result.same += count; // it is in a shared list now, and what happens to it there is up to the members
                continue;
            }
            match self.main.row(*t, id) {
                None => {
                    self.main.put(*t, whole);
                    result.added += count;
                }
                Some(old) if old.is_deleted() => {
                    if restore {
                        self.write(None, *t, id, &whole);
                        result.added += count;
                    } else {
                        result.deleted += count;
                    }
                }
                Some(old) => {
                    let new = crate::import::imported(old, new, *t);
                    if !new.is_empty() {
                        self.write(None, *t, id, &new);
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
                    self.apply(t, x.id(), fields([("position", (i as f64).into())]));
                }
                return;
            }
            (Some(a), Some(b)) => (a + b) / 2.0,
            (Some(a), None) => a + 1.0,
            (None, b) => b.unwrap_or(0.0) - 1.0,
        };
        self.apply(t, shown[to].id(), fields([("position", position.into())]));
    }
}

fn bottom<E: Entity>(items: &[E]) -> f64 {
    items.iter().map(Entity::position).fold(0.0, f64::max) + 1.0
}
