//! Connects the interface with the data.

use crate::system::{self, Notice};
use crate::themes::{self, Look, PICTURES, THEMES};
use crate::words::{self, Language, tr, trf};
use crate::*;
use asterleo_core::*;
use serde_json::Value;
use slint::{ComponentHandle, Global, Model, ModelRc, SharedString, Timer, TimerMode, VecModel};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

thread_local! {
    /// The program of this thread, which is the thread of the interface
    static PROGRAM: RefCell<Option<Rc<Program>>> = const { RefCell::new(None) };
}

/// The program, if this is the thread of the interface
#[cfg_attr(not(windows), allow(dead_code))]
pub(crate) fn here() -> Option<Rc<Program>> {
    PROGRAM.with(|p| p.borrow().clone())
}

/// Runs in the thread of the interface.
pub(crate) fn on_screen(body: impl FnOnce(&Rc<Program>) + Send + 'static) {
    let _ = slint::invoke_from_event_loop(move || {
        if let Some(program) = here() {
            body(&program);
        }
    });
}

/// The user has put off writing down the recovery code; a notice reminds of it.
pub(crate) const CODE_LATER: &str = "code_later";

/// What the user is asked about
#[derive(Clone, PartialEq)]
pub(crate) enum Ask {
    DeleteList(String),
    DeleteTasks(Vec<String>),
    /// Of this task
    DeleteFile(String, String),
    Shared(String, sharing::Act),
    SignOut,
    SignOutEverywhere,
    DeleteAccount,
    StartOver,
    MoveTo(String),
}

/// Choices for a task that is being typed
#[derive(Default, Clone)]
struct Draft {
    due: Option<Day>,
    reminder: Option<Moment>,
    rule: Option<Recurrence>,
    /// A member of the shared list that is open
    assignee: Option<String>,
}

/// The day or the rule that is being chosen
#[derive(Default, Clone)]
struct Pick {
    kind: String,
    /// Empty for a task that is being typed
    task: String,
    month: Day,
    day: Day,
    days: Vec<bool>,
}

#[derive(Default)]
struct Models {
    sides: Rc<VecModel<Side>>,
    lists: Rc<VecModel<Choice>>,
    groups: Rc<VecModel<Choice>>,
    lines: Rc<VecModel<Line>>,
    steps: Rc<VecModel<StepLine>>,
    files: Rc<VecModel<FileLine>>,
    suggestions: Rc<VecModel<Line>>,
    due: Rc<VecModel<Choice>>,
    reminder: Rc<VecModel<Choice>>,
    repeat: Rc<VecModel<Choice>>,
    assign: Rc<VecModel<Choice>>,
    new_assign: Rc<VecModel<Choice>>,
    members: Rc<VecModel<Choice>>,
    mentions: Rc<VecModel<Person>>,
    cells: Rc<VecModel<DayCell>>,
    note: Rc<VecModel<NoteText>>,
    categories: Rc<VecModel<Choice>>,
    smart_lists: Rc<VecModel<SmartList>>,
}

/// The tasks that the user has chosen to do something with all of them
#[derive(Default)]
struct Chosen {
    /// The user chooses, even if there is none yet.
    on: bool,
    ids: Vec<String>,
    /// Where a choice with Shift begins
    anchor: String,
}

pub struct Program {
    pub ui: slint::Weak<MainWindow>,
    pub syncer: Arc<Syncer>,
    pub(crate) live: RefCell<Option<Live>>,
    pub(crate) error: RefCell<Option<ApiError>>,
    pub(crate) account: account::State,
    pub(crate) sharing: sharing::State,
    view: RefCell<View>,
    pub(crate) ask: RefCell<Option<Ask>>,
    draft: RefCell<Draft>,
    pick: RefCell<Pick>,
    naming: RefCell<String>,
    deleted: RefCell<Vec<TaskItem>>,
    chosen: RefCell<Chosen>,
    pub(crate) note: note::State,
    undo: Timer,
    today: Cell<Day>,
    clock: Timer,
    size: Cell<(f32, f32)>,
    drawing: Timer,
    look: RefCell<Option<(Look, bool)>>,
    models: Models,
    small: RefCell<Vec<(String, slint::Image)>>,
    notices: RefCell<(Vec<Notice>, Vec<String>)>,
    /// Threads that give reminders to Windows
    pub(crate) scheduling: Arc<AtomicUsize>,
    pub(crate) leaving: Timer,
    /// How much of the files has been sent or fetched, by their ids
    progress: RefCell<HashMap<String, f32>>,
    pub(crate) update: RefCell<news::State>,
}

pub(crate) fn update<T: PartialEq + Clone + 'static>(model: &VecModel<T>, new: Vec<T>) {
    // Only what has changed: the texts that are being typed stay as they are.
    let count = new.len();
    for (i, x) in new.into_iter().enumerate() {
        match model.row_data(i) {
            Some(old) if old == x => {}
            Some(_) => model.set_row_data(i, x),
            None => model.push(x),
        }
    }
    while model.row_count() > count {
        model.remove(count);
    }
}

fn s(text: impl AsRef<str>) -> SharedString {
    text.as_ref().into()
}

fn choice(id: impl AsRef<str>, title: impl AsRef<str>) -> Choice {
    Choice { id: s(id), title: s(title) }
}

pub(crate) fn trimmed(text: &str, limit: usize) -> String {
    text.trim().chars().take(limit).collect()
}

/// "myday" or "list:ID"
fn view_name(view: &View) -> String {
    view.list().map_or(view.kind().into(), |id| format!("list:{id}"))
}

fn parse_view(name: &str) -> Option<View> {
    if let Some(id) = name.strip_prefix("list:") {
        return Some(View::List(id.into()));
    }
    [View::MyDay, View::Important, View::Planned, View::Assigned, View::All, View::Completed].into_iter().find(|v| v.kind() == name)
}

impl Program {
    /// From now on the program tells what others do in the shared lists.
    pub fn hear_others(syncer: &mut Syncer) {
        syncer.heard = Some(Box::new(|all| on_screen(move |p| p.announce(&all))));
    }

    /// Prepares the window. It belongs to the caller; the program ends with the thread.
    pub fn start(ui: &MainWindow, syncer: Arc<Syncer>) -> Rc<Program> {
        let program = Rc::new(Program {
            ui: ui.as_weak(),
            syncer,
            live: RefCell::default(),
            error: RefCell::default(),
            account: account::State::default(),
            sharing: sharing::State::default(),
            view: RefCell::new(View::MyDay),
            ask: RefCell::default(),
            draft: RefCell::default(),
            pick: RefCell::default(),
            naming: RefCell::default(),
            deleted: RefCell::default(),
            chosen: RefCell::default(),
            note: note::State::default(),
            undo: Timer::default(),
            today: Cell::new(Day::today()),
            clock: Timer::default(),
            size: Cell::default(),
            drawing: Timer::default(),
            look: RefCell::default(),
            models: Models::default(),
            small: RefCell::default(),
            notices: RefCell::default(),
            scheduling: Arc::default(),
            leaving: Timer::default(),
            progress: RefCell::default(),
            update: RefCell::default(),
        });
        PROGRAM.with(|p| *p.borrow_mut() = Some(program.clone()));
        program.apply_settings();
        program.connect_models(ui);
        program.connect_callbacks(ui);
        program.connect_account(ui);
        program.connect_note(ui);
        program.connect_sharing(ui);
        program.refresh();
        program.look_for_update();
        // My Day starts fresh at midnight. A timer of a sleeping computer stands still, so it looks often.
        program.clock.start(TimerMode::Repeated, Duration::from_secs(20), || {
            on_screen(|p| {
                if p.today.get() != Day::today() {
                    p.today.set(Day::today());
                    p.refresh();
                }
            });
        });
        program.go_live();
        program
    }

    /// Ends the threads. Without this the last edits would still be sent, but nobody would wait for them.
    pub fn stop() {
        if let Some(p) = PROGRAM.with(|p| p.borrow_mut().take()) {
            p.live.borrow_mut().take();
        }
    }

    pub(crate) fn go_live(self: &Rc<Self>) {
        *self.live.borrow_mut() = Some(Live::start(self.syncer.clone(), |error| on_screen(move |p| p.synced(error)), moved));
    }

    fn synced(self: &Rc<Self>, error: Option<ApiError>) {
        // A connection that comes back within seconds is not worth a message.
        if error == Some(ApiError::Offline) && self.error.borrow().is_none() && self.db().default_list().is_some() {
            let program = self.clone();
            Timer::single_shot(Duration::from_secs(4), move || {
                if program.account.offline_since.get() {
                    *program.error.borrow_mut() = Some(ApiError::Offline);
                    program.refresh();
                }
            });
            self.account.offline_since.set(true);
        } else {
            self.account.offline_since.set(error == Some(ApiError::Offline));
            *self.error.borrow_mut() = error;
        }
        self.refresh();
    }

