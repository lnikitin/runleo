//! Two versions of a row become one: every field has its own time of the last change, a stamp, and the later value wins; a
//! note is joined line by line. server/tools/asterleo.py describes the fields of a row.

use crate::{join_text, merge_text, sha256, url_safe};
use serde_json::{Map, Value, json};
use std::collections::{BTreeMap, BTreeSet, HashSet};

/// A row keeps every field it came with, so that fields added by a newer version survive an edit on this device.
pub type Row = Map<String, Value>;
pub(crate) type Stamps = BTreeMap<String, i64>;

/// They stay on this device.
const LOCAL: [&str; 2] = ["rev", "base"];
const SERVICE: [&str; 6] = ["rev", "base", "id", "updated_at", "stamps", "was"];
/// Moving a task in its list does not bring it back after it was deleted on another device.
const SILENT: [&str; 3] = ["deleted", "position", "created_at"];
/// Deleted means deleted: nothing of this is kept.
const TEXTS: [&str; 6] = ["title", "name", "note", "was", "secret", "private"];
const MAX_NOTE: usize = 100_000;
const MAX_WAS: usize = 100;

/// Whether a whole number arrives as 1 or 1.0 depends on who wrote it, and it means the same.
pub fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => x == y || x.as_f64() == y.as_f64(),
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(x, y)| same(x, y)),
        (Value::Object(x), Value::Object(y)) => same_rows(x, y),
        _ => a == b,
    }
}

pub fn same_rows(a: &Row, b: &Row) -> bool {
    a.len() == b.len() && a.iter().all(|(k, v)| b.get(k).is_some_and(|w| same(v, w)))
}

/// At most so many characters, as every device counts them.
pub(crate) fn short(text: &str, limit: usize) -> String {
    text.char_indices().nth(limit).map_or(text, |(end, _)| &text[..end]).into()
}

pub(crate) fn short_note(text: &str) -> String {
    short(text, MAX_NOTE)
}

struct Note {
    text: String,
    at: i64,
    was: Vec<String>,
}

fn version(note: &str, at: i64) -> String {
    url_safe(&sha256(format!("{at}/{note}"))[..6])
}

/// The latest marks, each once.
fn newest(marks: Vec<String>) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut out: Vec<String> = marks.into_iter().rev().filter(|m| seen.insert(m.clone())).take(MAX_WAS).collect();
    out.reverse();
    out
}

pub(crate) fn pack(id: &str, values: Row, stamps: &Stamps, was: &[String]) -> Row {
    let (mut row, updated) = (values, stamps.values().copied().max().unwrap_or(0));
    let older: Row = stamps.iter().filter(|(_, at)| **at != updated).map(|(f, at)| (f.clone(), json!(at))).collect();
    row.insert("id".into(), id.into());
    row.insert("updated_at".into(), updated.into());
    if !older.is_empty() {
        row.insert("stamps".into(), older.into());
    }
    if !was.is_empty() {
        row.insert("was".into(), was.into());
    }
    row
}

pub(crate) trait RowExt {
    fn id(&self) -> &str;
    fn text(&self, field: &str) -> &str;
    fn int(&self, field: &str) -> Option<i64>;
    fn flag(&self, field: &str) -> bool;
    fn updated(&self) -> i64;
    fn rev(&self) -> i64;
    fn is_deleted(&self) -> bool;
    fn stamp(&self, field: &str) -> i64;
    fn was(&self) -> Vec<String>;
    fn version(&self) -> String;
    fn wire(&self) -> Row;
    fn note_base(&self) -> Value;
    fn fields(&self) -> Row;
    fn stamps(&self) -> Stamps;
    fn with(&self, field: &str, value: Value, at: i64) -> Row;
    fn edited(&self, id: &str, new: &Row, at: i64) -> Row;
}

pub(crate) fn number(v: &Value) -> Option<i64> {
    v.as_i64().or_else(|| v.as_f64().filter(|d| d.abs() < 9e18).map(|d| d as i64))
}

impl RowExt for Row {
    fn id(&self) -> &str {
        self.text("id")
    }
    fn text(&self, field: &str) -> &str {
        self.get(field).and_then(Value::as_str).unwrap_or("")
    }
    fn int(&self, field: &str) -> Option<i64> {
        self.get(field).and_then(number)
    }
    fn flag(&self, field: &str) -> bool {
        self.get(field) == Some(&Value::Bool(true))
    }
    fn updated(&self) -> i64 {
        self.int("updated_at").unwrap_or(0)
    }
    fn rev(&self) -> i64 {
        self.int("rev").unwrap_or(0)
    }
    fn is_deleted(&self) -> bool {
        self.flag("deleted")
    }
    fn stamp(&self, field: &str) -> i64 {
        self.get("stamps").and_then(|s| s.get(field)).and_then(number).unwrap_or_else(|| self.updated())
    }
    fn was(&self) -> Vec<String> {
        self.get("was").and_then(Value::as_array).into_iter().flatten().filter_map(|m| m.as_str().map(Into::into)).collect()
    }
    /// The mark of the note in this row. Two edits never have the same one, even if the text is the same.
    fn version(&self) -> String {
        version(self.text("note"), self.stamp("note"))
    }
    /// The row as the others get it.
    fn wire(&self) -> Row {
        let gone = self.is_deleted();
        self.iter().filter(|(f, _)| !LOCAL.contains(&f.as_str()) && !(gone && (TEXTS.contains(&f.as_str()) || f.starts_with(crate::files::FILE)))).map(|(f, v)| (f.clone(), v.clone())).collect()
    }
    /// What an edit of this note starts from.
    fn note_base(&self) -> Value {
        json!({"note": self.text("note"), "at": self.stamp("note")})
    }
    fn fields(&self) -> Row {
        self.iter().filter(|(f, _)| !SERVICE.contains(&f.as_str())).map(|(f, v)| (f.clone(), v.clone())).collect()
    }
    fn stamps(&self) -> Stamps {
        self.keys().filter(|f| !SERVICE.contains(&f.as_str())).map(|f| (f.clone(), self.stamp(f))).collect()
    }
    fn with(&self, field: &str, value: Value, at: i64) -> Row {
        let (mut fields, mut stamps) = (self.fields(), self.stamps());
        fields.insert(field.into(), value);
        stamps.insert(field.into(), at);
        let mut row = pack(self.id(), fields, &stamps, &self.was());
        keep(self, &mut row);
        row
    }
    /// The row after an edit made at `at`, which is later than all its stamps. `new` may be a copy of a whole row.
    fn edited(&self, id: &str, new: &Row, at: i64) -> Row {
        let fresh = new.fields();
        let changed = fresh.contains_key("note") && self.contains_key("note");
        let (mut fields, mut stamps, mut was) = (self.fields(), self.stamps(), self.was());
        stamps.extend(fresh.keys().map(|f| (f.clone(), at)));
        fields.extend(fresh);
        if changed {
            was.push(self.version());
            was = newest(was);
        }
        let mut row = pack(id, fields, &stamps, &was);
        if changed {
            row.insert("base".into(), self.note_base());
        }
        keep(self, &mut row);
        row
    }
}

