//! Shared lists. Each one is a store of its own with a secret of its own, and here is how the rows of the account and those of
//! the shared lists make one whole: the screens see one set of lists and tasks and do not have to know where a row is.
//! server/tools/asterleo.py has the same rules and explains them.

use crate::day::Day;
use crate::database::fields;
use crate::keys::{hex, unhex};
use crate::rows::{RowExt, Stamps, merge, pack, same_rows};
use crate::store::Store;
use crate::{Database, Keys, Moment, Reply, Row, RowId, Table, sha256, url_safe};
use aes_gcm::{Aes256Gcm, KeyInit, Nonce, aead::Aead, aead::Payload};
use base64::{Engine, prelude::BASE64_STANDARD, prelude::BASE64_URL_SAFE_NO_PAD};
use p256::elliptic_curve::sec1::{FromEncodedPoint, ToEncodedPoint};
use p256::{EncodedPoint, PublicKey, SecretKey};
use serde_json::{Value, json};

/// Where a list is and how it looks is a matter of taste, so these fields of a shared list are in the account of each member.
pub(crate) const PLACE: [&str; 5] = ["position", "group_id", "color", "sort_by", "show_completed"];
/// The same with these fields of a task.
pub(crate) const PERSONAL: [&str; 3] = ["my_day", "is_important", "reminder_at"];
const MOVABLE: [Table; 3] = [Table::Lists, Table::Tasks, Table::Steps];

#[derive(Clone)]
pub struct Shared {
    pub store: Store,
    pub(crate) keys: Keys,
    /// There is another secret, and it could not be opened: the user needs a new link. What has been edited stays here until then.
    pub locked: bool,
}

impl Shared {
    pub(crate) fn new(secret: [u8; 16]) -> Shared {
        Shared { store: Store::new(&Table::SHARED), keys: Keys::from_secret(secret), locked: false }
    }

    pub(crate) fn parse(v: Value) -> Option<Shared> {
        let Value::Object(mut o) = v else { return None };
        let keys = Keys::from_secret(unhex(o.text("secret"))?);
        Some(Shared { locked: o.flag("locked"), store: Store::parse(&mut o, &Table::SHARED, true)?, keys })
    }

    pub(crate) fn save(&self, out: &mut Vec<u8>) {
        out.push(b'{');
        self.store.save(out);
        out.extend(&serde_json::to_vec(&json!({"secret": hex(&self.keys.secret), "locked": self.locked})).unwrap()[1..]);
    }

    /// Everything goes to the server anew, sealed with another secret.
    pub(crate) fn renew(&mut self, secret: [u8; 16]) {
        self.keys = Keys::from_secret(secret);
        self.locked = false;
        self.store.start_over();
    }
}

// ---------- Links and envelopes ----------

/// The list and the secret from which its keys come
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Link {
    pub list: String,
    pub(crate) secret: [u8; 16],
}

impl Link {
    fn mark(data: &[u8]) -> [u8; 2] {
        sha256([b"asterleo share", data].concat())[..2].try_into().unwrap()
    }

    /// `web` is the address of the web version. Without one the link opens the program.
    pub(crate) fn text(&self, web: &str) -> Option<String> {
        let mut data = unhex::<16>(&self.list.replace('-', ""))?.to_vec();
        data.extend(self.secret);
        data.extend(Self::mark(&data));
        Some((if web.is_empty() { "asterleo://share/".into() } else { format!("{web}#share=") }) + &url_safe(data))
    }

    /// From a link, from the address that opens the program, or from a text with one of them in it
    pub fn find(text: &str) -> Option<Link> {
        ["#share=", "asterleo://share/"].iter().flat_map(|start| text.match_indices(start).map(|(i, _)| &text[i + start.len()..])).find_map(|rest| {
            let code = &rest[..rest.find(|c: char| !c.is_ascii_alphanumeric() && c != '-' && c != '_').unwrap_or(rest.len())];
            let data: [u8; 34] = BASE64_URL_SAFE_NO_PAD.decode(code).ok()?.try_into().ok()?;
            let h = hex(&data[..16]);
            let list = [&h[..8], &h[8..12], &h[12..16], &h[16..20], &h[20..]].join("-");
            (Self::mark(&data[..32]) == data[32..]).then(|| Link { list, secret: data[16..32].try_into().unwrap() })
        })
    }
}