    pub fn db(&self) -> Arc<Database> {
        self.syncer.storage.read()
    }

    pub fn edit<T>(self: &Rc<Self>, body: impl FnOnce(&mut Database) -> T) -> T {
        let result = self.syncer.storage.edit(body);
        self.refresh();
        if let Some(live) = &*self.live.borrow() {
            live.nudge();
        }
        result
    }

    /// Another process has changed the data: the connector for Claude.
    pub fn changed_outside(self: &Rc<Self>) {
        self.refresh();
        if let Some(live) = &*self.live.borrow() {
            live.nudge();
        }
    }

    pub fn reconnect(&self) {
        if let Some(live) = &*self.live.borrow() {
            live.reconnect();
        }
    }

    pub(crate) fn app<T>(&self, body: impl FnOnce(App) -> T) -> Option<T> {
        self.ui.upgrade().map(|ui| body(App::get(&ui)))
    }

    /// Language and colors
    pub(crate) fn apply_settings(&self) {
        let (db, Some(ui)) = (self.db(), self.ui.upgrade()) else { return };
        let chosen = db.settings.get("lang").and_then(Value::as_str).and_then(Language::parse);
        chosen.or_else(|| Language::parse(&system::language())).unwrap_or(Language::English).set();
        let mode = db.settings.get("mode").and_then(Value::as_i64).unwrap_or(0) as i32;
        let texts = T::get(&ui);
        texts.on_get(|text, _| tr(&text).into());
        texts.set_version(Language::current() as i32 + 1);
        Colors::get(&ui).set_dark(if mode == 0 { ui.get_system_is_dark() } else { mode == 2 });
        let app = App::get(&ui);
        app.set_language(chosen.and_then(|l| Language::ALL.iter().position(|(x, _)| *x == l)).map_or(0, |i| i as i32 + 1));
        app.set_mode(mode);
        app.set_autostart(system::autostart());
        app.set_tells_activity(!db.settings.contains_key("activity_off"));
        app.set_version(env!("CARGO_PKG_VERSION").into());
        app.set_weekdays(ModelRc::new(VecModel::from(words::weekdays().map(SharedString::from).to_vec())));
        let theme = |t: &themes::Theme| Theme {
            id: s(t.id),
            name: s(tr(t.name)),
            color: themes::hex(t.light.unwrap_or(t.tint)),
            dot: themes::hex(if t.light.is_some() { t.tint } else { 0xffffff }),
            picture: self.picture(t.id),
        };
        app.set_pictures(ModelRc::new(VecModel::from(THEMES[..PICTURES].iter().map(theme).collect::<Vec<_>>())));
        app.set_colors(ModelRc::new(VecModel::from(THEMES[PICTURES..].iter().map(theme).collect::<Vec<_>>())));
        *self.look.borrow_mut() = None;
        system::set_dark_title(self.is_dark());
    }

    pub fn system_colors_changed(self: &Rc<Self>) {
        self.apply_settings();
        self.refresh();
    }

    /// A small picture of a theme. It is made once.
    fn picture(&self, id: &str) -> slint::Image {
        let known = self.small.borrow().iter().find(|(name, _)| name == id).map(|(_, p)| p.clone());
        known.unwrap_or_else(|| {
            let made = THEMES.iter().find(|t| t.id == id).map_or_else(|| themes::small_photo(id.as_ref()), themes::small);
            self.small.borrow_mut().push((id.into(), made.clone()));
            made
        })
    }

    pub(crate) fn is_dark(&self) -> bool {
        self.ui.upgrade().is_some_and(|ui| Colors::get(&ui).get_dark())
    }

    fn connect_models(&self, ui: &MainWindow) {
        let (app, m) = (App::get(ui), &self.models);
        app.set_sides(m.sides.clone().into());
        app.set_lists(m.lists.clone().into());
        app.set_groups(m.groups.clone().into());
        app.set_lines(m.lines.clone().into());
        app.set_steps(m.steps.clone().into());
        app.set_files(m.files.clone().into());
        app.set_suggestions(m.suggestions.clone().into());
        app.set_due_choices(m.due.clone().into());
        app.set_reminder_choices(m.reminder.clone().into());
        app.set_repeat_choices(m.repeat.clone().into());
        app.set_assign_choices(m.assign.clone().into());
        app.set_new_assign_choices(m.new_assign.clone().into());
        app.set_members(m.members.clone().into());
        app.set_mentions(m.mentions.clone().into());
        app.set_cells(m.cells.clone().into());
        app.set_note(m.note.clone().into());
        app.set_categories(m.categories.clone().into());
        app.set_smart_lists(m.smart_lists.clone().into());
    }

    // What is on the screen

    /// Shows the latest data.
    pub fn refresh(self: &Rc<Self>) {
        let (db, Some(ui)) = (self.db(), self.ui.upgrade()) else { return };
        let app = App::get(&ui);
        // The list may have been deleted on another device.
        if self.view.borrow().list().is_some_and(|id| db.list(id).is_none()) {
            *self.view.borrow_mut() = View::MyDay;
        }
        if !app.get_task().is_empty() && db.task(&app.get_task()).is_none() {
            app.set_task("".into());
        }
        self.show_stage(&app, &db);
        self.show_sides(&app, &db);
        self.show_lines(&app, &db);
        self.show_chosen(&app, &db);
        self.show_task(&app, &db);
        self.show_habits(&app, &db);
        self.follow_note(&db);
        self.show_suggestions(&db);
        self.show_sharing(&app, &db);
        self.show_look(&ui, &db);
        self.schedule(&db);
    }

    /// A row on the left. Built-in views have an icon, the lists of the user a small picture of their theme.
    fn side(&self, view: &View, icon: Option<i32>, group: bool, db: &Database) -> Side {
        let look = Look::of(view, db, self.syncer.storage.folder());
        let picture = match (&look.photo, look.picture) {
            (Some(photo), _) if icon.is_none() => self.picture(&photo.to_string_lossy()),
            (None, Some(id)) if icon.is_none() => self.picture(id),
            _ => slint::Image::default(),
        };
        Side {
            id: s(view_name(view)),
            title: s(words::view(view, db)),
            count: if *view == View::Completed { 0 } else { db.open(view, self.today.get()).len() as i32 },
            kind: icon.is_none().into(),
            icon: icon.unwrap_or(-1),
            tint: if icon.is_none() { themes::hex(look.light.unwrap_or(look.tint)) } else { look.accent(self.is_dark()) },
            picture,
            group,
            open: false,
            shared: view.list().is_some_and(|id| db.shared_list(id).is_some()),
            foreign: view.list().is_some_and(|id| db.shared_list(id).is_some() && !db.owns(id)),
        }
    }

    fn show_sides(&self, app: &App, db: &Database) {
        let (lists, groups) = (db.lists(), db.groups());
        let home = db.default_list().map(|l| View::List(l.id().into()));
        let built_in = [(View::MyDay, 0), (View::Important, 1), (View::Planned, 2), (View::Assigned, 6), (View::All, 3), (View::Completed, 4)].into_iter().chain(home.map(|h| (h, 5)));
        let shown = built_in.filter(|(view, _)| (*view != View::Assigned || !db.shared.is_empty()) && (view.list().is_some() || db.shows(view, self.today.get())));
        let mut sides: Vec<Side> = shown.map(|(view, icon)| self.side(&view, Some(icon), false, db)).collect();
        // A group that has been deleted elsewhere leaves its lists behind.
        let group_of = |l: &TaskList| l.group().filter(|g| groups.iter().any(|x| x.id() == *g)).map(String::from);
        let of = |group: Option<&str>| -> Vec<Side> {
            let mine = lists.iter().filter(|l| !l.is_default() && group_of(l).as_deref() == group);
            mine.map(|l| self.side(&View::List(l.id().into()), None, group.is_some(), db)).collect()
        };
        sides.extend(of(None));
        for g in &groups {
            let open = db.settings.get(&format!("group_{}", g.id())) != Some(&Value::Bool(false));
            sides.push(Side { id: s(format!("group:{}", g.id())), title: s(g.name()), kind: 2, open, ..Side::default() });
            if open {
                sides.extend(of(Some(g.id())));
            }
        }
        update(&self.models.sides, sides);
        update(&self.models.lists, lists.iter().map(|l| choice(l.id(), words::list(l))).collect());
        update(&self.models.groups, groups.iter().map(|g| choice(g.id(), g.name())).collect());
        app.set_view(s(view_name(&self.view.borrow())));
    }

