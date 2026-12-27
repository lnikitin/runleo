//! Shared lists. Each one is a store of its own with a key of its own, and every member syncs it like the rows of the account.
//!
//! The server knows which accounts are the members of a shared list, and nothing else about it: neither its name nor theirs.
//! The members are the ones who have the key. They get it from the link that the owner gives them, in a part of the address
//! that browsers do not send. From the key follows a word, and whoever says it, without knowing anybody here, may read as long
//! as the link is on, and with an account may join.
//!
//! When the owner removes somebody, the list gets a new key in the same moment. The owner seals it for each of the others, and
//! all rows are sent anew. Nobody but the member can open such an envelope, see `seal_key` in server/tools/asterleo.py.
//!
//! A device that is told "gone" removes the list. "Not found" is something else: the server may have been restored from a copy
//! that does not know the list or the member yet. Then the owner makes it again, and the members join again.

use crate::db::{self, Result};
use crate::sync::{self, Item, Limits, Outcome, Request};
use crate::{files, hex, now_ms, same, sha256};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};

/// Members of one list
const MEMBERS: i64 = 50;
/// Shared lists of one user
const SPACES: i64 = 200;

#[derive(Debug, PartialEq)]
pub enum No {
    /// Nobody has heard of the list or of the user in it.
    Unknown,
    /// The owner has stopped sharing the list, or has removed the user.
    Gone,
    /// The link is off, or only the owner may do this.
    Forbidden,
    /// Another key or another list has this place.
    Taken,
    Full,
    Database(rusqlite::Error),
}

impl From<rusqlite::Error> for No {
    fn from(e: rusqlite::Error) -> Self {
        No::Database(e)
    }
}

pub type Answer<T> = std::result::Result<T, No>;

struct Space {
    store: i64,
    epoch: i64,
    invite: String,
    open: bool,
    closed: bool,
}

fn find(t: &Connection, name: &str) -> Result<Option<Space>> {
    t.prepare_cached("SELECT store, epoch, invite, open, closed IS NOT NULL FROM spaces WHERE name = ?")?
        .query_row([name], |r| Ok(Space { store: r.get(0)?, epoch: r.get(1)?, invite: r.get(2)?, open: r.get(3)?, closed: r.get(4)? }))
        .optional()
}

struct Member {
    member: String,
    owner: bool,
    gone: bool,
}

fn member(t: &Connection, store: i64, user: i64) -> Result<Option<Member>> {
    t.prepare_cached("SELECT member, owner, gone IS NOT NULL FROM members WHERE store = ? AND user_id = ?")?
        .query_row([store, user], |r| Ok(Member { member: r.get(0)?, owner: r.get(1)?, gone: r.get(2)? }))
        .optional()
}

fn enter(t: &Connection, user: i64, name: &str) -> Answer<(Space, Member)> {
    let space = find(t, name)?.ok_or(No::Unknown)?;
    let member = member(t, space.store, user)?.ok_or(No::Unknown)?;
    if space.closed || member.gone { Err(No::Gone) } else { Ok((space, member)) }
}

fn owned(t: &Connection, user: i64, name: &str) -> Answer<Space> {
    let (space, member) = enter(t, user, name)?;
    if member.owner { Ok(space) } else { Err(No::Forbidden) }
}

/// The store for a member of the list.
pub fn store(t: &Connection, user: i64, name: &str) -> Answer<i64> {
    Ok(enter(t, user, name)?.0.store)
}

/// The store for somebody who only has the link.
pub fn visit(t: &Connection, name: &str, word: &str) -> Answer<i64> {
    let space = find(t, name)?.ok_or(No::Unknown)?;
    if space.closed {
        return Err(No::Gone);
    }
    if space.open && same(hex(&sha256(word)).as_bytes(), space.invite.as_bytes()) { Ok(space.store) } else { Err(No::Forbidden) }
}