/// The keys of a member on P-256: a number, and the two coordinates of the point that belongs to it
#[derive(Clone)]
pub(crate) struct Pair {
    pub private: String,
    pub public: String,
}

impl Pair {
    pub fn random() -> Pair {
        loop {
            // Almost every number is a key.
            if let Ok(key) = SecretKey::from_slice(&crate::keys::random::<32>()) {
                let point = key.public_key().to_encoded_point(false);
                return Pair { private: url_safe(key.to_bytes()), public: url_safe(&point.as_bytes()[1..]) };
            }
        }
    }
}

/// The same for both sides, and nobody else can compute it.
fn between(private: &str, public: &str, list: &str, check: &str) -> Option<Aes256Gcm> {
    let mine = SecretKey::from_slice(&BASE64_URL_SAFE_NO_PAD.decode(private).ok()?).ok()?;
    let point: [u8; 64] = BASE64_URL_SAFE_NO_PAD.decode(public).ok()?.try_into().ok()?;
    let theirs: Option<PublicKey> = PublicKey::from_encoded_point(&EncodedPoint::from_untagged_bytes(&point.into())).into();
    let common = p256::ecdh::diffie_hellman(mine.to_nonzero_scalar(), theirs?.as_affine());
    Some(Aes256Gcm::new(&crate::keys::derive(common.raw_secret_bytes(), &format!("share/{list}/{check}")).into()))
}

/// The new secret of a list for one member. None if `public` is not a key.
pub(crate) fn seal_key(private: &str, public: &str, list: &str, keys: &Keys) -> Option<String> {
    let (cipher, nonce, aad) = (between(private, public, list, &keys.check)?, crate::keys::random::<12>(), format!("asterleo/1/{list}"));
    let sealed = cipher.encrypt(Nonce::from_slice(&nonce), Payload { msg: &keys.secret, aad: aad.as_bytes() }).ok()?;
    Some(BASE64_STANDARD.encode([&[1][..], &nonce, &sealed].concat()))
}

/// None if it is not from the one whose public key this is, or not the secret that the server talks about.
pub(crate) fn open_key(private: &str, public: &str, list: &str, check: &str, envelope: &str) -> Option<[u8; 16]> {
    let (raw, aad) = (BASE64_STANDARD.decode(envelope).ok()?, format!("asterleo/1/{list}"));
    if raw.len() < 29 || raw[0] != 1 {
        return None;
    }
    let secret = between(private, public, list, check)?.decrypt(Nonce::from_slice(&raw[1..13]), Payload { msg: &raw[13..], aad: aad.as_bytes() }).ok()?;
    secret.try_into().ok().filter(|s| Keys::from_secret(*s).check == check)
}

// ---------- Rows ----------

/// The row with the stamps that it had, but not with these fields and not with what is only known on this device
pub(crate) fn without(row: &Row, names: &[&str]) -> Row {
    let mut out: Row = row.iter().filter(|(f, _)| !["rev", "base"].contains(&f.as_str()) && !names.contains(&f.as_str())).map(|(f, v)| (f.clone(), v.clone())).collect();
    if let Some(stamps) = out.get_mut("stamps").and_then(Value::as_object_mut) {
        stamps.retain(|f, _| !names.contains(&f.as_str()));
        if stamps.is_empty() {
            out.remove("stamps");
        }
    }
    out
}

fn only(row: &Row, names: &[&str]) -> Row {
    let known = names.iter().filter(|f| row.contains_key(**f));
    let stamps: Stamps = known.clone().map(|f| (f.to_string(), row.stamp(f))).collect();
    pack(row.id(), known.map(|f| (f.to_string(), row[*f].clone())).collect(), &stamps, &[])
}

