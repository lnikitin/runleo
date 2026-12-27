//! Sync: keep the encrypted rows of a store, that is of a user or of a shared list, and hand out what has changed.
//!
//! The server cannot read the rows and knows nothing about lists or tasks: it has names and data that only devices with the
//! key can open. Joining the changes of two devices is therefore up to the devices, see server/tools/asterleo.py. The server only
//! makes sure that nobody overwrites a version that they have not seen.
//!
//! A device keeps a cursor, "how far it has read", and sends it with the rows that it has changed:
//!     {"protocol": 3, "key": check, "cursor": "", "items": [{"id", "rev", "data"}, …], "check": false}
//! `rev` is the revision of the row that the change is based on, 0 for a new row. An entry that needs files names them in `files`,
//! see `files`.
//! The answer:
//!     cursor    where to read from next time
//!     more      there is more to read, ask again at once
//!     reset     the server does not know this cursor (it was restored from a copy) and has not accepted anything: the answer
//!               starts from the beginning, and the device compares all its rows
//!     accepted  {id: revision} of the rows that are stored now
//!     items     rows changed by others, and the current version of every row that was sent on top of an older one: the device
//!               adds its change to that version and sends it again
//!     rejected  {id: reason} of rows that are too large or do not fit any more
//!     copy      the last revision that is certainly from the common history of the server and the device, although the server
//!               does not know the cursor: after a restore the last one that comes from the copy, otherwise 0
//!     now       the server clock, for the stamps of a device whose own clock is wrong
//!     digest    checksum of the names and revisions, if `check` was set
//!     ends      the last day of this protocol, 2030-12-31, if it is known. The app says so in time
//! A request in a protocol that the server does not speak is refused with status 426 and `protocols`, the ones it does speak. A
//! device that knows several takes the highest of them: so a new app gets along with an old server, and the other way round as long
//! as the server still speaks the old protocol.
//!
//! The first byte of the data says how it is sealed. An app that finds another one than it knows leaves such a row alone, whatever it
//! has itself: it comes from a newer app.
//! Any request may be repeated. If only the answer was lost, the device gets its own row back as a newer version, and nothing
//! is left to do.

use crate::db::{self, Result};
use crate::{files, sha256};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

/// The versions of the protocol that this server speaks
pub const PROTOCOLS: [i64; 1] = [3];

#[derive(Clone, Debug)]
pub struct Limits {
    /// Length of one row; a note of 100 000 characters fits in any language
    pub data: usize,
    /// Rows of one store, together with the marks of deleted ones
    pub items: i64,
    pub bytes: i64,
    /// Rows and length of one answer
    pub page: usize,
    pub page_bytes: usize,
}

