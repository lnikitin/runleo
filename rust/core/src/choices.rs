//! What the user has chosen in the settings. It is a row of the account, so that all devices do the same.

use crate::database::{fields, optional};
use crate::keys::named;
use crate::rows::RowExt;
use crate::{Database, Day, Entity, Table, TaskItem, View};
use serde_json::Value;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Choice {
    /// New tasks go to the end of the list.
    NewBelow,
    /// A task that becomes important goes to the top.
    ImportantFirst,
    AskBeforeDeleting,
    /// My Day has the tasks that are due today without being asked.
    DueInMyDay,
    HideEmpty,
}

impl Choice {
    pub const ALL: [Choice; 5] = [Choice::NewBelow, Choice::ImportantFirst, Choice::AskBeforeDeleting, Choice::DueInMyDay, Choice::HideEmpty];

    /// The field and what holds until the user chooses, the same as in Microsoft To Do
    fn field(self) -> (&'static str, bool) {
        match self {
            Choice::NewBelow => ("new_below", false),
            Choice::ImportantFirst => ("important_first", true),
            Choice::AskBeforeDeleting => ("ask_before_deleting", true),
            Choice::DueInMyDay => ("due_in_my_day", false),
            Choice::HideEmpty => ("hide_empty", false),
        }
    }
}

const SETTINGS: &str = "settings";

impl Database {
    pub fn chosen(&self, what: Choice) -> bool {
        let (field, normal) = what.field();
        self.main.live(Table::Views, &self.view_id(SETTINGS)).and_then(|r| r.get(field)?.as_bool()).unwrap_or(normal)
    }

    pub fn choose(&mut self, what: Choice, on: bool) {
        if self.chosen(what) != on {
            let id = self.view_id(SETTINGS);
            self.write(None, Table::Views, &id, &fields([("kind", SETTINGS.into()), (what.field().0, on.into()), ("deleted", false.into())]));
        }
    }

    /// Whether the user has taken this built-in view out of the menu
    pub fn hides(&self, view: &View) -> bool {
        self.main.live(Table::Views, &self.view_id(view.kind())).is_some_and(|r| r.flag("hidden"))
    }

    pub fn hide(&mut self, view: &View, on: bool) {
        if self.hides(view) != on {
            let id = self.view_id(view.kind());
            self.write(None, Table::Views, &id, &fields([("kind", view.kind().into()), ("hidden", on.into()), ("deleted", false.into())]));
        }
    }

    /// Whether the menu has this built-in view
    pub fn shows(&self, view: &View, today: Day) -> bool {
        *view == View::MyDay || !self.hides(view) && (!self.chosen(Choice::HideEmpty) || !if *view == View::Completed { self.done(view, today) } else { self.open(view, today) }.is_empty())
    }

    // Important, My Day

    /// The place of a new task
    pub(crate) fn new_position(&self) -> f64 {
        let tasks = self.tasks();
        let positions = tasks.iter().map(Entity::position);
        if self.chosen(Choice::NewBelow) { positions.fold(0.0, f64::max) + 1.0 } else { positions.fold(1.0, f64::min) - 1.0 }
    }

    pub fn set_important(&mut self, id: &str, on: bool) {
        let Some(task) = self.task(id).filter(|t| t.is_important() != on) else { return };
        let mut new = fields([("is_important", on.into())]);
        if on && !task.is_done() && self.chosen(Choice::ImportantFirst) {
            new.insert("position".into(), (self.tasks().iter().map(Entity::position).fold(1.0, f64::min) - 1.0).into());
        }
        self.edit(Table::Tasks, id, &new);
    }

    pub fn in_my_day(&self, t: &TaskItem, today: Day) -> bool {
        in_my_day(t, today, self.chosen(Choice::DueInMyDay))
    }

    pub fn set_my_day(&mut self, id: &str, on: bool) {
        self.set_my_day_on(id, on, Day::today());
    }

    pub(crate) fn set_my_day_on(&mut self, id: &str, on: bool, today: Day) {
        let Some(task) = self.task(id) else { return };
        // A task that is there by itself can be sent away for this day.
        let away = || (self.chosen(Choice::DueInMyDay) && task.due() == Some(today)).then(|| away(today));
        let day = if on { Some(today.iso()) } else { away() };
        self.change(Table::Tasks, id, [("my_day", optional(day))]);
    }

    // Categories

    /// All categories that tasks have, by name
    pub fn categories(&self) -> Vec<String> {
        let mut all: Vec<String> = self.tasks().iter().flat_map(|t| t.categories()).collect();
        all.sort_by_cached_key(|c| (c.to_lowercase(), c.clone()));
        all.dedup();
        all
    }

    pub fn set_categories(&mut self, id: &str, categories: &[String]) {
        let Some(task) = self.task(id) else { return };
        let mut new: Vec<String> = Vec::new();
        for c in categories.iter().map(|c| c.trim()).filter(|c| !c.is_empty()) {
            if !new.iter().any(|x| x == c) {
                new.push(c.into());
            }
        }
        if new != task.categories() {
            self.change(Table::Tasks, id, [("categories", new.into())]);
        }
    }
}

fn away(day: Day) -> String {
    format!("-{}", day.iso())
}

pub(crate) fn in_my_day(t: &TaskItem, today: Day, due: bool) -> bool {
    t.my_day() == Some(today) || due && t.due() == Some(today) && t.0.text("my_day") != away(today)
}

impl TaskItem {
    pub fn categories(&self) -> Vec<String> {
        self.0.get("categories").and_then(Value::as_array).into_iter().flatten().filter_map(|c| c.as_str().map(Into::into)).collect()
    }
}

/// The color of a category, from 0 to 7, the same on all devices
pub fn category_tone(name: &str) -> usize {
    usize::from_str_radix(&named(&format!("category/{name}"))[..2], 16).unwrap_or(0) % 8
}
