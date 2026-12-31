//! What others do in the shared lists: a device finds it in the rows that a sync brings, and shows it as a notification. The rules are
//! in server/tools/asterleo.py, see happened() and worth_telling().

use crate::rows::RowExt;
use crate::store::Table;
use crate::{Database, Moment, Row};
use serde_json::Value;
use std::collections::HashMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Deed {
    Assigned,
    Completed,
    Added,
}

/// Something that another member has done in a shared list
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Activity {
    pub deed: Deed,
    /// The name of the member; empty if nobody knows them any more
    pub who: String,
    pub list: String,
    pub task: String,
    pub title: String,
    pub at: Moment,
}

/// The tasks of the shared lists as they were before a sync: what of them makes news. Only lists that have been read to the end are here,
/// so that joining a list is not a hundred news.
#[derive(Clone, Debug, Default)]
pub struct Known(HashMap<String, HashMap<String, (bool, Option<String>)>>);

fn member<'a>(row: &'a Row, field: &str) -> Option<&'a str> {
    row.get(field).and_then(Value::as_str)
}

/// `old` is None if there was no such task: whether it was done, and to whom it was assigned.
pub(crate) fn happened<'a>(old: Option<(bool, Option<&str>)>, new: &'a Row, me: &str, since: Moment) -> Option<(Deed, &'a str, Moment)> {
    if new.is_deleted() {
        return None;
    }
    let by = |field: &str, at: Moment| member(new, field).filter(|who| *who != me && !who.is_empty() && at > since);
    let (done, mine, made) = (new.flag("is_completed"), member(new, "assigned_to") == Some(me), old.is_none() && member(new, "from").is_none());
    let (assigned, completed, created) = (new.stamp("assigned_to"), new.stamp("is_completed"), new.stamp("created_at"));
    if mine && !done && (made || old.is_some_and(|o| o.1 != Some(me))) && let Some(who) = by("assigned_by", assigned) {
        return Some((Deed::Assigned, who, assigned));
    }
    if done && !old.is_some_and(|o| o.0) && let Some(who) = by("completed_by", completed) {
        return Some((Deed::Completed, who, completed));
    }
    by("created_by", created).filter(|_| made && !done).map(|who| (Deed::Added, who, created))
}

pub(crate) fn worth_telling(row: &Row, me: &str, told: Moment) -> bool {
    if row.is_deleted() {
        return false;
    }
    let (made, mine) = (member(row, "from").is_none(), |field: &str| member(row, field) == Some(me));
    made && mine("created_by") && row.stamp("created_at") > told
        || row.flag("is_completed") && mine("completed_by") && row.stamp("is_completed") > told
        || made && mine("assigned_by") && member(row, "assigned_to").is_some_and(|m| m != me) && row.stamp("assigned_to") > told
}

impl Database {
    pub fn known(&self) -> Known {
        let of = |row: &Row| (row.id().to_string(), (row.flag("is_completed"), member(row, "assigned_to").map(Into::into)));
        Known(self.shared.iter().filter(|(_, s)| s.store.is_ready()).map(|(list, s)| (list.clone(), s.store.all_live(Table::Tasks).map(of).collect())).collect())
    }

    /// What has happened after `since`, compared with what was known before: the oldest first
    pub fn activity(&self, before: &Known, since: Moment) -> Vec<Activity> {
        self.find_activity(since, |list| before.0.get(list))
    }

    /// The latest that is there, for a phone that has been woken up and finds nothing new: another part of the app was faster.
    pub fn latest_activity(&self, since: Moment) -> Option<Activity> {
        let nothing = HashMap::new();
        self.find_activity(since, |_| Some(&nothing)).pop()
    }

    fn find_activity<'a>(&self, since: Moment, before: impl Fn(&str) -> Option<&'a HashMap<String, (bool, Option<String>)>>) -> Vec<Activity> {
        let mut found = Vec::new();
        for (list, s) in &self.shared {
            let Some(before) = before(list) else { continue };
            let (me, people) = (self.member(list), self.people(list));
            for row in s.store.all_live(Table::Tasks) {
                let old = before.get(row.id()).map(|(done, who)| (*done, who.as_deref()));
                if let Some((deed, who, at)) = happened(old, row, &me, since) {
                    let who = people.iter().find(|p| p.0 == who).map_or(String::new(), |p| p.1.clone());
                    found.push(Activity { deed, who, list: list.clone(), task: row.id().into(), title: row.text("title").into(), at });
                }
            }
        }
        found.sort_by(|a, b| a.at.cmp(&b.at).then_with(|| a.task.cmp(&b.task)));
        found
    }

    /// Whether the phones of the other members should hear of the rows that go to this list.
    pub(crate) fn is_worth_telling(&self, list: &str, sent: &[(Table, Row)]) -> bool {
        let (me, told) = (self.member(list), self.told(list));
        sent.iter().any(|(t, row)| *t == Table::Tasks && worth_telling(row, &me, told))
    }

    fn told(&self, list: &str) -> Moment {
        self.settings.get("told").and_then(Value::as_object).and_then(|t| t.int(list)).unwrap_or(0)
    }

    pub(crate) fn set_told(&mut self, list: &str, at: Moment) {
        let mut all = self.settings.get("told").and_then(Value::as_object).cloned().unwrap_or_default();
        all.insert(list.into(), at.into());
        self.set("told", all);
    }
}
