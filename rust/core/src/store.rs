//! The rows that are encrypted with one key, and what a device has to know about them for the sync.

use crate::keys::{hex, sha256};
use crate::rows::{self, RowExt, merge, same_rows};
use crate::{Keys, Moment, Row};
use serde_json::{Map, Value, json};
use std::collections::{HashMap, HashSet};

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug, PartialOrd, Ord)]
pub enum Table {
    Groups,
    Lists,
    Tasks,
    Steps,
    Views,
    /// Shared lists with their secrets
    Spaces,
    /// What the user alone decides about tasks in shared lists
    Own,
    /// Members of a shared list
    People,
}

impl Table {
    pub(crate) const COUNT: usize = 8;
    /// Those of an account and those of a shared list
    pub(crate) const ACCOUNT: [Table; 7] = [Table::Groups, Table::Lists, Table::Tasks, Table::Steps, Table::Views, Table::Spaces, Table::Own];
    pub(crate) const SHARED: [Table; 4] = [Table::Lists, Table::Tasks, Table::Steps, Table::People];
    const ALL: [Table; Table::COUNT] = [Table::Groups, Table::Lists, Table::Tasks, Table::Steps, Table::Views, Table::Spaces, Table::Own, Table::People];

    pub fn name(self) -> &'static str {
        ["groups", "lists", "tasks", "steps", "views", "spaces", "own", "people"][self as usize]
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
    /// The same for rows that only a newer app can read.
    pub newer: HashMap<String, i64>,
    pub digest: Option<String>,
    /// The last day on which the server speaks this protocol, or nothing
    pub ends: String,
}

/// The rows of the account or those of a shared list
#[derive(Clone)]
pub struct Store {
    pub(crate) tables: &'static [Table],
    pub(crate) rows: [HashMap<String, Row>; Table::COUNT],
    pub(crate) dirty: [HashSet<String>; Table::COUNT],
    /// How far this device has read the changes on the server.
    pub cursor: String,
    /// It reads from the beginning: first it finds out what the server has, then it sends only what the server lacks.
    pub(crate) reading: bool,
    /// Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or
    /// start.
    refused: HashMap<RowId, i64>,
    /// Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read.
    others: HashMap<String, i64>,
    /// Names of rows that a newer app has written, and which of the rows here they are. Nothing is sent over them: what is here is
    /// older, and nobody knows what would be lost.
    newer: HashMap<String, Option<RowId>>,
    /// There is something to save.
    pub(crate) touched: bool,
}

const KEEP_DELETED: i64 = 60 * 24 * 3_600_000;