/// The users whose devices want to hear of a change.
pub fn users(t: &Connection, store: i64) -> Result<Vec<i64>> {
    t.prepare_cached("SELECT user_id FROM members WHERE store = ? AND gone IS NULL")?.query_map([store], |r| r.get(0))?.collect()
}

/// The shared lists of a user with their last changes.
pub fn revs(t: &Connection, user: i64) -> Result<HashMap<String, i64>> {
    t.prepare_cached("SELECT s.name, x.rev FROM members m JOIN spaces s ON s.store = m.store JOIN stores x ON x.id = s.store WHERE m.user_id = ? AND m.gone IS NULL AND s.closed IS NULL")?
        .query_map([user], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect()
}

#[derive(Serialize, Debug)]
pub struct Info {
    pub key: String,
    pub epoch: i64,
    pub open: bool,
    /// The names of the asking member and of the owner
    pub member: String,
    pub owner: String,
    pub members: Vec<String>,
    /// The present key for the asking member, if it has been changed since they joined
    pub envelope: Option<String>,
    pub sealer: Option<String>,
}

pub fn info(t: &Connection, user: i64, name: &str) -> Answer<Info> {
    let (space, me) = enter(t, user, name)?;
    let mut q = t.prepare_cached("SELECT member, owner FROM members WHERE store = ? AND gone IS NULL ORDER BY owner DESC, joined_at, rowid")?;
    let all: Vec<(String, bool)> = q.query_map([space.store], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<Result<_>>()?;
    let (envelope, sealer) = t.query_row("SELECT envelope, sealer FROM members WHERE store = ? AND user_id = ?", [space.store, user], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(Info {
        key: t.query_row("SELECT key_check FROM stores WHERE id = ?", [space.store], |r| r.get(0))?,
        epoch: space.epoch,
        open: space.open,
        member: me.member,
        owner: all.iter().find(|m| m.1).map_or(String::new(), |m| m.0.clone()),
        members: all.into_iter().map(|m| m.0).collect(),
        envelope,
        sealer,
    })
}

/// What a device says about the key of a list
pub struct Key<'a> {
    pub check: &'a str,
    pub epoch: i64,
    /// The word of the link. Only its hash is kept: with a copy of the database nobody can join.
    pub word: &'a str,
}

/// The rows that come together with a request, so that nobody ever sees the list without them: who the members are, with the
/// keys that new secrets are sealed for, and the list itself.
#[derive(Clone)]
pub struct First {
    pub rows: Vec<Item>,
    pub limits: Limits,
}

impl First {
    fn put(self, t: &Connection, store: i64, user: i64) -> Answer<()> {
        let key = t.query_row("SELECT key_check FROM stores WHERE id = ?", [store], |r| r.get(0))?;
        let request = Request { protocol: 3, key, cursor: String::new(), items: self.rows, check: false };
        match sync::sync(t, store, user, &request, &Limits { page: 0, ..self.limits }, now_ms(), true)? {
            Outcome::Done(reply) if reply.rejected.is_empty() => Ok(()),
            _ => Err(No::Full),
        }
    }
}

/// Starts to share a list. The same request may come twice. A list that is not shared any more can be shared again by its owner.
/// This and the two requests below return the store and the users who have to know.
pub fn create(t: &Connection, user: i64, name: &str, key: &Key, me: &str, first: First) -> Answer<(i64, Vec<i64>)> {
    let store = match find(t, name)? {
        Some(space) => {
            let mine = member(t, space.store, user)?.is_some_and(|m| m.owner);
            let (same_key, used): (bool, bool) = t.query_row(
                "SELECT key_check IS ?, rev > (SELECT first FROM spaces WHERE store = id) OR (SELECT count(*) FROM members WHERE store = id AND gone IS NULL) > 1 FROM stores WHERE id = ?",
                params![key.check, space.store],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )?;
            if mine && same_key {
                return Ok((space.store, Vec::new()));
            }
            // If only the answer to an earlier request was lost, the device does not know that list, and nobody has used it.
            if !mine || !space.closed && used {
                return Err(No::Taken);
            }
            empty(t, space.store, Some(key.check))?;
            t.execute("UPDATE spaces SET epoch = ?, invite = ?, open = 1, closed = NULL WHERE store = ?", params![key.epoch, hex(&sha256(key.word)), space.store])?;
            space.store
        }
        None => {
            room(t, user)?;
            let store = t.query_row("INSERT INTO stores (key_check) VALUES (?) RETURNING id", [key.check], |r| r.get(0))?;
            t.execute("INSERT INTO spaces (store, name, epoch, invite) VALUES (?, ?, ?, ?)", params![store, name, key.epoch, hex(&sha256(key.word))])?;
            store
        }
    };
    t.execute("INSERT OR REPLACE INTO members (store, user_id, member, owner, joined_at) VALUES (?, ?, ?, 1, ?)", params![store, user, me, now_ms()])?;
    db::next_rev(t, store)?;
    db::mark(t, store)?;
    first.put(t, store, user)?;
    t.execute("UPDATE spaces SET first = (SELECT rev FROM stores WHERE id = store) WHERE store = ?", [store])?;
    Ok((store, users(t, store)?))
}

fn room(t: &Connection, user: i64) -> Answer<()> {
    if db::count(t, "SELECT count(*) FROM members WHERE user_id = ? AND gone IS NULL", [user])? >= SPACES { Err(No::Full) } else { Ok(()) }
}

/// Whoever has the link becomes a member. Another device of a member gets the place of the first one.
pub fn join(t: &Connection, user: i64, name: &str, word: &str, me: &str, first: First) -> Answer<(i64, Vec<i64>)> {
    let store = visit(t, name, word)?;
    let known = member(t, store, user)?;
    if known.as_ref().is_none_or(|m| m.gone) {
        room(t, user)?;
        if db::count(t, "SELECT count(*) FROM members WHERE store = ? AND gone IS NULL", [store])? >= MEMBERS {
            return Err(No::Full);
        }
    }
    let owner = known.is_some_and(|m| m.owner);
    t.execute(
        "INSERT INTO members (store, user_id, member, owner, joined_at) VALUES (?1, ?2, ?3, ?4, ?5)
         ON CONFLICT (store, user_id) DO UPDATE SET member = ?3, envelope = NULL, sealer = NULL, joined_at = iif(gone IS NULL, joined_at, ?5), gone = NULL",
        params![store, user, me, owner, now_ms()],
    )?;
    first.put(t, store, user)?;
    Ok((store, users(t, store)?))
}

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Change {
    pub replaces: String,
    pub envelopes: BTreeMap<String, String>,
    pub remove: Vec<String>,
}

/// A new key for the list. In the same moment some may lose their access. All rows go: the devices send them again with the new key.
pub fn rekey(t: &Connection, user: i64, name: &str, key: &Key, change: &Change, first: First) -> Answer<(i64, Vec<i64>)> {
    let space = owned(t, user, name)?;
    let now: String = t.query_row("SELECT key_check FROM stores WHERE id = ?", [space.store], |r| r.get(0))?;
    let told = users(t, space.store)?;
    if now == key.check {
        return Ok((space.store, Vec::new())); // the same request again
    }
    if now != change.replaces {
        return Err(No::Taken);
    }
    for m in &change.remove {
        t.execute("UPDATE members SET gone = ?, envelope = NULL, sealer = NULL WHERE store = ? AND member = ? AND NOT owner", params![now_ms(), space.store, m])?;
    }
    let gone: Vec<i64> = t.prepare("SELECT user_id FROM members WHERE store = ? AND gone IS NOT NULL")?.query_map([space.store], |r| r.get(0))?.collect::<Result<_>>()?;
    for m in gone {
        files::hand_over(t, space.store, m)?;
    }
    t.execute("UPDATE members SET envelope = NULL, sealer = (SELECT member FROM members WHERE store = ?1 AND owner) WHERE store = ?1 AND gone IS NULL", [space.store])?;
    for (m, envelope) in &change.envelopes {
        t.execute("UPDATE members SET envelope = ? WHERE store = ? AND member = ? AND gone IS NULL", params![envelope, space.store, m])?;
    }
    t.execute("UPDATE spaces SET epoch = ?, invite = ? WHERE store = ?", params![key.epoch, hex(&sha256(key.word)), space.store])?;
    empty(t, space.store, Some(key.check))?;
    first.put(t, space.store, user)?;
    Ok((space.store, told))
}

fn empty(t: &Connection, store: i64, check: Option<&str>) -> Result<()> {
    t.execute("DELETE FROM items WHERE store = ?", [store])?;
    files::need_nothing(t, store)?;
    t.execute("UPDATE stores SET key_check = ?, row_count = 0, byte_count = 0 WHERE id = ?", params![check, store])?;
    db::next_rev(t, store)?;
    db::mark(t, store)
}

pub fn open(t: &Connection, user: i64, name: &str, open: bool) -> Answer<i64> {
    let space = owned(t, user, name)?;
    t.execute("UPDATE spaces SET open = ? WHERE store = ?", params![open, space.store])?;
    Ok(space.store)
}

/// A member leaves the list. If it is the owner, nobody shares it any more. Returns the store and the users who have to know.
pub fn leave(t: &Connection, user: i64, name: &str) -> Answer<(i64, Vec<i64>)> {
    let Some(space) = find(t, name)? else { return Ok((0, Vec::new())) };
    let Some(me) = member(t, space.store, user)? else { return Ok((space.store, Vec::new())) };
    let told = users(t, space.store)?;
    if !me.owner {
        files::hand_over(t, space.store, user)?;
        t.execute("DELETE FROM members WHERE store = ? AND user_id = ?", [space.store, user])?;
        return Ok((space.store, told));
    }
    if space.closed {
        return Ok((space.store, Vec::new()));
    }
    // The members stay until their devices have heard of it.
    t.execute("UPDATE spaces SET closed = ?, open = 0 WHERE store = ?", params![now_ms(), space.store])?;
    t.execute("UPDATE members SET envelope = NULL, sealer = NULL WHERE store = ?", [space.store])?;
    empty(t, space.store, None)?;
    Ok((space.store, told))
}

/// Before an account is deleted: its shared lists go to the members who have been there for longest. Returns who has to know.
pub fn forget(t: &Connection, user: i64) -> Result<Vec<i64>> {
    let mine: Vec<(i64, bool)> = t.prepare("SELECT store, owner FROM members WHERE user_id = ?")?.query_map([user], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<Result<_>>()?;
    let mut told = Vec::new();
    for (store, owner) in mine {
        t.execute("DELETE FROM members WHERE store = ? AND user_id = ?", [store, user])?;
        let next: Option<i64> = t.query_row("SELECT user_id FROM members WHERE store = ? AND gone IS NULL ORDER BY joined_at, rowid LIMIT 1", [store], |r| r.get(0)).optional()?;
        match next {
            Some(next) if owner => {
                t.execute("UPDATE members SET owner = 1 WHERE store = ? AND user_id = ?", [store, next])?;
            }
            None => {
                t.execute("DELETE FROM stores WHERE id = ?", [store])?;
            }
            _ => {}
        }
        files::hand_over(t, store, user)?;
        told.extend(users(t, store)?);
    }
    Ok(told)
}

/// Whoever has not heard of it for so long will not hear of it any more.
pub fn clean(t: &Connection, before: i64) -> Result<()> {
    t.execute("DELETE FROM stores WHERE id IN (SELECT store FROM spaces WHERE closed < ?)", [before])?;
    t.execute("DELETE FROM members WHERE gone < ?", [before])?;
    Ok(())
}