fn set(row: &mut Row, field: &str, value: impl Into<Value>) {
    row.insert(field.into(), value.into());
}

fn with(mut row: Row, field: &str, value: impl Into<Value>) -> Row {
    set(&mut row, field, value);
    row
}

impl Database {
    // What the screens show

    /// The shared list where this row is; None if it is a row of the account.
    pub fn place(&self, t: Table, id: &str) -> Option<String> {
        if t == Table::Lists {
            return self.shared_list(id);
        }
        if self.main.live(t, id).is_some() {
            return None;
        }
        self.shared.iter().find(|(_, s)| s.store.live(t, id).is_some()).map(|(list, _)| list.clone())
    }

    /// The list itself if it is a shared one
    pub fn shared_list(&self, id: &str) -> Option<String> {
        (self.main.live(Table::Lists, id).is_none() && self.shared.contains_key(id)).then(|| id.into())
    }

    fn list_row(&self, id: &str, s: &Shared) -> Row {
        let mine = self.main.row(Table::Spaces, id);
        let mut row: Row = PLACE.iter().map(|f| (f.to_string(), mine.and_then(|r| r.get(*f)).cloned().unwrap_or(Value::Null))).collect();
        set(&mut row, "id", id);
        // Its deletion by a member does not count: they leave it instead.
        set(&mut row, "name", s.store.row(Table::Lists, id).map_or("", |r| r.text("name")));
        row
    }

    fn task_row(&self, list: &str, row: &Row) -> Row {
        let own = self.main.live(Table::Own, row.id());
        let mut row = with(row.clone(), "list_id", list);
        set(&mut row, "my_day", own.and_then(|o| o.get("my_day")).cloned().unwrap_or(Value::Null));
        set(&mut row, "is_important", own.is_some_and(|o| o.flag("is_important")));
        set(&mut row, "reminder_at", own.and_then(|o| o.get("reminder_at")).cloned().unwrap_or(Value::Null));
        row
    }

    /// Nobody can put a row in the place of one of the account.
    pub(crate) fn shared_rows(&self, t: Table) -> Vec<Row> {
        let mut found: Vec<Row> = Vec::new();
        for (list, s) in &self.shared {
            if t == Table::Lists {
                if self.main.live(t, list).is_none() {
                    found.push(self.list_row(list, s));
                }
                continue;
            }
            for row in s.store.all_live(t) {
                if self.main.live(t, row.id()).is_none() && !self.shared.range::<String, _>(..list).any(|(_, x)| x.store.live(t, row.id()).is_some()) {
                    found.push(if t == Table::Tasks { self.task_row(list, row) } else { row.clone() });
                }
            }
        }
        found
    }

    /// A row as the screens see it
    pub(crate) fn seen(&self, t: Table, id: &str) -> Option<Row> {
        if let Some(row) = self.main.live(t, id) {
            return Some(row.clone());
        }
        if t == Table::Lists {
            return self.shared.get(id).map(|s| self.list_row(id, s));
        }
        let list = self.place(t, id)?;
        let row = self.shared[&list].store.live(t, id)?;
        Some(if t == Table::Tasks { self.task_row(&list, row) } else { row.clone() })
    }

    /// The user's own name among the members, as the server knows it
    pub fn member(&self, list: &str) -> String {
        self.main.row(Table::Spaces, list).map_or("", |r| r.text("member")).into()
    }

    pub fn owns(&self, list: &str) -> bool {
        self.main.row(Table::Spaces, list).is_some_and(|r| r.flag("owner"))
    }

    /// Members with the names that they have given themselves
    pub fn people(&self, list: &str) -> Vec<(String, String)> {
        let mut found: Vec<_> = self.shared.get(list).into_iter().flat_map(|s| s.store.all_live(Table::People)).map(|r| (r.id().to_string(), r.text("name").to_string())).collect();
        found.sort_by(|a, b| a.1.to_lowercase().cmp(&b.1.to_lowercase()).then_with(|| a.0.cmp(&b.0)));
        found
    }