impl Store {
    pub(crate) fn new(tables: &'static [Table]) -> Store {
        Store { tables, rows: Default::default(), dirty: Default::default(), cursor: String::new(), reading: true, refused: HashMap::new(), others: HashMap::new(), newer: HashMap::new(), touched: false }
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
    pub(crate) fn live(&self, t: Table, id: &str) -> Option<&Row> {
        self.row(t, id).filter(|r| !r.is_deleted())
    }
    pub(crate) fn all_live(&self, t: Table) -> impl Iterator<Item = &Row> {
        self.rows[t as usize].values().filter(|r| !r.is_deleted())
    }
    /// Another device has a newer app.
    pub(crate) fn is_behind(&self) -> bool {
        !self.newer.is_empty()
    }
    fn is_newer(&self, t: Table, id: &str) -> bool {
        !self.newer.is_empty() && self.newer.values().flatten().any(|(table, row)| *table == t && row == id)
    }
    /// Everything has been read at least once.
    pub(crate) fn is_ready(&self) -> bool {
        !self.cursor.is_empty() && !self.reading
    }

    /// Puts a row here as it is, to be sent.
    pub(crate) fn put(&mut self, t: Table, row: Row) {
        self.dirty[t as usize].insert(row.id().into());
        self.rows[t as usize].insert(row.id().into(), row);
        self.touched = true;
    }

    /// `now` by the clock of the server
    pub(crate) fn write(&mut self, t: Table, id: &str, fields: &Row, now: Moment) {
        let empty = Row::new();
        let old = self.rows[t as usize].get(id).unwrap_or(&empty);
        // A new edit is always later than the previous one, even if the device clock is behind.
        let row = old.edited(id, fields, now.max(old.updated() + 1));
        self.put(t, row);
    }

    // File

    /// `current`: written by a version that encrypts
    pub(crate) fn parse(o: &mut Row, tables: &'static [Table], current: bool) -> Option<Store> {
        let (Some(Value::Object(mut kept)), Some(Value::Object(marks))) = (o.remove("rows"), o.remove("dirty")) else { return None };
        let mut s = Store::new(tables);
        for t in tables {
            s.dirty[*t as usize] = marks.get(t.name()).and_then(Value::as_array).into_iter().flatten().filter_map(|x| x.as_str().map(Into::into)).collect();
            let Some(Value::Array(rows)) = kept.remove(t.name()) else { continue };
            for row in rows {
                let Value::Object(mut row) = row else { continue };
                if !current {
                    row.remove("base");
                }
                if row.get("id").is_some_and(Value::is_string) {
                    s.rows[*t as usize].insert(row.id().into(), row);
                }
            }
        }
        s.cursor = o.text("cursor").into();
        s.reading = s.cursor.is_empty() || o.flag("reading");
        s.others = o.get("others").and_then(Value::as_object).into_iter().flatten().filter_map(|(k, v)| Some((k.clone(), rows::number(v)?))).collect();
        let row_id = |v: &Value| Some((Table::parse(v[0].as_str()?)?, v[1].as_str()?.to_string()));
        s.newer = o.get("newer").and_then(Value::as_object).into_iter().flatten().map(|(k, v)| (k.clone(), row_id(v))).collect();
        if !current {
            s.start_over(); // The versions before the encryption counted the changes in another way.
            s.touched = false;
        }
        Some(s)
    }

    /// Writes itself as the first members of a JSON object. By hand, so that the rows are not copied
    pub(crate) fn save(&self, out: &mut Vec<u8>) {
        out.extend(b"\"rows\":{");
        for (n, t) in self.tables.iter().enumerate() {
            out.extend(format!("{}\"{}\":[", if n == 0 { "" } else { "," }, t.name()).bytes());
            for (i, row) in self.rows[*t as usize].values().enumerate() {
                if i > 0 {
                    out.push(b',');
                }
                serde_json::to_writer(&mut *out, row).unwrap();
            }
            out.push(b']');
        }
        let marks: Map<String, Value> = self.tables.iter().map(|t| (t.name().into(), self.dirty[*t as usize].iter().cloned().collect())).collect();
        let newer: Map<String, Value> = self.newer.iter().map(|(name, row)| (name.clone(), row.as_ref().map_or(Value::Null, |(t, id)| json!([t.name(), id])))).collect();
        out.extend(format!("}},\"dirty\":{},\"cursor\":{},\"reading\":{},\"others\":{},\"newer\":{},", Value::Object(marks), json!(self.cursor), self.reading, json!(self.others), Value::Object(newer)).bytes());
    }

    // Sync

    fn may_go(&self, t: Table, id: &str) -> Option<&Row> {
        let row = self.row(t, id)?;
        (self.refused.is_empty() || self.refused.get(&(t, id.to_string())) != Some(&row.updated())).then_some(row).filter(|_| !self.is_newer(t, id))
    }

    fn waiting(&self, held: impl Fn(Table, &str) -> bool) -> impl Iterator<Item = (Table, &Row)> {
        self.tables.iter().flat_map(|t| self.dirty[*t as usize].iter().map(|id| (*t, id))).filter(move |(t, id)| !held(*t, id)).filter_map(|(t, id)| Some((t, self.may_go(t, id)?)))
    }

    /// Whether there is something to send or to read. `held` are rows that have to wait.
    pub(crate) fn is_waiting(&self, held: impl Fn(Table, &str) -> bool) -> bool {
        self.cursor.is_empty() || self.waiting(held).next().is_some()
    }

    /// Rows to send. A list goes after its tasks: otherwise the other devices would think that they are to be kept.
    pub(crate) fn outgoing(&self, held: impl Fn(Table, &str) -> bool, limit: usize, size: i64) -> Vec<(Table, Row)> {
        if self.reading || self.cursor.is_empty() {
            return Vec::new();
        }
        let (last, first): (Vec<_>, Vec<_>) = self.waiting(held).partition(|(t, row)| *t == Table::Lists && row.is_deleted());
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
        self.reading = reply.more && (self.reading || reply.reset);
    }

    /// Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again.
    pub fn merge_all(&mut self, reply: &Reply, sent: &[(Table, Row)], keys: &Keys) {
        self.merge(reply, sent);
        if !self.others.is_empty() {
            for (t, row) in &reply.items {
                let name = keys.name(*t, row.id());
                self.others.remove(&name);
                self.newer.remove(&name);
            }
        }
        if reply.damaged.is_empty() && reply.newer.is_empty() {
            return;
        }
        let here: HashMap<String, RowId> = self.tables.iter().copied().flat_map(|t| self.rows[t as usize].keys().map(move |id| (keys.name(t, id), (t, id.clone())))).collect();
        for (name, rev) in &reply.newer {
            self.others.insert(name.clone(), *rev);
            self.newer.insert(name.clone(), here.get(name).cloned());
        }
        for (name, rev) in &reply.damaged {
            self.others.remove(name);
            self.newer.remove(name);
            if let Some((t, id)) = here.get(name) {
                self.rows[*t as usize].get_mut(id).unwrap().insert("rev".into(), (*rev).into());
                self.dirty[*t as usize].insert(id.clone());
            } else {
                self.others.insert(name.clone(), *rev);
            }
        }
    }

    /// Checksum of the names and revisions, the same as on the server when both have the same data.
    pub fn digest(&self, keys: &Keys) -> String {
        let one = |name: &str, rev: i64| u64::from_be_bytes(sha256(format!("{name}/{rev}"))[..8].try_into().unwrap());
        let others = self.others.iter().map(|(name, rev)| one(name, *rev));
        let rows = self.tables.iter().copied().flat_map(|t| self.rows[t as usize].iter().filter(|(_, r)| r.rev() > 0).map(move |(id, r)| (keys.name(t, id), r.rev())));
        let rows = rows.filter(|(name, _)| !self.newer.contains_key(name)).map(|(name, rev)| one(&name, rev));
        hex(&others.chain(rows).fold(0u64, u64::wrapping_add).to_be_bytes())
    }

    /// Compares every row with the server anew.
    pub fn start_over(&mut self) {
        for t in self.tables.iter().copied() {
            for (id, row) in &mut self.rows[t as usize] {
                self.dirty[t as usize].insert(id.clone());
                let rev = if row.rev() == 0 { 0 } else { -1 };
                row.insert("rev".into(), rev.into());
            }
        }
        self.others.clear();
        self.newer.clear();
        self.cursor.clear();
        self.reading = true;
        self.touched = true;
    }

    /// Old deletions do not have to take up space on every device.
    pub fn forget_deletions(&mut self, keys: &Keys, now: Moment) {
        let oldest = now - KEEP_DELETED;
        for t in self.tables.iter().copied() {
            let dirty = &self.dirty[t as usize];
            let old: Vec<String> = self.rows[t as usize].iter().filter(|(id, r)| r.is_deleted() && r.updated() < oldest && !dirty.contains(*id) && !self.is_newer(t, id)).map(|(id, _)| id.clone()).collect();
            for id in old {
                let row = self.rows[t as usize].remove(&id).unwrap();
                self.others.insert(keys.name(t, &id), row.rev());
                self.touched = true;
            }
        }
    }
}
