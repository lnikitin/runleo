//! What a device does with shared lists. All this needs a connection. The server side is rust/server/src/spaces.rs.

use crate::api::Who;
use crate::database::{fields, optional};
use crate::rows::RowExt;
use crate::shared::{PLACE, Pair, open_key, seal_key, without};
use crate::store::Store;
use crate::sync::Result;
use crate::{Api, ApiError, Database, Entity, Keys, Link, Row, Syncer, Table};
use serde_json::{Map, Value, json};
use std::sync::Arc;

/// The address of the web version, to which the links lead
const WEB: &str = "web";

/// A shared list as somebody sees it who only has the link
pub struct Look {
    pub link: Link,
    pub name: String,
    pub people: Vec<String>,
    /// Titles of the open tasks
    pub tasks: Vec<String>,
    store: Store,
}

/// Who has access to a shared list, as the server says, the owner first
#[derive(Clone, Default, PartialEq, Debug)]
pub struct Members {
    pub people: Vec<Member>,
    /// Whoever has the link can join.
    pub open: bool,
}

#[derive(Clone, Default, PartialEq, Debug)]
pub struct Member {
    pub id: String,
    pub name: String,
    pub is_owner: bool,
    pub is_me: bool,
}

/// The rows that go together with a request, so that nobody ever sees the list without them
fn first<'a>(keys: &Keys, people: impl IntoIterator<Item = &'a Row>, list: Option<&Row>) -> Value {
    let rows = people.into_iter().map(|r| (Table::People, r)).chain(list.map(|r| (Table::Lists, r)));
    rows.map(|(t, r)| json!({"id": keys.name(t, r.id()), "rev": 0, "data": keys.seal(t, r)})).collect()
}

/// With which a member introduces themselves: to whom a new secret is sealed, and how they are called
fn card(db: &Database, member: &str, name: &str, public: &str) -> Row {
    let now = (db.time)() + db.clock;
    fields([("id", member.into()), ("name", name.into()), ("key", public.into()), ("deleted", false.into()), ("created_at", now.into()), ("updated_at", now.into())])
}

fn members(info: &Row) -> Vec<String> {
    info.get("members").and_then(Value::as_array).into_iter().flatten().filter_map(|m| m.as_str().map(Into::into)).collect()
}

fn new_secret(db: &mut Database, list: &str, secret: [u8; 16], epoch: i64) {
    let text = crate::keys::hex(&secret);
    if db.main.row(Table::Spaces, list).is_some_and(|r| r.text("secret") != text) {
        db.write(None, Table::Spaces, list, &fields([("secret", text.into()), ("epoch", epoch.into())]));
    }
    if let Some(s) = db.shared.get_mut(list) {
        s.renew(secret);
    }
}

impl Syncer {
    fn here(&self) -> Result<(Arc<Database>, Api, String)> {
        let (db, token) = (self.storage.read(), self.tokens.token().ok_or(ApiError::Unauthorized)?);
        let api = self.api(&db.server);
        Ok((db, api, token))
    }

    fn space(&self, list: &str, action: &str, body: Option<Value>) -> Result<Row> {
        let (_, api, token) = self.here()?;
        let path = if action.is_empty() { format!("spaces/{list}") } else { format!("spaces/{list}/{action}") };
        api.call(&path, body, Some(Who::Token(&token)))
    }

    // Part of the sync

    /// The server hears that the user has left a list or does not share it any more.
    pub(crate) fn pass_on_leaving(&self) -> Result<()> {
        let db = self.storage.read();
        let mut left: Vec<&str> = db.main.rows[Table::Spaces as usize].values().filter(|r| r.is_deleted() && r.get("done") == Some(&Value::Bool(false))).map(|r| r.id()).collect();
        left.sort_unstable();
        for list in left {
            self.space(list, "leave", Some(json!({})))?;
            self.storage.edit(|now| {
                if now.session == db.session {
                    now.write(None, Table::Spaces, list, &fields([("done", true.into())]));
                }
            });
        }
        Ok(())
    }

    /// False if the list is not here any more or cannot be synced now
    pub(crate) fn sync_list(&self, list: &str, check: bool) -> Result<bool> {
        for _ in 0..4 {
            match self.exchange(Some(list), check) {
                Err(ApiError::Server(410)) => {
                    self.storage.edit(|db| db.forget(list, true));
                    return Ok(false);
                }
                Err(e @ (ApiError::Server(404) | ApiError::NeedsKey)) => {
                    if !self.repair(list, e == ApiError::NeedsKey)? {
                        return Ok(false);
                    }
                }
                done => return done,
            }
        }
        Ok(false)
    }