    fn line(&self, t: &TaskItem, view: Option<&View>, db: &Database, steps: &[Step]) -> Line {
        let today = self.today.get();
        let (due, reminder) = (t.due(), t.reminder().filter(|_| !t.is_done()));
        let late = !t.is_done() && due.is_some_and(|d| d < today);
        let mut before: Vec<String> = Vec::new();
        if !matches!(view, Some(View::MyDay | View::Planned)) && db.in_my_day(t, today) {
            before.push(tr("My Day").into());
        }
        // Planned tasks already have the day in the title of their section.
        let shown = due.filter(|_| view != Some(&View::Planned) || late).map(|d| words::day(d, today));
        let mut after: Vec<String> = Vec::new();
        if let Some(at) = reminder {
            after.push(words::reminder(at, if view == Some(&View::Planned) { due.unwrap_or(today) } else { today }));
        }
        if let Some(rule) = t.recurrence() {
            after.push(words::recurrence(&rule));
        }
        let mine: Vec<&Step> = steps.iter().filter(|s| s.task() == t.id()).collect();
        if !mine.is_empty() {
            after.push(trf("{0} of {1}", &[&mine.iter().filter(|s| s.is_done()).count(), &mine.len()]));
        }
        if !matches!(view, Some(View::List(_) | View::All)) {
            after.extend(db.list(t.list()).as_ref().map(words::list));
        }
        let (done_by, assignee) = (db.completer(t), db.assignee(t).filter(|_| view != Some(&View::Assigned)));
        let who = done_by.as_ref().or(assignee.as_ref()).map(|(id, name)| sharing::person(db, t.list(), id, name));
        let (before, mut after) = (before.join(" · "), after.join(" · "));
        if !after.is_empty() && (shown.is_some() || !before.is_empty()) {
            after = format!(" · {after}");
        }
        Line {
            kind: 0,
            id: s(t.id()),
            title: s(t.title()),
            before: s(if before.is_empty() || shown.is_none() { before } else { format!("{before} · ") }),
            due: s(shown.unwrap_or_default()),
            after: s(after),
            late,
            note: !t.note().is_empty(),
            files: t.has_files(),
            done: t.is_done(),
            important: t.is_important(),
            my_day: db.in_my_day(t, today),
            has_due: due.is_some(),
            list: s(t.list()),
            open: false,
            who: s(who.as_ref().map(|p| if done_by.is_some() { trf("Completed: {0}", &[&p.name]) } else { trf("Assigned to {0}", &[&p.name]) }).unwrap_or_default()),
            face: who.as_ref().map(|p| p.color).unwrap_or_default(),
            letter: who.map(|p| p.letter).unwrap_or_default(),
            tags: note::tags(&t.categories(), note::tone(self.is_dark())),
            has_tags: !t.categories().is_empty(),
            chosen: self.chosen.borrow().ids.iter().any(|id| id == t.id()),
        }
    }

    fn show_chosen(&self, app: &App, db: &Database) {
        // What has gone from the list is not chosen any more.
        let there: Vec<String> = self.models.lines.iter().filter(|l| l.kind == 0).map(|l| l.id.into()).collect();
        let mut chosen = self.chosen.borrow_mut();
        let before = chosen.ids.len();
        chosen.ids.retain(|id| there.contains(id));
        chosen.on &= before == 0 || !chosen.ids.is_empty();
        let tasks: Vec<TaskItem> = chosen.ids.iter().filter_map(|id| db.task(id)).collect();
        let all = |what: &dyn Fn(&TaskItem) -> bool| !tasks.is_empty() && tasks.iter().all(what);
        app.set_choosing(chosen.on);
        app.set_chosen_count(tasks.len() as i32);
        app.set_selected_text(s(trf("Selected: {0}", &[&tasks.len()])));
        app.set_chosen_my_day(all(&|t| db.in_my_day(t, self.today.get())));
        app.set_chosen_important(all(&TaskItem::is_important));
        app.set_chosen_done(all(&TaskItem::is_done));
        app.set_chosen_due(tasks.iter().any(|t| t.due().is_some()));
        update(&self.models.categories, db.categories().iter().map(|c| choice(c, c)).collect());
        app.set_version_of_data(app.get_version_of_data() + 1);
    }

    fn show_habits(&self, app: &App, db: &Database) {
        // The first switch says the opposite: new tasks on top.
        let habits: Vec<bool> = Habit::ALL.iter().map(|h| db.chosen(*h) != (*h == Habit::NewBelow)).collect();
        if app.get_habits().iter().collect::<Vec<_>>() != habits {
            app.set_habits(ModelRc::new(VecModel::from(habits)));
        }
        app.set_has_shared(!db.shared.is_empty());
        let views = [View::Important, View::Planned, View::Assigned, View::All, View::Completed].into_iter().filter(|v| *v != View::Assigned || !db.shared.is_empty());
        update(&self.models.smart_lists, views.map(|v| SmartList { id: s(v.kind()), title: s(words::view(&v, db)), shown: !db.hides(&v) }).collect());
    }

    /// The tasks that an action is about: with "*" or one of the chosen tasks all of them, in the order of the list
    fn meant(&self, id: &str) -> Vec<String> {
        let chosen = self.chosen.borrow();
        if id != "*" && !chosen.ids.iter().any(|x| x == id) {
            return vec![id.into()];
        }
        self.models.lines.iter().filter(|l| l.kind == 0 && chosen.ids.iter().any(|x| *x == l.id.as_str())).map(|l| l.id.into()).collect()
    }

    fn each(self: &Rc<Self>, id: &str, body: impl Fn(&mut Database, &str)) {
        let ids = self.meant(id);
        self.edit(|db| ids.iter().for_each(|id| body(db, id)));
    }

    /// One more task or one less, or all from the last one up to this one
    pub fn pick(self: &Rc<Self>, id: &str, range: bool) {
        let open = self.app(|a| a.get_task().to_string()).unwrap_or_default();
        {
            let mut chosen = self.chosen.borrow_mut();
            // The task that is open is the first of them.
            if !chosen.on && !open.is_empty() && open != id {
                (chosen.ids, chosen.anchor) = (vec![open.clone()], open);
            }
            let ids: Vec<String> = self.models.lines.iter().filter(|l| l.kind == 0).map(|l| l.id.into()).collect();
            let place = |x: &str| ids.iter().position(|y| y == x);
            match (range.then(|| place(&chosen.anchor)).flatten(), place(id)) {
                (Some(a), Some(b)) => chosen.ids = ids[a.min(b)..=a.max(b)].to_vec(),
                _ => {
                    if let Some(i) = chosen.ids.iter().position(|x| x == id) {
                        chosen.ids.remove(i);
                    } else {
                        chosen.ids.push(id.into());
                    }
                    chosen.anchor = id.into();
                }
            }
            chosen.on = !chosen.ids.is_empty();
        }
        self.app(|a| a.set_task("".into()));
        self.refresh();
    }

    fn choose_tasks(self: &Rc<Self>, on: bool, ids: Vec<String>) {
        *self.chosen.borrow_mut() = Chosen { on, anchor: ids.first().cloned().unwrap_or_default(), ids };
        if on {
            self.app(|a| a.set_task("".into()));
        }
        self.refresh();
    }