    /// How the user is called in shared lists
    pub fn own_name(&self) -> String {
        let names = self.shared.iter().filter_map(|(list, s)| s.store.row(Table::People, &self.member(list)));
        names.map(|r| r.text("name").to_string()).find(|n| !n.is_empty()).unwrap_or_default()
    }

    pub fn set_own_name(&mut self, list: &str, name: &str) {
        let member = self.member(list);
        self.write(Some(list), Table::People, &member, &fields([("name", name.into())]));
    }

    // Editing

    /// An edit of a list, a task or a step, wherever it is
    pub(crate) fn apply(&mut self, t: Table, id: &str, mut new: Row) {
        if let Some(to) = new.get("list_id").and_then(Value::as_str).filter(|_| t == Table::Tasks).map(str::to_string)
            && self.shared_list(&to) != self.place(t, id)
        {
            self.move_task(id, &to);
            new.remove("list_id");
        }
        let Some(list) = self.place(t, id) else {
            if !new.is_empty() {
                self.write(None, t, id, &new);
            }
            return;
        };
        let mine: &[&str] = match t {
            Table::Tasks => &PERSONAL,
            Table::Lists => &PLACE,
            _ => &[],
        };
        let (personal, common): (Row, Row) = new.into_iter().partition(|(f, _)| mine.contains(&f.as_str()));
        if !personal.is_empty() {
            match t {
                Table::Tasks => self.write(None, Table::Own, id, &with(personal, "deleted", false)),
                _ => self.write(None, Table::Spaces, id, &personal),
            }
        }
        if !common.is_empty() {
            self.write(Some(&list), t, id, &common);
        }
    }

    pub(crate) fn put_task(&mut self, id: &str, list: &str, new: Row) {
        let place = self.shared_list(list);
        let (personal, common): (Row, Row) = new.into_iter().partition(|(f, _)| place.is_some() && PERSONAL.contains(&f.as_str()));
        let mut whole = fields([("list_id", list.into()), ("title", "".into()), ("note", "".into()), ("position", 0.into()), ("is_completed", false.into())]);
        whole.extend(common);
        self.add(place.as_deref(), Table::Tasks, id, whole);
        if personal.values().any(|v| !v.is_null() && v != &Value::Bool(false)) {
            self.write(None, Table::Own, id, &with(personal, "deleted", false));
        }
    }

    pub(crate) fn put_step(&mut self, id: &str, task: &str, new: Row) {
        let place = self.place(Table::Tasks, task);
        self.add(place.as_deref(), Table::Steps, id, with(new, "task_id", task));
    }

    // Moving between the account and shared lists

    /// A row leaves its old place only after it has arrived at the new one. Otherwise it would be nowhere if this device broke
    /// down in between.
    pub(crate) fn is_held(&self, place: Option<&str>, t: Table, id: &str) -> bool {
        if !MOVABLE.contains(&t) || !self.store(place).and_then(|s| s.row(t, id)).is_some_and(|r| r.is_deleted()) {
            return false;
        }
        let others = std::iter::once((None, &self.main)).chain(self.shared.iter().map(|(k, s)| (Some(k.as_str()), &s.store)));
        others.filter(|(k, _)| *k != place).any(|(_, s)| s.dirty[t as usize].contains(id) && s.live(t, id).is_some())
    }