impl Default for Limits {
    fn default() -> Self {
        Limits { data: 700_000, items: 100_000, bytes: 100_000_000, page: 1000, page_bytes: 4_000_000 }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
pub struct Item {
    pub id: String,
    pub rev: i64,
    pub data: String,
    /// The files that the entry needs. Only the device that sends it says so; nobody else is told.
    #[serde(default, skip_serializing)]
    pub files: Vec<String>,
}

#[derive(Deserialize)]
pub struct Request {
    pub protocol: i64,
    #[serde(default)]
    pub key: String,
    #[serde(default)]
    pub cursor: String,
    #[serde(default)]
    pub items: Vec<Item>,
    #[serde(default)]
    pub check: bool,
}

#[derive(Serialize, Debug)]
pub struct Reply {
    pub cursor: String,
    pub more: bool,
    pub reset: bool,
    pub now: i64,
    pub copy: i64,
    pub accepted: BTreeMap<String, i64>,
    pub rejected: BTreeMap<String, &'static str>,
    pub items: Vec<Item>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub digest: Option<String>,
    /// The last day of the version of the protocol that the device speaks
    #[serde(skip_serializing_if = "Option::is_none")]
    pub ends: Option<String>,
    /// The new revision if the other devices have something to fetch
    #[serde(skip)]
    pub news: Option<i64>,
    /// Entries with files that this database does not know
    #[serde(skip)]
    pub unknown: Vec<(String, String)>,
}

pub enum Outcome {
    Done(Box<Reply>),
    /// The rows are encrypted with another key.
    WrongKey,
    /// The cursor is not from this history: what has to be noted then needs a transaction that may write.
    NeedsWriting,
}

// ---------- Key ----------

/// Returns the mark of the key in use and, if the other devices have to know, the new revision. The first device sets it.
///
/// With `replaces` the user starts over because the key is lost: all rows are deleted, nobody can read them any more.
pub fn key(t: &Connection, store: i64, check: Option<&str>, replaces: Option<&str>) -> Result<(Option<String>, Option<i64>)> {
    let now: Option<String> = t.query_row("SELECT key_check FROM stores WHERE id = ?", [store], |r| r.get(0))?;
    match check {
        Some(check) if now.is_none() || now.as_deref() == replaces && replaces != Some(check) => {
            t.execute("DELETE FROM items WHERE store = ?", [store])?;
            files::need_nothing(t, store)?;
            t.execute("UPDATE stores SET key_check = ?, row_count = 0, byte_count = 0 WHERE id = ?", params![check, store])?;
            let rev = db::next_rev(t, store)?;
            db::mark(t, store)?;
            Ok((Some(check.into()), now.map(|_| rev)))
        }
        _ => Ok((now, None)),
    }
}

// ---------- History ----------

/// Revision up to which the device has read, or None if the cursor is not from this history. The second value is true
/// if the device has just been away for so long that its place in the history is gone.
fn position(t: &Connection, store: i64, cursor: &str) -> Result<(Option<i64>, bool)> {
    if cursor.is_empty() {
        return Ok((Some(0), false));
    }
    let number = |x: &str| if x.bytes().all(|b| b.is_ascii_digit()) { x.parse::<i64>().ok() } else { None };
    let parts: Vec<&str> = cursor.split('.').collect();
    let [read_to, head, tag] = parts[..] else { return Ok((None, false)) };
    let (Some(read_to), Some(head)) = (number(read_to), number(head)) else { return Ok((None, false)) };
    if t.prepare_cached("SELECT 1 FROM heads WHERE store = ? AND rev = ? AND tag = ?")?.exists(params![store, head, tag])? {
        return Ok((Some(read_to), false));
    }
    let first: Option<i64> = t.query_row("SELECT min(rev) FROM heads WHERE store = ?", [store], |r| r.get(0))?;
    Ok((None, first.is_some_and(|f| head < f)))
}

/// The apps compute the same sum over their rows and compare.
fn digest(t: &Connection, store: i64) -> Result<String> {
    let mut total = 0u64;
    let mut q = t.prepare_cached("SELECT id, rev FROM items WHERE store = ?")?;
    let mut rows = q.query([store])?;
    while let Some(r) = rows.next()? {
        let sum = sha256(&format!("{}/{}", r.get_ref(0)?.as_str()?, r.get::<_, i64>(1)?));
        total = total.wrapping_add(u64::from_be_bytes(sum[..8].try_into().unwrap()));
    }
    Ok(format!("{total:016x}"))
}

// ---------- Sync ----------

/// Call with `writing` = false in a transaction that only reads: it is enough for most requests without rows. `user` is who sends
/// the rows.
pub fn sync(t: &Connection, store: i64, user: i64, r: &Request, limits: &Limits, now: i64, writing: bool) -> Result<Outcome> {
    let (key, before, mut count, mut size): (Option<String>, i64, i64, i64) = t
        .prepare_cached("SELECT key_check, rev, row_count, byte_count FROM stores WHERE id = ?")?
        .query_row([store], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?;
    if key.as_deref() != Some(&r.key) {
        return Ok(Outcome::WrongKey);
    }
    let (since, away) = position(t, store, &r.cursor)?;
    let reset = since.is_none();
    if !writing && (reset || !r.items.is_empty()) {
        return Ok(Outcome::NeedsWriting);
    }
    if reset && !away {
        // Restored by other means than our own copies: nobody knows which rows are old.
        t.execute("UPDATE stores SET copy = 0 WHERE id = ? AND copy IS NULL", [store])?;
    }

    let (mut accepted, mut rejected, mut outdated, mut head) = (BTreeMap::new(), BTreeMap::new(), BTreeMap::<String, Item>::new(), before);
    let mut unknown = Vec::new();
    for x in if reset { &[][..] } else { &r.items } {
        let old = t
            .prepare_cached("SELECT rev, data FROM items WHERE store = ? AND id = ?")?
            .query_row(params![store, x.id], |r| Ok(Item { id: x.id.clone(), rev: r.get(0)?, data: r.get(1)?, files: Vec::new() }))
            .optional()?;
        let length = match old {
            Some(old) if old.data == x.data => {
                accepted.insert(old.id, old.rev); // the same request again
                continue;
            }
            Some(old) if old.rev != x.rev => {
                outdated.insert(old.id.clone(), old);
                continue;
            }
            Some(old) => Some(old.data.len()),
            None => None,
        };
        let growth = x.data.len() as i64 - length.unwrap_or(0) as i64;
        if x.data.len() > limits.data {
            rejected.insert(x.id.clone(), "too large");
        } else if growth > 0 && (size + growth > limits.bytes || length.is_none() && count >= limits.items) {
            rejected.insert(x.id.clone(), "limit");
        } else {
            head += 1;
            t.prepare_cached("INSERT INTO items (store, id, rev, data) VALUES (?, ?, ?, ?) ON CONFLICT(store, id) DO UPDATE SET rev = excluded.rev, data = excluded.data")?
                .execute(params![store, x.id, head, x.data])?;
            unknown.extend(files::need(t, store, user, &x.id, &x.files, now)?.into_iter().map(|f| (x.id.clone(), f)));
            accepted.insert(x.id.clone(), head);
            count += i64::from(length.is_none());
            size += growth;
        }
    }
    let news = (head > before).then_some(head);
    if news.is_some() {
        t.prepare_cached("UPDATE stores SET rev = ?, row_count = ?, byte_count = ? WHERE id = ?")?.execute(params![head, count, size, store])?;
        db::mark(t, store)?;
    }

    let (mut found, mut size, mut more) = (Vec::<Item>::new(), 0, false);
    {
        let mut q = t.prepare_cached("SELECT id, rev, data FROM items WHERE store = ? AND rev > ? ORDER BY rev")?;
        let mut rows = q.query(params![store, since.unwrap_or(0)])?;
        while let Some(r) = rows.next()? {
            if accepted.contains_key(r.get_ref(0)?.as_str()?) {
                continue;
            }
            if found.len() >= limits.page || size > limits.page_bytes {
                more = true;
                break;
            }
            let row = Item { id: r.get(0)?, rev: r.get(1)?, data: r.get(2)?, files: Vec::new() };
            size += row.data.len();
            found.push(row);
        }
    }
    let end = if more { found.last().map_or(head, |x| x.rev) } else { head };
    for x in &found {
        outdated.remove(&x.id);
    }
    found.extend(outdated.into_values());
    let (mark, tag): (i64, String) =
        t.prepare_cached("SELECT rev, tag FROM heads WHERE store = ? ORDER BY rev DESC LIMIT 1")?.query_row([store], |r| Ok((r.get(0)?, r.get(1)?)))?;
    let copy: Option<i64> = t.prepare_cached("SELECT copy FROM stores WHERE id = ?")?.query_row([store], |r| r.get(0))?;
    Ok(Outcome::Done(Box::new(Reply {
        cursor: format!("{end}.{mark}.{tag}"),
        more,
        reset,
        now,
        copy: if away { head } else { copy.unwrap_or(0) },
        accepted,
        rejected,
        items: found,
        digest: r.check.then(|| digest(t, store)).transpose()?,
        ends: None,
        news,
        unknown,
    })))
}