    fn show_lines(&self, app: &App, db: &Database) {
        let (view, today, steps) = (self.view.borrow().clone(), self.today.get(), db.steps());
        let query = trimmed(&app.get_search(), 200);
        let section = |title: String| Line { kind: 1, title: s(title), ..Line::default() };
        if !query.is_empty() {
            let found = db.search(&query);
            let mut lines = Vec::new();
            for (title, tasks) in [(tr("Tasks"), found.tasks.into_iter().map(|t| (t, None)).collect::<Vec<_>>()), (tr("In steps and notes"), found.inside.into_iter().map(|(t, x)| (t, Some(x))).collect())] {
                if !tasks.is_empty() {
                    lines.push(section(title.into()));
                }
                for (t, inside) in tasks {
                    let mut line = self.line(&t, None, db, &steps);
                    if let Some(text) = inside {
                        (line.before, line.due, line.after) = ("".into(), "".into(), s(text));
                    }
                    lines.push(line);
                }
            }
            app.set_title(s(tr("Search")));
            app.set_subtitle("".into());
            app.set_sorted_by("".into());
            app.set_can_sort(false);
            app.set_movable(false);
            app.set_empty_title(s(tr("Nothing found")));
            app.set_empty_text("".into());
            app.set_offers_import(false);
            return update(&self.models.lines, lines);
        }
        let (open, done) = (db.open(&view, today), db.done(&view, today));
        let list = view.list().and_then(|id| db.list(id));
        let counts = match &view {
            View::MyDay => words::full_date(today),
            View::List(id) => {
                let done = (!done.is_empty()).then(|| words::done_count(done.len()));
                let members = db.shared_list(id).map(|l| trf("Members: {0}", &[&db.people(&l).len()]));
                [Some(words::task_count(open.len())), done, members].into_iter().flatten().collect::<Vec<_>>().join(" · ")
            }
            _ => String::new(),
        };
        let (title, text) = match view {
            View::MyDay => (tr("Plan your day"), tr("Add the tasks you want to work on today. Tomorrow the list starts fresh.")),
            View::Important => (tr("No important tasks"), tr("Star a task and it will appear here.")),
            View::Planned => (tr("Nothing planned"), tr("Tasks with a due date appear here.")),
            View::Assigned => (tr("Nothing assigned to you"), tr("Tasks from shared lists that are assigned to you appear here.")),
            View::Completed => (tr("Nothing completed yet"), tr("Completed tasks appear here.")),
            _ => (tr("The list is empty"), tr("Add your first task below.")),
        };
        let title_of = |t: &TaskItem| match view {
            View::Planned if t.due() < Some(today) => tr("Overdue").into(),
            View::Planned => words::day(t.due().unwrap_or(today), today),
            View::All => db.list(t.list()).as_ref().map(words::list).unwrap_or_default(),
            _ => words::day(Day::at(t.completed()), today),
        };
        let mut lines = Vec::new();
        let has_sections = matches!(view, View::Planned | View::All | View::Completed);
        let mut last = String::new();
        for t in if view == View::Completed { &done } else { &open } {
            if has_sections && title_of(t) != last {
                last = title_of(t);
                lines.push(section(last.clone()));
            }
            lines.push(self.line(t, Some(&view), db, &steps));
        }
        if view != View::Completed && !done.is_empty() && list.as_ref().is_none_or(TaskList::shows_completed) {
            let shown = db.settings.get("done_open") != Some(&Value::Bool(false));
            lines.push(Line { kind: 2, title: s(format!("{} {}", tr("Completed"), done.len())), open: shown, ..Line::default() });
            if shown {
                lines.extend(done.iter().map(|t| self.line(t, Some(&view), db, &steps)));
            }
        }
        update(&self.models.lines, lines);
        app.set_title(s(words::view(&view, db)));
        app.set_subtitle(s(counts));
        app.set_empty_title(s(title));
        app.set_empty_text(s(text));
        app.set_offers_import(db.tasks().is_empty());
        let sort = list.as_ref().and_then(TaskList::sort);
        app.set_can_sort(list.is_some());
        app.set_is_default(list.as_ref().is_some_and(TaskList::is_default));
        app.set_sort(s(sort.and_then(|x| Sort::ALL.iter().find(|(y, _)| *y == x)).map_or("", |(_, n)| n)));
        app.set_sorted_by(s(sort.map(words::sorted_by).unwrap_or_default()));
        app.set_shows_completed(list.as_ref().is_none_or(TaskList::shows_completed));
        app.set_can_add(!matches!(view, View::Completed | View::Assigned));
        app.set_movable(sort.is_none() && !has_sections);
    }

    fn show_task(&self, app: &App, db: &Database) {
        let room = db.room.filter(|r| r.limit > 0);
        app.set_takes_files(room.is_some());
        app.set_files_room(s(room.map(|r| trf("{0} of {1} are taken", &[&words::size(r.used), &words::size(r.limit)])).unwrap_or_default()));
        app.set_files_part(room.map_or(0.0, |r| r.used as f32 / r.limit as f32));
        let draft = self.draft.borrow();
        let today = self.today.get();
        app.set_new_due(s(draft.due.map(|d| words::day(d, today)).unwrap_or_default()));
        app.set_new_reminder(s(draft.reminder.map(|r| words::reminder(r, today)).unwrap_or_default()));
        app.set_new_repeat(s(draft.rule.as_ref().map(words::recurrence).unwrap_or_default()));
        let here = self.view.borrow().list().and_then(|id| db.shared_list(id));
        let people = here.as_ref().map(|list| db.people(list)).unwrap_or_default();
        let chosen = people.iter().find(|(id, _)| Some(id) == draft.assignee.as_ref());
        app.set_new_assignee(s(chosen.map_or("", |(_, name)| words::called(name))));
        update(&self.models.members, self.members(here.as_deref(), false, db));
        update(&self.models.new_assign, self.members(here.as_deref(), chosen.is_some(), db));
        let Some(t) = db.task(&app.get_task()) else { return };
        let (shared, assignee, done_by) = (db.shared_list(t.list()), db.assignee(&t), db.completer(&t));
        update(&self.models.assign, self.members(shared.as_deref(), assignee.is_some(), db));
        let late = !t.is_done() && t.due().is_some_and(|d| d < today);
        let at = |r: Moment| if Day::at(r) == today { format!("{}, {}", tr("Today"), words::time(r)) } else { words::reminder(r, today) };
        app.set_open(Open {
            id: s(t.id()),
            list: s(t.list()),
            list_name: s(db.list(t.list()).as_ref().map(words::list).unwrap_or_default()),
            done: t.is_done(),
            important: t.is_important(),
            my_day: db.in_my_day(&t, today),
            tags: note::tags(&t.categories(), note::tone(self.is_dark())),
            has_tags: !t.categories().is_empty(),
            reminder: s(t.reminder().map(at).unwrap_or_default()),
            due: s(t.due().map(|d| trf("Due: {0}", &[&words::day(d, today)])).unwrap_or_default()),
            repeat: s(t.recurrence().as_ref().map(words::recurrence).unwrap_or_default()),
            late,
            shared: shared.is_some(),
            assignee: s(assignee.map(|(_, name)| trf("Assigned to {0}", &[&words::called(&name)])).unwrap_or_default()),
            footer: s(words::created(t.created(), t.is_done().then(|| t.completed()), today, done_by.as_ref().map(|(_, name)| words::called(name)))),
        });
        app.set_title_source(Source { key: s(t.id()), text: s(t.title()) });
        update(&self.models.note, note::lines(t.note()));
        self.show_files(&t, db);
        update(&self.models.steps, db.steps_of(t.id()).iter().map(|x| StepLine { id: s(x.id()), title: s(x.title()), done: x.is_done() }).collect());
    }

    fn show_files(&self, t: &TaskItem, db: &Database) {
        let progress = self.progress.borrow();
        let line = |f: &Attachment, about: String, u: Option<&Upload>| FileLine {
            id: s(&f.id),
            name: s(&f.name),
            kind: s(system::kind(&f.name)),
            about: s(about),
            part: progress.get(&f.id).copied().unwrap_or(-1.0),
            waiting: u.is_some(),
            problem: u.is_some_and(|u| u.problem.is_some()),
        };
        let percent = |f: &Attachment| progress.get(&f.id).map(|p| (p * 100.0).round() as i32);
        let there = t.files().into_iter().map(|f| {
            let about = percent(&f).map_or_else(|| words::size(f.size), |n| trf("Loading: {0}%", &[&n]));
            line(&f, about, None)
        });
        let coming = db.uploads_of(t.id()).map(|u| {
            let about = match (u.problem, percent(&u.file)) {
                (Some(why), _) => format!("{}. {}", words::not_sent(why), tr("Try again")),
                (None, Some(n)) => trf("Sending: {0}%", &[&n]),
                (None, None) => tr("Waiting to be sent").into(),
            };
            line(&u.file, about, Some(u))
        });
        update(&self.models.files, there.chain(coming).collect());
    }

    /// Who can be given a task in this list, and "none" if somebody has it
    fn members(&self, list: Option<&str>, taken: bool, db: &Database) -> Vec<Choice> {
        let Some(list) = list else { return Vec::new() };
        let me = db.member(list);
        let people = db.people(list).into_iter().map(|(id, name)| {
            let name = words::called(&name);
            choice(&id, if id == me { format!("{name} ({})", words::in_phrase(tr("You"))) } else { name.into() })
        });
        people.chain(taken.then(|| choice("none", tr("Remove assignment")))).collect()
    }

    /// What the text of a new task says about the member who should do it
    fn mentioned(&self, text: &str) -> Option<(String, Vec<(String, String)>)> {
        let db = self.db();
        mention(text, &db.people(&db.shared_list(self.view.borrow().list()?)?))
    }