    /// Puts a row into another store, with the times of its fields and the history of its note.
    pub(crate) fn bring_in(&mut self, target: Option<&str>, t: Table, row: &Row, new: Row) {
        let row = with(without(row, &["moved"]), "deleted", false);
        let now = (self.time)() + self.clock;
        let Some(store) = self.store_mut(target) else { return };
        match store.row(t, row.id()) {
            None => {
                let row = row.edited(row.id(), &with(new, "deleted", false), now.max(row.updated() + 1));
                store.put(t, row);
            }
            Some(old) if !old.is_deleted() => self.follow_row(target, t, &row), // another device has brought it already
            Some(old) => {
                let mut whole = row.fields();
                whole.extend(new);
                if old.contains_key("moved") {
                    set(&mut whole, "moved", Value::Null);
                }
                store.write(t, row.id(), &whole, now);
            }
        }
    }

    /// My Day, the star and the reminder of a task that goes into a shared list, with the times when they were set
    fn keep_own(&mut self, row: &Row) {
        if self.main.row(Table::Own, row.id()).is_some() {
            let mut own: Row = PERSONAL.iter().map(|f| (f.to_string(), row.get(*f).cloned().unwrap_or(Value::Null))).collect();
            set(&mut own, "deleted", false);
            self.write(None, Table::Own, row.id(), &own);
        } else if PERSONAL.iter().any(|f| row.get(*f).is_some_and(|v| !v.is_null() && v != &Value::Bool(false))) {
            self.main.put(Table::Own, only(row, &PERSONAL));
        }
    }

    /// Moves a task with its steps into the list of another store.
    pub(crate) fn move_task(&mut self, id: &str, list: &str) {
        let (from, to) = (self.place(Table::Tasks, id), self.shared_list(list));
        let (from, to) = (from.as_deref(), to.as_deref());
        let Some(mut row) = self.store(from).and_then(|s| s.row(Table::Tasks, id)).cloned() else { return };
        let mut gone = fields([("deleted", true.into())]);
        match (from, to) {
            (None, Some(to)) => {
                set(&mut gone, "moved", to);
                self.keep_own(&row);
                row = without(&row, &PERSONAL);
            }
            (Some(from), None) => {
                row = self.task_row(from, &row);
                if self.main.live(Table::Own, id).is_some() {
                    self.write(None, Table::Own, id, &fields([("deleted", true.into())]));
                }
            }
            _ => {}
        }
        self.bring_in(to, Table::Tasks, &row, fields([("list_id", list.into())]));
        self.write(from, Table::Tasks, id, &gone);
        let steps: Vec<Row> = self.store(from).into_iter().flat_map(|s| s.all_live(Table::Steps)).filter(|s| s.text("task_id") == id).cloned().collect();
        for step in steps {
            self.bring_in(to, Table::Steps, &step, Row::new());
            self.write(from, Table::Steps, step.id(), &gone);
        }
    }

    /// Edits that lose against the move of their row: those made here, and those that others have sent before this device sent the
    /// move. Call it before the answer is taken in, and `follow_moves` after that.
    pub(crate) fn late(&self, reply: &Reply) -> Vec<(Table, Row)> {
        let here = MOVABLE.iter().flat_map(|t| self.main.dirty[*t as usize].iter().filter_map(|id| Some((*t, self.main.live(*t, id)?.clone()))));
        let sent = reply.items.iter().filter(|(t, r)| MOVABLE.contains(t) && !r.is_deleted() && self.main.row(*t, r.id()).is_some_and(|x| !x.text("moved").is_empty())).cloned();
        here.chain(sent).collect()
    }

    pub(crate) fn follow_moves(&mut self, late: Vec<(Table, Row)>) {
        // An edit from the server counts instead of the one that was made here.
        let late: std::collections::BTreeMap<RowId, Row> = late.into_iter().map(|(t, r)| ((t, r.id().to_string()), r)).collect();
        for ((t, id), row) in late {
            if self.main.row(t, &id).is_some_and(|r| r.is_deleted() && !r.text("moved").is_empty()) {
                let row = match self.moving.get(&(t, id.clone())) {
                    Some(known) => merge(known, &with(row, "rev", 0), false, false),
                    None => row,
                };
                self.moving.insert((t, id), row);
            }
        }
    }