/// What only this device knows about the row stays with it.
fn keep(old: &Row, new: &mut Row) {
    for f in LOCAL {
        if let Some(v) = old.get(f) {
            new.insert(f.into(), v.clone());
        }
    }
}

fn note_of(row: &Row) -> Option<Note> {
    Some(Note { text: row.get("note")?.as_str()?.into(), at: row.stamp("note"), was: row.was() })
}

/// For `linear` and `copied` see merge.
fn merge_notes(local: &Row, remote: &Row, linear: bool, copied: bool) -> Option<Note> {
    let Some(ours) = note_of(local) else { return note_of(remote) };
    let Some(theirs) = note_of(remote) else { return Some(ours) };
    let ours_is_later = ours.at > theirs.at;
    if ours.text == theirs.text {
        return Some(if ours_is_later { ours } else { theirs });
    }
    if ours.was.contains(&remote.version()) {
        return Some(ours);
    }
    if theirs.was.contains(&local.version()) {
        return Some(theirs);
    }
    let base = local.get("base").and_then(Value::as_object).map(|b| (b.text("note").to_string(), b.int("at").unwrap_or(0)));
    let known = base.filter(|(start, at)| linear || theirs.was.contains(&version(start, *at)) || copied && *at < theirs.at);
    let text = match known {
        Some((start, _)) => merge_text(&start, &theirs.text, &ours.text),
        None if linear => return Some(theirs), // it has not been edited here
        None if copied => return Some(if ours_is_later { ours } else { theirs }),
        None => join_text(&theirs.text, &ours.text),
    };
    let text = short_note(&text);
    let mut at = ours.at.max(theirs.at);
    if text != ours.text && text != theirs.text || text == ours.text && at == theirs.at {
        at += 1; // a new text is a new version
    }
    if text == theirs.text && at == theirs.at {
        return Some(theirs);
    }
    Some(Note { text, at, was: newest([theirs.was, ours.was, vec![remote.version(), local.version()]].concat()) })
}

/// Adds unsent local edits to the version of the server.
/// - `linear`: the version of the server comes after the one that this device started from
/// - `copied`: the server was restored from a copy, and the row has not changed there since then. The device has seen a
///   later version of it or an earlier one. If neither is true, nobody knows what the two have in common.
pub fn merge(local: &Row, remote: &Row, linear: bool, copied: bool) -> Row {
    let (mut values, mut stamps) = (Row::new(), Stamps::new());
    let names: BTreeSet<&String> = local.keys().chain(remote.keys()).filter(|f| !SERVICE.contains(&f.as_str()) && *f != "note").collect();
    for f in names {
        let ours = local.contains_key(f) && (!remote.contains_key(f) || local.stamp(f) > remote.stamp(f));
        let source = if ours { local } else { remote };
        values.insert(f.clone(), source[f].clone());
        stamps.insert(f.clone(), source.stamp(f));
    }
    let note = merge_notes(local, remote, linear, copied);
    if let Some(note) = &note {
        values.insert("note".into(), note.text.as_str().into());
        stamps.insert("note".into(), note.at);
    }
    let last = stamps.iter().filter(|(f, _)| !SILENT.contains(&f.as_str())).map(|(_, at)| *at).max().unwrap_or(0);
    let deleted = stamps.get("deleted").copied().unwrap_or(0);
    // An edit brings a task back, but a shared list that the user has left stays away until they join it again.
    if values.is_deleted() && (last > deleted && !values.contains_key("done") || values.flag("is_default")) {
        values.insert("deleted".into(), false.into());
        stamps.insert("deleted".into(), last.max(deleted));
    }
    let mut row = pack(remote.id(), values, &stamps, note.as_ref().map_or(&[], |n| &n.was));
    if let Some(rev) = remote.get("rev") {
        row.insert("rev".into(), rev.clone());
    }
    if note.is_some_and(|n| Some(n.text.as_str()) != remote.get("note").and_then(Value::as_str) || n.at != remote.stamp("note")) {
        row.insert("base".into(), remote.note_base());
    }
    row
}