    fn show_suggestions(&self, db: &Database) {
        let today = self.today.get();
        let found = db.suggestions(today);
        let mut lines = Vec::new();
        for (title, tasks) in [(tr("Due today or earlier"), found.due), (tr("Not finished on previous days"), found.earlier), (tr("Recently added"), found.recent)] {
            if !tasks.is_empty() {
                lines.push(Line { kind: 1, title: s(title), ..Line::default() });
            }
            lines.extend(tasks.iter().map(|t| {
                let about: Vec<String> = db.list(t.list()).as_ref().map(words::list).into_iter().chain(t.due().map(|d| words::day(d, today))).collect();
                Line { id: s(t.id()), title: s(t.title()), after: s(about.join(" · ")), ..Line::default() }
            }));
        }
        update(&self.models.suggestions, lines);
    }

    fn show_look(self: &Rc<Self>, ui: &MainWindow, db: &Database) {
        let (app, dark) = (App::get(ui), self.is_dark());
        let signing_in = !db.has_account();
        let mut look = Look::of(&self.view.borrow(), db, self.syncer.storage.folder());
        app.set_theme(s(if look.photo.is_some() { "photo" } else { &look.id }));
        if signing_in {
            look = Look { id: "philippines".into(), tint: THEMES[0].tint, light: None, picture: Some(THEMES[0].id), photo: None };
        } else if !app.get_search().trim().is_empty() {
            look = Look { id: String::new(), tint: 0x0F766E, light: None, picture: None, photo: None };
        }
        let new = Some((look.clone(), dark));
        if *self.look.borrow() == new {
            return;
        }
        let colors = Colors::get(ui);
        colors.set_back(look.background(dark).into());
        colors.set_on_back(look.foreground(dark));
        colors.set_tint(look.accent(dark));
        colors.set_card(look.card(dark));
        app.set_backdrop(slint::Image::default());
        *self.look.borrow_mut() = new;
        self.draw_backdrop();
    }

    /// The window has another size: the picture is made anew when it stays the same for a moment.
    fn resized(self: &Rc<Self>, width: f32, height: f32) {
        self.size.set((width, height));
        self.drawing.start(TimerMode::SingleShot, Duration::from_millis(120), || on_screen(Self::draw_backdrop));
    }

    fn draw_backdrop(self: &Rc<Self>) {
        let (Some((look, dark)), Some(ui)) = (self.look.borrow().clone(), self.ui.upgrade()) else { return };
        let ((mut width, mut height), scale) = (self.size.get(), ui.window().scale_factor());
        if !self.db().has_account() {
            let size = ui.window().size();
            (width, height) = (size.width as f32 / scale, size.height as f32 / scale);
        }
        if !look.has_picture() || width <= 0.0 {
            return;
        }
        thread::spawn(move || {
            let picture = look.backdrop(dark, (width * scale) as u32, (height * scale) as u32);
            on_screen(move |p| {
                if *p.look.borrow() == Some((look, dark)) {
                    let _ = p.app(|app| app.set_backdrop(picture.map_or_else(slint::Image::default, slint::Image::from_rgb8)));
                }
            });
        });
    }

    fn schedule(&self, db: &Database) {
        let time = now();
        let ahead = db.reminders(time, 200).into_iter().map(|r| Notice { list: db.list(&r.list).as_ref().map(words::list).unwrap_or_default(), reminder: r }).collect();
        let past = db.tasks().iter().filter(|t| !t.is_done() && t.reminder().is_some_and(|at| at <= time)).map(|t| t.id().into()).collect();
        let new = (ahead, past);
        if *self.notices.borrow() != new {
            self.notices.borrow_mut().clone_from(&new);
            let waiting = self.scheduling.clone();
            waiting.fetch_add(1, Ordering::SeqCst);
            thread::spawn(move || {
                // One after another, and only the latest state counts.
                static NEWEST: AtomicUsize = AtomicUsize::new(0);
                static TURN: Mutex<()> = Mutex::new(());
                let mine = NEWEST.fetch_add(1, Ordering::SeqCst) + 1;
                let _turn = TURN.lock();
                if NEWEST.load(Ordering::SeqCst) == mine {
                    let result = system::schedule(&new.0, &new.1);
                    if let (Err(e), true) = (result, std::env::var_os("ASTERLEO_MEASURE").is_some()) {
                        println!("reminders: {e:?}");
                    }
                }
                waiting.fetch_sub(1, Ordering::SeqCst);
            });
        }
    }

    /// Tells what others have done in the shared lists, unless the user is looking at the window anyway.
    fn announce(&self, all: &[Activity]) {
        let db = self.db();
        if system::is_looking() || db.settings.contains_key("activity_off") {
            return;
        }
        let news = words::news(all, &db);
        drop(db);
        thread::spawn(move || {
            if let (Err(e), true) = (system::announce(&news), std::env::var_os("ASTERLEO_MEASURE").is_some()) {
                println!("announce: {e:?}");
            }
        });
    }

    // What the user does

    pub fn show(self: &Rc<Self>, name: &str) {
        let Some(view) = parse_view(name) else { return };
        let changed = *self.view.borrow() != view;
        *self.view.borrow_mut() = view;
        self.stop_writing();
        self.chosen.take();
        self.app(|app| {
            if changed {
                app.set_task("".into());
            }
            app.set_search("".into());
        });
        *self.draft.borrow_mut() = Draft::default();
        update(&self.models.mentions, Vec::new());
        self.refresh();
    }

    pub fn open_task(self: &Rc<Self>, id: &str) {
        self.stop_writing();
        self.chosen.take();
        self.app(|app| app.set_task(id.into()));
        self.refresh();
    }

    pub fn open_panel(self: &Rc<Self>, name: &str) {
        self.app(|app| app.set_panel(name.into()));
    }

    pub(crate) fn close_panel(self: &Rc<Self>) {
        let panel = self.app(|a| a.get_panel()).unwrap_or_default();
        self.open_panel("");
        self.sharing_closed(&panel, *self.naming.borrow() == "me");
        self.refresh();
    }

    /// Asks first, if the user wants to be asked.
    fn delete_tasks(self: &Rc<Self>, id: &str) {
        let (db, ids) = (self.db(), self.meant(id));
        let tasks: Vec<TaskItem> = ids.iter().filter_map(|id| db.task(id)).collect();
        if tasks.is_empty() {
            return;
        }
        if db.chosen(Habit::AskBeforeDeleting) {
            return match &tasks[..] {
                [one] => self.ask(Ask::DeleteTasks(ids), "Delete task?", trf("The task “{0}” will be deleted permanently.", &[&one.title()]), "Delete"),
                _ => self.ask(Ask::DeleteTasks(ids), "Delete selected tasks?", trf("Tasks to be deleted permanently: {0}", &[&tasks.len()]), "Delete"),
            };
        }
        self.app(|app| {
            app.set_said("".into());
            app.set_undo(if tasks.len() > 1 { trf("Tasks deleted: {0}", &[&tasks.len()]) } else { tr("Task deleted").into() }.into());
        });
        *self.deleted.borrow_mut() = tasks;
        self.remove_tasks(&ids);
        self.undo.start(TimerMode::SingleShot, Duration::from_secs(6), || {
            on_screen(|p| {
                p.deleted.take();
                p.app(|app| app.set_undo("".into()));
            });
        });
    }

    pub(crate) fn remove_tasks(self: &Rc<Self>, ids: &[String]) {
        self.app(|app| {
            if ids.iter().any(|id| *id == app.get_task().as_str()) {
                app.set_task("".into());
            }
        });
        self.edit(|db| ids.iter().for_each(|id| db.delete(Table::Tasks, id)));
    }

    /// Shows for some seconds what the user should know.
    pub(crate) fn say(self: &Rc<Self>, text: String) {
        self.app(|app| {
            app.set_undo("".into());
            app.set_said(text.into());
        });
        self.undo.start(TimerMode::SingleShot, Duration::from_secs(12), || {
            on_screen(|p| {
                let _ = p.app(|app| app.set_said("".into()));
            });
        });
    }

    /// Adds files to the task that is open. Copying them may take a moment.
    pub fn add_files(self: &Rc<Self>, paths: Vec<PathBuf>) {
        let (syncer, task) = (self.syncer.clone(), self.app(|a| a.get_task().to_string()).unwrap_or_default());
        if task.is_empty() || !self.db().allows_files() {
            return;
        }
        thread::spawn(move || {
            let mut problems: Vec<String> = Vec::new();
            for path in paths {
                if let Err(why) = syncer.add_file(&task, &path) {
                    let text = words::no_room(why, &path.file_name().unwrap_or_default().to_string_lossy(), syncer.storage.read().room.unwrap_or_default());
                    if !problems.contains(&text) {
                        problems.push(text);
                    }
                }
                on_screen(Self::changed_outside);
            }
            if !problems.is_empty() {
                on_screen(move |p| p.say(problems.join(" ")));
            }
        });
    }