    /// What another device has edited or added here without knowing yet that the list is shared goes there, too.
    pub(crate) fn join_late(&mut self) {
        let ready = |db: &Database, list: &str| db.shared.get(list).is_some_and(|s| s.store.is_ready());
        let live = |db: &Database, t: Table| db.main.all_live(t).cloned().collect::<Vec<Row>>();
        if self.shared.is_empty() && self.moving.is_empty() {
            return;
        }
        for t in MOVABLE {
            for row in live(self, t).into_iter().filter(|r| self.shared.contains_key(r.text("moved"))).collect::<Vec<_>>() {
                // An edit that is later than the move has brought it back.
                self.write(None, t, row.id(), &fields([("deleted", true.into())]));
                self.moving.insert((t, row.id().into()), row);
            }
        }
        for row in live(self, Table::Tasks) {
            let list = row.text("list_id");
            let to = self.main.row(Table::Lists, list).filter(|l| l.is_deleted()).map(|l| l.text("moved").to_string());
            if let Some(to) = to.filter(|to| ready(self, to)) {
                self.move_task(row.id(), &to);
            }
        }
        for row in live(self, Table::Steps) {
            let task = row.text("task_id");
            let to = self.main.row(Table::Tasks, task).filter(|t| t.is_deleted()).map(|t| t.text("moved").to_string());
            if let Some(to) = to.filter(|to| ready(self, to)) {
                self.bring_in(Some(&to), Table::Steps, &row, Row::new());
                self.write(None, Table::Steps, row.id(), &fields([("deleted", true.into()), ("moved", to.into())]));
            }
        }
        for ((t, id), row) in std::mem::take(&mut self.moving) {
            let to = self.main.row(t, &id).map_or("", |r| r.text("moved")).to_string();
            if ready(self, &to) {
                self.follow_row(Some(&to), t, &row);
                self.main.touched = true;
            } else if self.main.live(Table::Spaces, &to).is_some() {
                self.moving.insert((t, id), row);
            }
        }
    }

    /// Joins an edit that was made in the old place with the row in the new one.
    pub(crate) fn follow_row(&mut self, target: Option<&str>, t: Table, row: &Row) {
        let row = if t == Table::Lists { &only(row, &["name"]) } else { row };
        let out = target.is_some();
        let Some(there) = self.store(target).and_then(|s| s.row(t, row.id())).cloned() else {
            let new = target.filter(|_| t == Table::Tasks).map_or(Row::new(), |list| fields([("list_id", list.into())]));
            return self.bring_in(target, t, &if out { without(row, &PERSONAL) } else { row.clone() }, new);
        };
        if t == Table::Tasks && out {
            match self.main.row(Table::Own, row.id()).cloned() {
                None => self.keep_own(row),
                Some(own) => {
                    let mine = merge(&only(row, &PERSONAL), &with(own.clone(), "rev", own.rev()), false, false);
                    if !same_rows(&mine.wire(), &own.wire()) {
                        self.main.put(Table::Own, mine);
                    }
                }
            }
        }
        let mut names = vec!["moved", "list_id", "deleted"];
        if out {
            names.extend(PERSONAL);
        }
        let mut local = without(row, &names);
        if let Some(base) = row.get("base") {
            set(&mut local, "base", base.clone());
        }
        let mut merged = merge(&local, &with(there.clone(), "rev", there.rev()), false, false);
        if let Some(base) = there.get("base") {
            set(&mut merged, "base", base.clone());
        }
        if !same_rows(&merged.wire(), &there.wire())
            && let Some(s) = self.store_mut(target)
        {
            s.put(t, merged);
        }
    }