    /// The server does not know the list or the member, or it has another key. True if it is worth trying again.
    fn repair(&self, list: &str, known: bool) -> Result<bool> {
        let db = self.storage.read();
        let (Some(s), Some(mine)) = (db.shared.get(list), db.main.live(Table::Spaces, list)) else { return Ok(false) };
        let (member, owner, epoch) = (mine.text("member"), mine.flag("owner"), mine.int("epoch").unwrap_or(1));
        let mut me = s.store.row(Table::People, member).cloned().unwrap_or_else(|| card(&db, member, "", mine.text("public")));
        me.insert("deleted".into(), false.into());
        // Without it this device has never seen the list, and another one has to make it again.
        let row = s.store.row(Table::Lists, list);
        let create = || {
            let (_, api, token) = self.here()?;
            let body = json!({"id": list, "member": member, "key": s.keys.check, "epoch": epoch, "word": s.keys.word, "items": first(&s.keys, [&me], row)});
            api.call("spaces", Some(body), Some(Who::Token(&token)))
        };
        if !known {
            // It was restored from a copy that is older than the list or than the member.
            let made = match owner {
                true if row.is_none() => return Ok(false),
                true => create(),
                false => self.space(list, "join", Some(json!({"word": s.keys.word, "member": member, "items": first(&s.keys, [&me], None)}))),
            };
            return match made {
                Ok(_) => {
                    self.storage.edit(|db| db.shared.get_mut(list).into_iter().for_each(|s| s.store.start_over()));
                    Ok(true)
                }
                Err(ApiError::Offline) => Err(ApiError::Offline),
                Err(_) => Ok(false), // the owner has to be first; until then the list stays as it is
            };
        }
        let info = match self.space(list, "", None) {
            Err(ApiError::Server(_)) => return Ok(true), // it is gone, and the next attempt finds that out
            info => info?,
        };
        if info.text("key") == s.keys.check {
            return Ok(true);
        }
        let there = info.int("epoch").unwrap_or(0);
        if there < epoch {
            // The copy is older than the present key.
            if owner && row.is_some() {
                let removed = |m: &String| s.store.row(Table::People, m).is_some_and(|r| r.is_deleted());
                self.change_key(list, &info, s.keys.secret, epoch, members(&info).into_iter().filter(removed).collect())?;
            }
            return Ok(owner && row.is_some());
        }
        let sealer = info.text("sealer");
        let public = if sealer == mine.text("keeper") { mine.text("keeper_key") } else { s.store.row(Table::People, sealer).map_or("", |r| r.text("key")) };
        let envelope = info.get("envelope").and_then(Value::as_str);
        if let Some(secret) = envelope.and_then(|e| open_key(mine.text("private"), public, list, info.text("key"), e)) {
            self.storage.edit(|db| new_secret(db, list, secret, there));
            return Ok(true);
        }
        // Two devices of the owner have begun to share the list at the same moment, and nothing is in it yet.
        let settled = owner && row.is_some() && envelope.is_none() && match create() {
            Err(ApiError::Offline) => return Err(ApiError::Offline),
            made => made.is_ok(),
        };
        self.storage.edit(|db| {
            if let Some(now) = db.shared.get_mut(list).filter(|now| now.keys == s.keys && now.locked == settled) {
                now.locked = !settled;
                now.store.touched = true;
            }
        });
        Ok(settled)
    }

    fn change_key(&self, list: &str, info: &Row, secret: [u8; 16], epoch: i64, remove: Vec<String>) -> Result<()> {
        let (db, keys) = (self.storage.read(), Keys::from_secret(secret));
        let (Some(s), Some(mine)) = (db.shared.get(list), db.main.live(Table::Spaces, list)) else { return Err(ApiError::Server(410)) };
        let mut envelopes = Map::new();
        for m in members(info).into_iter().filter(|m| !remove.contains(m)) {
            let public = if m == mine.text("member") { mine.text("public") } else { s.store.row(Table::People, &m).map_or("", |r| r.text("key")) };
            // Without a key this member needs a new link.
            if let Some(envelope) = seal_key(mine.text("private"), public, list, &keys) {
                envelopes.insert(m, envelope.into());
            }
        }
        let people = s.store.all_live(Table::People).filter(|r| !remove.iter().any(|m| m == r.id()));
        let items = first(&keys, people, s.store.row(Table::Lists, list));
        let body = json!({"key": keys.check, "epoch": epoch, "word": keys.word, "replaces": info.text("key"), "envelopes": envelopes, "remove": remove, "items": items});
        self.space(list, "key", Some(body))?;
        self.storage.edit(|db| {
            for m in &remove {
                db.write(Some(list), Table::People, m, &fields([("deleted", true.into())]));
            }
            new_secret(db, list, secret, epoch);
        });
        Ok(())
    }