    /// Opens a file, or sends it once more if that was not possible.
    fn open_file(self: &Rc<Self>, id: &str) {
        let db = self.db();
        let Some(task) = db.task(&self.app(|a| a.get_task()).unwrap_or_default()) else { return };
        if db.uploads_of(task.id()).any(|u| u.file.id == id) {
            return self.edit(|db| db.retry_file(id));
        }
        let Some(file) = task.files().into_iter().find(|f| f.id == id) else { return };
        if self.progress.borrow().contains_key(id) {
            return; // it is on its way
        }
        moved(id, Some(0.0));
        let syncer = self.syncer.clone();
        thread::spawn(move || {
            let result = syncer.fetch_file(&file, &|part| moved(&file.id, Some(part)));
            moved(&file.id, None);
            on_screen(move |p| match result {
                Ok(path) => system::open_file(&path),
                Err(e) => p.say(words::file_problem(&e)),
            });
        });
    }

    fn remove_file(self: &Rc<Self>, id: &str) {
        let (db, task) = (self.db(), self.app(|a| a.get_task().to_string()).unwrap_or_default());
        // One that is only on its way is nothing to be sorry for.
        match db.task(&task).and_then(|t| t.files().into_iter().find(|f| f.id == id)) {
            Some(f) => self.ask(Ask::DeleteFile(task, id.into()), "Delete file?", trf("“{0}” will be deleted permanently.", &[&f.name]), "Delete"),
            None => self.edit(|db| db.remove_file(&task, id)),
        }
    }

    /// Moves something in the list of open tasks. The indices count all lines.
    fn reorder(self: &Rc<Self>, from: usize, to: usize) {
        let tasks = self.db().open(&self.view.borrow(), self.today.get());
        if from != to && from < tasks.len() && to < tasks.len() {
            self.edit(|db| db.reorder(Table::Tasks, tasks, from, to));
        }
    }

    fn move_side(self: &Rc<Self>, id: &str, to: usize) {
        let (Some(View::List(id)), Some(target)) = (parse_view(id), self.models.sides.row_data(to)) else { return };
        let Some(View::List(target)) = parse_view(&target.id) else { return };
        let db = self.db();
        let group = db.list(&target).and_then(|l| l.group().map(String::from));
        let group = group.filter(|g| db.groups().iter().any(|x| x.id() == g));
        let shown: Vec<TaskList> = db.lists().into_iter().filter(|l| !l.is_default() && (l.id() == id || l.group().filter(|g| db.groups().iter().any(|x| x.id() == *g)) == group.as_deref())).collect();
        let place = |id: &str| shown.iter().position(|l| l.id() == id);
        let (Some(from), Some(to)) = (place(&id), place(&target)) else { return };
        if from == to {
            return;
        }
        self.edit(|db| {
            db.change(Table::Lists, &id, [("group_id", group.map_or(Value::Null, Value::from))]);
            db.reorder(Table::Lists, shown, from, to);
        });
    }

    /// Asks for a name or something like that. `what` says for what, see name_given.
    pub(crate) fn ask_name(self: &Rc<Self>, what: &str, title: &str, old: &str) {
        self.naming.replace(what.into());
        self.app(|a| {
            a.set_name(old.into());
            a.set_name_title(tr(title).into());
            a.set_name_optional(what == "link");
        });
        self.open_panel("name");
    }

    fn name_given(self: &Rc<Self>) {
        let (what, name) = (self.naming.take(), self.app(|a| trimmed(&a.get_name(), 2000)).unwrap_or_default());
        if what == "link" {
            self.open_panel("");
            return self.link_given(&name);
        }
        let name = trimmed(&name, 200);
        if name.is_empty() {
            return;
        }
        self.open_panel("");
        if what == "me" {
            return self.rename_me(&name);
        }
        let rename = |t: Table, id: &str| self.edit(|db| db.change(t, id, [("name", name.as_str().into())]));
        match what.split_once(':') {
            Some(("category", id)) => {
                // The same name in other letters is no other category.
                let known = self.db().categories().into_iter().find(|c| c.to_lowercase() == name.to_lowercase());
                self.set_category(id, &known.unwrap_or(trimmed(&name, 100)), true);
            }
            Some(("list", id)) => rename(Table::Lists, id),
            Some(("group", id)) => rename(Table::Groups, id),
            Some((_, group)) => {
                let id = self.edit(|db| db.add_list(&name, Some(group)));
                self.show(&format!("list:{id}"));
            }
            None if what == "group" => drop(self.edit(|db| db.add_group(&name))),
            None => {
                let id = self.edit(|db| db.add_list(&name, None));
                self.show(&format!("list:{id}"));
            }
        }
    }

    fn set_category(self: &Rc<Self>, id: &str, name: &str, on: bool) {
        self.each(id, |db, id| {
            let mut all = db.task(id).map(|t| t.categories()).unwrap_or_default();
            all.retain(|c| c != name);
            if on {
                all.push(name.into());
            }
            db.set_categories(id, &all);
        });
    }

    pub(crate) fn ask(self: &Rc<Self>, what: Ask, title: &str, text: String, yes: &str) {
        *self.ask.borrow_mut() = Some(what);
        self.app(|app| {
            app.set_ask_title(tr(title).into());
            app.set_ask_text(text.into());
            app.set_ask_yes(tr(yes).into());
        });
        self.open_panel("ask");
    }

    fn set_theme(self: &Rc<Self>, id: Option<&str>) {
        let (view, folder) = (self.view.borrow().clone(), self.syncer.storage.folder());
        self.edit(|db| {
            remove_photo(db, &view, folder);
            if db.theme(&view).as_deref() != id {
                db.set_theme(&view, id);
            }
        });
    }

    pub fn use_photo(self: &Rc<Self>, photo: std::path::PathBuf) {
        let (folder, view) = (self.syncer.storage.folder().to_path_buf(), self.view.borrow().clone());
        thread::spawn(move || {
            let name = format!("photo-{}.jpg", random_id());
            if themes::shrink(&photo, &folder.join(&name)).is_some() {
                on_screen(move |p| {
                    p.edit(|db| {
                        remove_photo(db, &view, &folder);
                        db.set(&themes::photo_key(&view), name);
                    })
                });
            }
        });
    }

    // Dates

    fn prepare_choices(&self) {
        let today = self.today.get();
        let has = |kind: &str| {
            self.app(|app| match kind {
                "due" => !app.get_open().due.is_empty() && !app.get_task().is_empty(),
                "reminder" => !app.get_open().reminder.is_empty() && !app.get_task().is_empty(),
                _ => !app.get_open().repeat.is_empty() && !app.get_task().is_empty(),
            })
            .unwrap_or(false)
        };
        let next = today.next_monday();
        let mut due = vec![
            choice("today", tr("Today")),
            choice("tomorrow", tr("Tomorrow")),
            choice("week", format!("{}, {}", tr("Next week"), words::weekday(next))),
            choice("pick", tr("Pick a date")),
        ];
        let hour = (now() - today.time(0, 0)) / 3_600_000 + 3;
        let mut reminder = Vec::new();
        if hour < 24 {
            reminder.push(choice(format!("at:{}", today.time(hour as u32, 0)), format!("{}, {hour:02}:00", tr("Later today"))));
        }
        reminder.push(choice(format!("at:{}", (today + 1).time(9, 0)), format!("{}, 09:00", tr("Tomorrow"))));
        reminder.push(choice(format!("at:{}", next.time(9, 0)), format!("{}, {} 09:00", tr("Next week"), words::weekday(next))));
        reminder.push(choice("pick", tr("Pick a date and time")));
        let mut repeat = vec![
            choice("daily", tr("Daily")),
            choice("weekdays", tr("Weekdays")),
            choice("weekly", tr("Weekly")),
            choice("monthly", tr("Monthly")),
            choice("yearly", tr("Yearly")),
            choice("pick", tr("Custom")),
        ];
        for (kind, choices, text) in [("due", &mut due, "Remove due date"), ("reminder", &mut reminder, "Remove reminder"), ("repeat", &mut repeat, "Do not repeat")] {
            if has(kind) {
                choices.push(choice("none", tr(text)));
            }
        }
        update(&self.models.due, due);
        update(&self.models.reminder, reminder);
        update(&self.models.repeat, repeat);
    }