    /// When a repeating task is finished, by whomever, the star and the reminder go on with the next one.
    pub(crate) fn follow(&mut self, list: &str) {
        let Some(s) = self.shared.get(list) else { return };
        let mut new: Vec<(String, Row)> = Vec::new();
        for row in s.store.all_live(Table::Tasks) {
            let from = row.text("from");
            let (Some(old), Some(mine)) = (s.store.row(Table::Tasks, from), self.main.live(Table::Own, from)) else { continue };
            let at = mine.int("reminder_at").filter(|at| *at != 0);
            if self.main.row(Table::Own, row.id()).is_some() || !old.flag("is_completed") || !mine.flag("is_important") && at.is_none() {
                continue;
            }
            let days = match (Day::parse(row.text("due_date")), Day::parse(old.text("due_date"))) {
                (Some(a), Some(b)) => a - b,
                _ => 0,
            };
            let at: Option<Moment> = at.map(|at| at + i64::from(days) * 86_400_000);
            new.push((row.id().into(), fields([("my_day", Value::Null), ("is_important", mine.flag("is_important").into()), ("reminder_at", crate::database::optional(at)), ("deleted", false.into())])));
        }
        for (id, row) in new {
            self.write(None, Table::Own, &id, &row);
        }
    }

    // Sharing

    /// Whether the message of the server says that there is something to fetch: `rev` is the last change of the account, and `spaces`
    /// has those of the shared lists, 0 for one that is not there any more.
    pub fn is_news(&self, message: &Row) -> bool {
        let spaces = message.get("spaces").and_then(Value::as_object);
        message.int("rev").is_some_and(|rev| rev > self.main.revision())
            || spaces.into_iter().flatten().any(|(id, rev)| self.shared.get(id).is_some_and(|s| crate::rows::number(rev).is_some_and(|rev| rev == 0 || rev > s.store.revision())))
    }

    /// The list is a shared one from now on, or it has got another secret.
    pub(crate) fn enter(&mut self, list: &str, secret: [u8; 16], mut about: Row) {
        if self.main.row(Table::Spaces, list).is_none() {
            set(&mut about, "created_at", (self.time)());
        }
        about.extend(fields([("deleted", false.into()), ("done", false.into()), ("secret", hex(&secret).into())]));
        self.write(None, Table::Spaces, list, &about);
        match self.shared.get_mut(list) {
            Some(s) => s.renew(secret), // with a new link: what has not been sent yet goes with the new secret
            None => {
                self.shared.insert(list.into(), Shared::new(secret));
            }
        }
    }

    /// Other devices of the user may have joined, left or got a new secret.
    pub(crate) fn open_spaces(&mut self) {
        let mut all: Vec<Row> = self.main.rows[Table::Spaces as usize].values().cloned().collect();
        all.sort_by(|a, b| a.id().cmp(b.id()));
        for row in all {
            let (id, secret) = (row.id(), unhex(row.text("secret")));
            if row.is_deleted() {
                if let Some(s) = self.shared.remove(id) {
                    for t in [Table::Tasks, Table::Steps] {
                        for r in s.store.dirty[t as usize].iter().filter_map(|i| s.store.live(t, i)) {
                            if self.main.live(t, r.id()).is_some() {
                                self.follow_row(None, t, r); // sharing was stopped: the list is in the account again
                            }
                        }
                    }
                    self.main.touched = true;
                }
            } else if let Some(secret) = secret {
                match self.shared.get_mut(id) {
                    None => {
                        self.shared.insert(id.into(), Shared::new(secret));
                        self.main.touched = true;
                    }
                    Some(s) if s.keys.secret != secret => s.renew(secret),
                    _ => {}
                }
            }
        }
    }

    /// The list is not here any more. `done`: the server knows it.
    pub(crate) fn forget(&mut self, list: &str, done: bool) {
        let Some(s) = self.shared.remove(list) else { return };
        let own: Vec<String> = self.main.all_live(Table::Own).map(|r| r.id().to_string()).filter(|id| s.store.row(Table::Tasks, id).is_some()).collect();
        for id in own {
            self.write(None, Table::Own, &id, &fields([("deleted", true.into())]));
        }
        self.write(None, Table::Spaces, list, &fields([("deleted", true.into()), ("done", done.into())]));
    }
}