    // What the user does

    /// The list `list` of the account is shared from now on. `name` is what the others see of the user.
    pub fn share(&self, list: &str, name: &str) -> Result<()> {
        self.share_with(list, name, Keys::random().secret, crate::keys::hex(&crate::keys::random::<16>()), Pair::random())
    }

    pub(crate) fn share_with(&self, list: &str, name: &str, secret: [u8; 16], member: String, pair: Pair) -> Result<()> {
        self.sync(false)?;
        let (db, api, token) = self.here()?;
        if db.shared.contains_key(list) {
            return Ok(()); // another device of the user was faster
        }
        let row = db.main.live(Table::Lists, list).filter(|r| !r.flag("is_default")).ok_or(ApiError::Server(410))?;
        let (keys, epoch) = (Keys::from_secret(secret), db.main.row(Table::Spaces, list).and_then(|r| r.int("epoch")).unwrap_or(0) + 1);
        let row = without(row, &["is_default", "moved"]);
        let (common, card) = (without(&row, &PLACE), card(&db, &member, name, &pair.public));
        let body = json!({"id": list, "key": keys.check, "epoch": epoch, "word": keys.word, "member": member, "items": first(&keys, [&card], Some(&common))});
        api.call("spaces", Some(body), Some(Who::Token(&token)))?;
        self.storage.edit(|now| {
            if now.session != db.session || now.main.live(Table::Lists, list).is_none() {
                return;
            }
            let mut about = fields([
                ("epoch", epoch.into()), ("member", member.as_str().into()), ("private", pair.private.as_str().into()), ("public", pair.public.as_str().into()),
                ("keeper", member.as_str().into()), ("keeper_key", pair.public.as_str().into()), ("owner", true.into()),
            ]);
            about.extend(PLACE.iter().map(|f| (f.to_string(), row.get(*f).cloned().unwrap_or(Value::Null))));
            now.enter(list, secret, about);
            now.shared.get_mut(list).unwrap().store.put(Table::People, card);
            now.bring_in(Some(list), Table::Lists, &common, Row::new());
            now.write(None, Table::Lists, list, &fields([("deleted", true.into()), ("moved", list.into())]));
            let tasks: Vec<String> = now.main.all_live(Table::Tasks).filter(|t| t.text("list_id") == list).map(|t| t.id().into()).collect();
            tasks.iter().for_each(|t| now.move_task(t, list));
        });
        self.sync(false)
    }

    /// The link to a shared list. It leads to the web version if the server has one.
    pub fn link(&self, list: &str) -> Result<String> {
        let (db, api, _) = self.here()?;
        let web = match api.auth_options() {
            Ok(o) => o.web,
            Err(_) => db.settings.text(WEB).into(),
        };
        self.storage.edit(|db| db.set(WEB, web.as_str()));
        self.link_to(list, &web).ok_or(ApiError::Server(410))
    }

    pub(crate) fn link_to(&self, list: &str, web: &str) -> Option<String> {
        Link { list: list.into(), secret: self.storage.read().shared.get(list)?.keys.secret }.text(web)
    }

    /// What is behind a link, for somebody who has not joined yet
    pub fn look(&self, link: &Link) -> Result<Look> {
        let (db, keys) = (self.storage.read(), Keys::from_secret(link.secret));
        let (api, mut store) = (self.api(&db.server), Store::new(&Table::SHARED));
        loop {
            let reply = api.sync(Some(&link.list), &keys, &store.cursor, &[], Who::Link(&keys.word), false, false)?;
            if reply.more && reply.cursor == store.cursor {
                return Err(ApiError::NotAsterleo);
            }
            store.merge_all(&reply, &[], &keys);
            if !reply.more {
                break;
            }
        }
        let mut open: Vec<crate::TaskItem> = store.all_live(Table::Tasks).filter(|t| !t.flag("is_completed")).cloned().map(crate::TaskItem).collect();
        open.sort_by(|a, b| a.position().total_cmp(&b.position()).then_with(|| a.id().cmp(b.id())));
        Ok(Look {
            link: link.clone(),
            name: store.row(Table::Lists, &link.list).map_or("", |r| r.text("name")).into(),
            people: store.all_live(Table::People).map(|r| r.text("name").into()).collect(),
            tasks: open.iter().map(|t| t.title().into()).collect(),
            store,
        })
    }

    /// The user becomes a member of the list behind the link.
    pub fn join(&self, link: &Link, name: &str) -> Result<()> {
        self.join_with(link, name, crate::keys::hex(&crate::keys::random::<16>()), Pair::random())
    }