    fn choose(self: &Rc<Self>, kind: &str, task: &str, what: &str) {
        let today = self.today.get();
        if what == "pick" {
            return self.begin_picking(kind, task);
        }
        match kind {
            "due" => self.set_due(task, match what {
                "today" => Some(today),
                "tomorrow" => Some(today + 1),
                "week" => Some(today.next_monday()),
                _ => None,
            }),
            "reminder" => self.set_reminder(task, what.strip_prefix("at:").and_then(|x| x.parse().ok())),
            "repeat" => self.set_rule(task, match what {
                "daily" => Some(Recurrence::every(Frequency::Daily)),
                "weekdays" => Some(Recurrence::weekdays()),
                "weekly" => Some(Recurrence::every(Frequency::Weekly)),
                "monthly" => Some(Recurrence::every(Frequency::Monthly)),
                "yearly" => Some(Recurrence::every(Frequency::Yearly)),
                _ => None,
            }),
            "assign" => {
                let member = (what != "none").then_some(what);
                if task.is_empty() {
                    self.draft.borrow_mut().assignee = member.map(String::from);
                    return self.refresh();
                }
                self.each(task, |db, id| db.assign(id, member))
            }
            _ => self.move_tasks(task, what),
        }
    }

    fn move_tasks(self: &Rc<Self>, id: &str, list: &str) {
        self.each(id, |db, id| {
            if db.task(id).is_some_and(|t| t.list() != list) {
                db.change(Table::Tasks, id, [("list_id", list.into())]);
            }
        });
    }

    fn set_due(self: &Rc<Self>, task: &str, due: Option<Day>) {
        if task.is_empty() {
            self.draft.borrow_mut().due = due;
            return self.refresh();
        }
        self.each(task, |db, id| db.set_due(id, due));
    }

    fn set_reminder(self: &Rc<Self>, task: &str, at: Option<Moment>) {
        if task.is_empty() {
            self.draft.borrow_mut().reminder = at;
            return self.refresh();
        }
        self.edit(|db| db.set_reminder(task, at));
    }

    fn set_rule(self: &Rc<Self>, task: &str, rule: Option<Recurrence>) {
        if task.is_empty() {
            self.draft.borrow_mut().rule = rule;
            return self.refresh();
        }
        self.edit(|db| db.set_recurrence(task, rule));
    }

    fn begin_picking(self: &Rc<Self>, kind: &str, task: &str) {
        let (known, draft, today) = (self.db().task(task), self.draft.borrow().clone(), self.today.get());
        let reminder = known.as_ref().map_or(draft.reminder, TaskItem::reminder);
        let due = known.as_ref().map_or(draft.due, TaskItem::due);
        let rule = known.as_ref().map_or(draft.rule, TaskItem::recurrence).unwrap_or(Recurrence::every(Frequency::Weekly));
        let next_hour = (now() / 3_600_000 + 1) * 3_600_000;
        let day = if kind == "reminder" { Day::at(reminder.unwrap_or(next_hour)) } else { due.unwrap_or(today) };
        *self.pick.borrow_mut() = Pick { kind: kind.into(), task: task.into(), month: day, day, days: (1..=7).map(|d| rule.days.contains(&d)).collect() };
        self.app(|app| {
            let time = words::time(reminder.unwrap_or(next_hour));
            app.set_hour(time[..2].into());
            app.set_minute(time[3..].into());
            app.set_every(rule.interval);
            app.set_unit(rule.frequency as i32);
        });
        self.show_pick();
        self.open_panel(match kind {
            "due" => "calendar",
            "reminder" => "calendar-time",
            _ => "repeat",
        });
    }

    fn show_pick(&self) {
        let (pick, today) = (self.pick.borrow(), self.today.get());
        let first = pick.month - (pick.month.day() - 1);
        let cells = (0..42).map(|i| {
            let d = first.monday() + i;
            DayCell { number: d.day(), day: d.0, inside: d.month() == first.month(), today: d == today, chosen: d == pick.day }
        });
        update(&self.models.cells, cells.collect());
        self.app(|app| {
            app.set_month(words::month(first).into());
            app.set_on_days(ModelRc::new(VecModel::from(pick.days.clone())));
        });
    }

    fn save_picked(self: &Rc<Self>) {
        let pick = self.pick.borrow().clone();
        let Some((hour, minute, every, unit)) = self.app(|a| (a.get_hour().parse::<u32>(), a.get_minute().parse::<u32>(), a.get_every(), a.get_unit())) else { return };
        self.open_panel("");
        match pick.kind.as_str() {
            "due" => self.set_due(&pick.task, Some(pick.day)),
            "reminder" => self.set_reminder(&pick.task, Some(pick.day.time(hour.unwrap_or(9).min(23), minute.unwrap_or(0).min(59)))),
            _ => {
                let frequency = [Frequency::Daily, Frequency::Weekly, Frequency::Monthly, Frequency::Yearly][unit.clamp(0, 3) as usize];
                let days = (1..=7).filter(|d| frequency == Frequency::Weekly && pick.days[*d as usize - 1]);
                self.set_rule(&pick.task, Some(Recurrence::new(frequency, every, days)));
            }
        }
    }

    fn move_in_list(self: &Rc<Self>, step: i32) {
        let ids: Vec<SharedString> = self.models.lines.iter().filter(|l| l.kind == 0).map(|l| l.id).collect();
        let current = self.app(|a| a.get_task()).unwrap_or_default();
        let next = match ids.iter().position(|id| *id == current) {
            Some(i) => (i as i32 + step).clamp(0, ids.len() as i32 - 1) as usize,
            None => 0,
        };
        if let Some(id) = ids.get(next) {
            self.open_task(id);
        }
    }