    pub(crate) fn join_with(&self, link: &Link, name: &str, member: String, pair: Pair) -> Result<()> {
        self.sync(false)?;
        let list = link.list.as_str();
        let db = self.storage.read();
        if db.shared.get(list).is_some_and(|s| !s.locked) {
            return Ok(());
        }
        if db.main.live(Table::Lists, list).is_some() {
            return Err(ApiError::Server(409)); // a list of the account
        }
        // First only as a visitor: so the key of the owner is known before anybody can change it.
        let (look, keys) = (self.look(link)?, Keys::from_secret(link.secret));
        let card = card(&self.storage.read(), &member, name, &pair.public);
        let info = self.space(list, "join", Some(json!({"word": keys.word, "member": member, "items": first(&keys, [&card], None)})))?;
        let owner = info.text("owner");
        self.storage.edit(|now| {
            if now.session != db.session {
                return;
            }
            let bottom = now.lists().iter().map(Entity::position).fold(0.0, f64::max) + 1.0;
            let public = if owner == member { pair.public.as_str() } else { look.store.row(Table::People, owner).map_or("", |r| r.text("key")) };
            now.enter(list, link.secret, fields([
                ("epoch", optional(info.int("epoch"))), ("member", member.as_str().into()), ("private", pair.private.as_str().into()), ("public", pair.public.as_str().into()),
                ("owner", (owner == member).into()), ("position", bottom.into()), ("show_completed", true.into()),
                ("keeper", owner.into()), ("keeper_key", public.into()), // whose new secrets are to be trusted from now on
            ]));
            let store = &mut now.shared.get_mut(list).unwrap().store;
            for t in Table::SHARED {
                for (id, row) in &look.store.rows[t as usize] {
                    store.rows[t as usize].entry(id.clone()).or_insert_with(|| row.clone());
                }
            }
            store.put(Table::People, card);
        });
        self.sync(false)
    }

    pub fn members(&self, list: &str) -> Result<Members> {
        let info = self.space(list, "", None)?;
        let names: std::collections::HashMap<String, String> = self.storage.read().people(list).into_iter().collect();
        let person = |id: String| Member { name: names.get(&id).cloned().unwrap_or_default(), is_owner: id == info.text("owner"), is_me: id == info.text("member"), id };
        Ok(Members { people: members(&info).into_iter().map(person).collect(), open: info.flag("open") })
    }

    /// Takes the list away from these members, and gives the others a new secret. Without a name only the link changes.
    pub fn remove(&self, list: &str, who: &[String]) -> Result<()> {
        self.remove_with(list, who, Keys::random().secret)
    }

    pub(crate) fn remove_with(&self, list: &str, who: &[String], secret: [u8; 16]) -> Result<()> {
        self.sync(false)?;
        let info = self.space(list, "", None)?;
        let known = self.storage.read().main.row(Table::Spaces, list).and_then(|r| r.int("epoch")).unwrap_or(0);
        let epoch = known.max(info.int("epoch").unwrap_or(0)) + 1;
        self.change_key(list, &info, secret, epoch, members(&info).into_iter().filter(|m| who.contains(m)).collect())?;
        self.sync(false)
    }

    /// Switches the link on or off. Those who have joined stay.
    pub fn set_open(&self, list: &str, open: bool) -> Result<()> {
        self.space(list, "open", Some(json!({"open": open}))).map(drop)
    }

    /// A member leaves the list. If it is the owner, the others lose it, and with `keep` it is a list of the account again.
    pub fn leave(&self, list: &str, keep: bool) -> Result<()> {
        self.sync(false)?;
        let db = self.storage.read();
        if !db.shared.contains_key(list) {
            return Ok(());
        }
        if !db.owns(list) {
            self.storage.edit(|db| db.write(Some(list), Table::People, &db.member(list), &fields([("deleted", true.into())])));
            match self.exchange(Some(list), false) {
                Err(e @ (ApiError::Offline | ApiError::Unauthorized | ApiError::Moved(_))) => return Err(e),
                _ => {}
            }
        }
        self.storage.edit(|db| {
            let (Some(row), true) = (db.shared.get(list).and_then(|s| s.store.row(Table::Lists, list)).cloned(), keep && db.owns(list)) else { return db.forget(list, false) };
            let mine = db.main.row(Table::Spaces, list).cloned().unwrap_or_default();
            db.bring_in(None, Table::Lists, &row, PLACE.iter().map(|f| (f.to_string(), mine.get(*f).cloned().unwrap_or(Value::Null))).collect());
            let tasks: Vec<String> = db.shared[list].store.all_live(Table::Tasks).map(|t| t.id().into()).collect();
            tasks.iter().for_each(|t| db.move_task(t, list));
            db.forget(list, false);
        });
        self.sync(false)
    }
}