    fn connect_callbacks(self: &Rc<Self>, ui: &MainWindow) {
        let app = App::get(ui);
        /// on!(p, callback, |arguments| action): the program lives as long as the window.
        macro_rules! on {
            ($target:expr, $name:ident, |$p:ident $(, $a:ident)*| $body:expr) => {{
                let program = Rc::downgrade(self);
                $target.$name(move |$($a),*| { if let Some($p) = program.upgrade() { let _ = $body; } });
            }};
        }
        on!(ui, on_move_in_list, |p, step| p.move_in_list(step));
        on!(ui, on_colors_changed, |p| p.system_colors_changed());
        on!(app, on_show, |p, name| p.show(&name));
        on!(app, on_searched, |p| {
            p.app(|a| a.set_task("".into()));
            p.refresh()
        });
        on!(app, on_toggle_group, |p, id| {
            let key = format!("group_{}", id.trim_start_matches("group:"));
            p.edit(|db| {
                let open = db.settings.get(&key) != Some(&Value::Bool(false));
                db.set(&key, !open);
            })
        });
        on!(app, on_name_wanted, |p, what, old| {
            p.ask_name(&what, match what.as_str() {
                "list" => "New list",
                "group" => "New group",
                x if x.starts_with("list-in:") => "New list",
                x if x.starts_with("group:") => "Group name",
                "me" => "Your name",
                _ => "List name",
            }, &old)
        });
        on!(app, on_new_category, |p, id| p.ask_name(&format!("category:{id}"), "New category", ""));
        on!(app, on_set_category, |p, id, name, on| p.set_category(&id, &name, on));
        let program = Rc::downgrade(self);
        app.on_has_category(move |id, name, _| {
            let Some(p) = program.upgrade() else { return false };
            let (db, ids) = (p.db(), p.meant(&id));
            !ids.is_empty() && ids.iter().all(|id| db.task(id).is_some_and(|t| t.categories().iter().any(|c| *c == name.as_str())))
        });
        on!(app, on_begin_choosing, |p, id| p.choose_tasks(true, if id.is_empty() { Vec::new() } else { vec![id.into()] }));
        on!(app, on_pick, |p, id, range| p.pick(&id, range));
        on!(app, on_pick_all, |p| p.choose_tasks(true, p.models.lines.iter().filter(|l| l.kind == 0).map(|l| l.id.into()).collect()));
        on!(app, on_end_choosing, |p| p.choose_tasks(false, Vec::new()));
        on!(app, on_set_habit, |p, i, on| {
            let habit = Habit::ALL[i as usize % Habit::ALL.len()];
            p.edit(|db| db.choose(habit, on != (habit == Habit::NewBelow)))
        });
        on!(app, on_set_smart_list, |p, id, shown| {
            if let Some(view) = parse_view(&id) { p.edit(|db| db.hide(&view, !shown)) }
        });
        on!(app, on_name_given, |p| p.name_given());
        on!(app, on_delete_side, |p, id| match id.split_once(':') {
            Some(("group", id)) => p.edit(|db| db.delete_group(id)),
            Some((_, id)) => {
                if p.db().shared_list(id).is_some() {
                    return p.ask_to_leave(id);
                }
                let name = p.db().list(id).as_ref().map(words::list).unwrap_or_default();
                p.ask(Ask::DeleteList(id.into()), "Delete list?", trf("“{0}” and all its tasks will be deleted permanently.", &[&name]), "Delete")
            }
            None => {}
        });
        on!(app, on_move_side, |p, id, _from, to| p.move_side(&id, to as usize));
        on!(app, on_set_group, |p, list, group| {
            let group = if group.is_empty() { Value::Null } else { group.as_str().into() };
            p.edit(|db| db.change(Table::Lists, list.trim_start_matches("list:"), [("group_id", group)]))
        });
        on!(app, on_set_done, |p, id, done| p.each(&id, |db, id| db.set_done(id, done)));
        on!(app, on_set_important, |p, id, on| {
            // The first one comes last, and so it stays above the others.
            let ids = p.meant(&id);
            p.edit(|db| ids.iter().rev().for_each(|id| db.set_important(id, on)))
        });
        on!(app, on_set_my_day, |p, id, on| p.each(&id, |db, id| db.set_my_day(id, on)));
        on!(app, on_set_due, |p, id, days| p.set_due(&id, (days >= 0).then(|| p.today.get() + days)));
        on!(app, on_set_list, |p, id, list| p.move_tasks(&id, list.trim_start_matches("list:")));
        on!(app, on_delete_task, |p, id| p.delete_tasks(&id));
        on!(app, on_undo_clicked, |p| {
            p.app(|a| a.set_undo("".into()));
            let tasks = p.deleted.take();
            p.edit(|db| tasks.iter().for_each(|t| db.restore(t)))
        });
        on!(app, on_reorder, |p, from, to| p.reorder(from as usize, to as usize));
        on!(app, on_set_sort, |p, key| {
            let list = p.view.borrow().list().map(String::from);
            let key = if key.is_empty() { Value::Null } else { key.as_str().into() };
            if let Some(list) = list { p.edit(|db| db.change(Table::Lists, &list, [("sort_by", key)])) }
        });
        on!(app, on_set_shows_completed, |p, on| {
            let list = p.view.borrow().list().map(String::from);
            if let Some(list) = list { p.edit(|db| db.change(Table::Lists, &list, [("show_completed", on.into())])) }
        });
        on!(app, on_toggle_completed, |p| p.edit(|db| {
            let open = db.settings.get("done_open") != Some(&Value::Bool(false));
            db.set("done_open", !open);
        }));
        on!(app, on_resized, |p, width, height| p.resized(width, height));
        on!(app, on_add_task, |p, title| {
            let (title, view, draft) = (trimmed(&title, 1000), p.view.borrow().clone(), p.draft.take());
            if title.is_empty() {
                return;
            }
            update(&p.models.mentions, Vec::new());
            p.edit(|db| {
                let assignee = draft.assignee.filter(|m| view.list().and_then(|l| db.shared_list(l)).is_some_and(|l| db.people(&l).iter().any(|(id, _)| id == m)));
                db.add_task(NewTask {
                    title: &title,
                    list: view.list(),
                    important: view == View::Important,
                    my_day: view == View::MyDay,
                    due: draft.due.or((view == View::Planned).then(Day::today)),
                    reminder: draft.reminder,
                    recurrence: draft.rule,
                    assignee: assignee.as_deref(),
                })
            })
        });
        on!(app, on_typed, |p, text| {
            let (db, view) = (p.db(), p.view.borrow().clone());
            let found = p.mentioned(&text).map(|(_, found)| found).unwrap_or_default();
            update(&p.models.mentions, found.iter().take(6).map(|(id, name)| sharing::person(&db, view.list().unwrap_or_default(), id, name)).collect())
        });
        let program = Rc::downgrade(self);
        app.on_mention(move |text, i| {
            let Some((p, (rest, found))) = program.upgrade().and_then(|p| p.mentioned(&text).map(|m| (p, m))) else { return text };
            p.draft.borrow_mut().assignee = found.get(i as usize).map(|(id, _)| id.clone());
            update(&p.models.mentions, Vec::new());
            p.refresh();
            if rest.is_empty() { rest.into() } else { format!("{rest} ").into() }
        });
        on!(app, on_add_files, |_p| system::choose_files(tr("Add file"), |paths| on_screen(|p| p.add_files(paths))));
        on!(app, on_open_file, |p, id| p.open_file(&id));
        on!(app, on_remove_file, |p, id| p.remove_file(&id));
        on!(app, on_settings_opened, |p| {
            let syncer = p.syncer.clone();
            thread::spawn(move || {
                if syncer.ask_room().is_ok() {
                    on_screen(Self::refresh);
                }
            })
        });
        on!(app, on_open_task, |p, id| p.open_task(&id));
        on!(app, on_save_title, |p, id, text| p.edit(|db| db.change(Table::Tasks, &id, [("title", trimmed(&text.replace('\n', " "), 1000).into())])));
        on!(app, on_add_step, |p, text| {
            let (text, id) = (trimmed(&text, 1000), p.app(|a| a.get_task()).unwrap_or_default());
            if !text.is_empty() { p.edit(|db| db.add_step(&text, &id)); }
        });
        on!(app, on_save_step, |p, id, text| p.edit(|db| db.change(Table::Steps, &id, [("title", trimmed(&text.replace('\n', " "), 1000).into())])));
        on!(app, on_set_step, |p, id, done| p.edit(|db| db.change(Table::Steps, &id, [("is_completed", done.into())])));
        on!(app, on_delete_step, |p, id| p.edit(|db| db.delete(Table::Steps, &id)));
        on!(app, on_step_to_task, |p, id| {
            let task = p.app(|a| a.get_task()).unwrap_or_default();
            p.edit(|db| {
                let (Some(step), Some(task)) = (db.steps_of(&task).into_iter().find(|x| x.id() == id.as_str()), db.task(&task)) else { return };
                db.add_task(NewTask { title: step.title(), list: Some(task.list()), ..NewTask::default() });
                db.delete(Table::Steps, &id);
            })
        });
        on!(app, on_move_step, |p, from, to| {
            let steps = p.db().steps_of(&p.app(|a| a.get_task()).unwrap_or_default());
            if (from as usize) < steps.len() && (to as usize) < steps.len() { p.edit(|db| db.reorder(Table::Steps, steps, from as usize, to as usize)) }
        });
        on!(app, on_prepare_choices, |p| p.prepare_choices());
        on!(app, on_choose, |p, kind, task, what| p.choose(&kind, &task, &what));
        on!(app, on_turn_month, |p, step| {
            let month = p.pick.borrow().month;
            p.pick.borrow_mut().month = Day::new(month.year(), month.month() + step, 1);
            p.show_pick()
        });
        on!(app, on_pick_day, |p, day| {
            let day = Day(day);
            {
                let mut pick = p.pick.borrow_mut();
                (pick.day, pick.month) = (day, day);
            }
            p.show_pick()
        });
        on!(app, on_toggle_day, |p, i| {
            p.pick.borrow_mut().days[i as usize] ^= true;
            p.show_pick()
        });
        on!(app, on_save_picked, |p| p.save_picked());
        on!(app, on_panel_closed, |p| p.close_panel());
        on!(app, on_set_theme, |p, id| p.set_theme((!id.is_empty()).then_some(id.as_str())));
        on!(app, on_choose_photo, |_p| system::choose_photo(tr("Your photo"), |photo| on_screen(|p| p.use_photo(photo))));
        on!(app, on_set_language, |p, i| {
            p.edit(|db| db.set("lang", (i > 0).then(|| Language::ALL[i as usize - 1].1).map_or(Value::Null, Value::from)));
            p.system_colors_changed()
        });
        on!(app, on_set_mode, |p, i| {
            p.edit(|db| db.set("mode", if i == 0 { Value::Null } else { i.into() }));
            p.system_colors_changed()
        });
        on!(app, on_set_tells_activity, |p, on| {
            p.syncer.storage.edit(|db| db.set("activity_off", if on { Value::Null } else { true.into() }));
            p.app(|app| app.set_tells_activity(on));
        });
        on!(app, on_set_autostart, |p, on| {
            system::set_autostart(on);
            p.apply_settings();
            p.refresh()
        });
    }
}

/// Some more of a file has been sent or fetched; None at the end.
fn moved(id: &str, part: Option<f32>) {
    let id = id.to_string();
    on_screen(move |p| {
        match part {
            Some(part) => p.progress.borrow_mut().insert(id, part),
            None => p.progress.borrow_mut().remove(&id),
        };
        let db = p.db();
        if let Some(t) = db.task(&p.app(|a| a.get_task()).unwrap_or_default()) {
            p.show_files(&t, &db);
        }
    });
}

fn remove_photo(db: &mut Database, view: &View, folder: &std::path::Path) {
    let key = themes::photo_key(view);
    if let Some(old) = db.settings.get(&key).and_then(Value::as_str) {
        let _ = std::fs::remove_file(folder.join(old));
        db.set(&key, Value::Null);
    }
}
