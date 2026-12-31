use crate::api::{StandIn, Who, agent};
use crate::rows::RowExt;
use crate::{Activity, Api, ApiError, Database, Keys, Known, Service, SignIn, Storage};
use serde_json::Value;
use std::sync::{Arc, Mutex, MutexGuard};

/// Where the device token and the secret of the account are kept: protected by Windows on a computer, memory in tests.
pub trait TokenStore: Send + Sync {
    fn token(&self) -> Option<String>;
    fn set_token(&self, token: Option<&str>);
    /// It outlives a sign-out: the user does not have to enter the code again on the same device.
    fn secret(&self, account: &str) -> Option<[u8; 16]>;
    fn set_secret(&self, secret: Option<&[u8; 16]>, account: &str);
}

/// False until the user has written down the recovery code that this device has made.
pub const CODE_SAVED: &str = "code_saved";

pub struct Syncer {
    pub storage: Storage,
    pub tokens: Arc<dyn TokenStore>,
    pub agent: ureq::Agent,
    /// Only the program itself makes the key of a new account: it has to show the recovery code.
    makes_keys: bool,
    /// Everything that makes, checks or replaces the key goes one after the other: of two keys made at once, one would be lost.
    gate: Mutex<()>,
    pub(crate) stand_in: Option<StandIn>,
    /// The address of the public service that this app is made for; empty for one that asks for the address
    pub public: String,
    pub service: Service,
    /// Is told what the other members have done in the shared lists.
    pub heard: Option<Box<dyn Fn(Vec<Activity>) + Send + Sync>>,
    known: Mutex<Option<Known>>,
}

pub(crate) type Result<T> = std::result::Result<T, ApiError>;

impl Syncer {
    pub fn new(storage: Storage, tokens: Arc<dyn TokenStore>, makes_keys: bool) -> Syncer {
        Syncer { storage, tokens, agent: agent(), makes_keys, gate: Mutex::new(()), stand_in: None, public: String::new(), service: Service::built_in(), heard: None, known: Mutex::new(None) }
    }

    pub(crate) fn gate(&self) -> MutexGuard<'_, ()> {
        self.gate.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn api(&self, server: &str) -> Api {
        let mut api = Api::new(server, &self.agent);
        api.stand_in = self.stand_in.clone();
        api
    }

    pub fn keys(&self) -> Option<Keys> {
        self.keys_of(&self.storage.read())
    }

    fn keys_of(&self, db: &Database) -> Option<Keys> {
        db.has_account().then(|| self.tokens.secret(&db.account())).flatten().map(Keys::from_secret)
    }

    pub fn sign_in(&self, s: &SignIn) {
        self.tokens.set_token(Some(&s.token));
        self.storage.edit(|db| db.signed_in(&s.server, &s.username));
    }

    /// `forget_key`: the account is deleted
    pub fn sign_out(&self, forget_key: bool) {
        self.tokens.set_token(None);
        if forget_key {
            self.tokens.set_secret(None, &self.storage.read().account());
        }
        self.storage.edit(Database::sign_out);
        self.forget_files();
    }

    /// Sends local changes and takes in those from other devices. Returns when both sides have the same data. It may be
    /// broken off at any point and started again. With `check` the checksums are compared as well, and if they differ, all
    /// rows are compared one by one.
    ///
    /// First the rows of the account, because they tell which shared lists there are, and then those of each shared list. A list
    /// that makes trouble does not keep the others from going on.
    pub fn sync(&self, check: bool) -> Result<()> {
        if self.heard.is_some() {
            self.known.lock().unwrap().get_or_insert_with(|| self.storage.read().known());
        }
        let result = match self.sync_all(check) {
            Err(ApiError::Moved(line)) if self.follow(&line) => self.sync_all(true),
            Err(ApiError::Moved(line)) => Err(self.unsigned(&self.storage.read().server, line)),
            r => r,
        };
        self.tell_activity();
        result
    }

    /// Every change is told once, also if two syncs run at the same time. After a day it is no news any more.
    fn tell_activity(&self) {
        let Some(heard) = &self.heard else { return };
        let news = {
            let (mut known, db) = (self.known.lock().unwrap(), self.storage.read());
            let before = known.replace(db.known()).unwrap_or_default();
            db.activity(&before, (db.time)() + db.clock - 86_400_000)
        };
        if !news.is_empty() {
            heard(news);
        }
    }

    fn sync_all(&self, mut check: bool) -> Result<()> {
        loop {
            if !self.exchange(None, check)? {
                return Ok(());
            }
            self.storage.edit(Database::open_spaces);
            self.pass_on_leaving()?;
            let (mut synced, mut trouble) = (Vec::new(), None);
            for list in self.storage.read().shared.keys() {
                match self.sync_list(list, check) {
                    Ok(true) => synced.push(list.clone()),
                    Ok(false) => {}
                    Err(e @ (ApiError::Offline | ApiError::Unauthorized | ApiError::Moved(_))) => return Err(e),
                    Err(e) => trouble = Some(e),
                }
            }
            let again = self.storage.edit(|db| {
                synced.iter().for_each(|list| db.follow(list));
                db.join_late();
                db.is_waiting(None) || synced.iter().any(|list| db.is_waiting(Some(list)))
            });
            if !again {
                return trouble.map_or(Ok(()), Err);
            }
            check = false;
        }
    }

    /// The same for the rows of the account, or those of the shared list `place`. False if they are not here any more.
    pub(crate) fn exchange(&self, place: Option<&str>, check: bool) -> Result<bool> {
        let mut checked = !check;
        let mut refusals = 0;
        loop {
            let Some(token) = self.tokens.token() else { return Ok(false) };
            let start = self.storage.read();
            if !start.has_account() {
                return Ok(false);
            }
            let (api, account) = (self.api(&start.server), start.account());
            let keys = match place {
                Some(list) => match start.shared.get(list) {
                    Some(s) => s.keys.clone(),
                    None => return Ok(false),
                },
                None => {
                    let _gate = self.gate();
                    match self.keys_of(&start) {
                        Some(keys) => keys,
                        None => self.make_key(&api, &token, &account)?,
                    }
                }
            };
            let (cursor, sent) = (start.store(place).map_or("", |s| &s.cursor), start.outgoing(place));
            let asked = (start.time)();
            let told = place.filter(|list| start.is_worth_telling(list, &sent));
            let reply = match api.sync(place, &keys, cursor, &sent, Who::Token(&token), !checked && sent.is_empty(), told.is_some()) {
                Err(ApiError::Unauthorized) => {
                    if self.tokens.token().as_deref() == Some(&token) {
                        self.tokens.set_token(None);
                    }
                    return Err(ApiError::Unauthorized);
                }
                Err(ApiError::NeedsKey) if place.is_none() => {
                    self.check_key(&api, &token, &account, &keys)?;
                    refusals += 1;
                    if refusals > 3 {
                        return Err(ApiError::Server(409)); // it says one thing and then another
                    }
                    continue;
                }
                reply => reply?,
            };
            if reply.more && reply.cursor == cursor {
                return Err(ApiError::NotAsterleo); // this would never end
            }
            enum Next {
                Over,
                Again,
                Done,
            }
            let next = self.storage.edit(|db| {
                if db.session != start.session || place.is_none() && self.tokens.secret(&account) != Some(keys.secret) {
                    return Next::Over; // signed out in the meantime
                }
                // Another process has synced while this request was on its way. Its answer is newer, so ask again. Or the shared
                // list has another secret now.
                if db.store(place).is_none_or(|s| s.cursor != cursor) || place.is_some_and(|list| db.shared[list].keys != keys) {
                    return Next::Again;
                }
                db.merge(place, &reply, &sent, &keys);
                db.set_clock(reply.now, asked);
                if let Some(list) = told.filter(|_| sent.iter().all(|(t, row)| reply.accepted.contains_key(&(*t, row.id().to_string())))) {
                    db.set_told(list, asked + start.clock);
                }
                // An edit in the meantime changes the sum, so only quiet moments count.
                if reply.more || db.is_waiting(place) {
                    return Next::Again;
                }
                if place.is_none() {
                    db.settle();
                    if db.is_waiting(None) {
                        return Next::Again;
                    }
                }
                let now = (db.time)();
                let Some(store) = db.store_mut(place) else { return Next::Over };
                if let Some(digest) = &reply.digest {
                    checked = true;
                    store.forget_deletions(&keys, now);
                    if *digest != store.digest(&keys) {
                        store.start_over();
                    }
                }
                if checked && !store.cursor.is_empty() { Next::Done } else { Next::Again }
            });
            match next {
                Next::Over => return Ok(false),
                Next::Again => {}
                Next::Done => return Ok(true),
            }
        }
    }

    /// The server does not accept the key. Ok if it is right after all.
    fn check_key(&self, api: &Api, token: &str, account: &str, keys: &Keys) -> Result<()> {
        let _gate = self.gate();
        let known = api.key(token, None, None)?;
        if known.as_ref() == Some(&keys.check) {
            return Ok(());
        }
        // The server was restored from a copy that is older than the key: the key stays.
        if known.is_none() && api.key(token, Some(&keys.check), None)?.as_ref() == Some(&keys.check) {
            return Ok(());
        }
        // It may have been replaced here while the request was on its way.
        if self.tokens.secret(account) != Some(keys.secret) {
            return Ok(());
        }
        self.tokens.set_secret(None, account);
        Err(ApiError::NeedsKey)
    }

    /// The first device of an account makes the key, any other one needs the recovery code.
    fn make_key(&self, api: &Api, token: &str, account: &str) -> Result<Keys> {
        if !self.makes_keys || api.key(token, None, None)?.is_some() {
            return Err(ApiError::NeedsKey);
        }
        let keys = Keys::random();
        self.tokens.set_secret(Some(&keys.secret), account); // before the request: its answer may get lost
        self.storage.edit(|db| db.set(CODE_SAVED, false));
        if api.key(token, Some(&keys.check), None)?.as_ref() == Some(&keys.check) {
            return Ok(keys);
        }
        self.tokens.set_secret(None, account);
        self.storage.edit(|db| db.set(CODE_SAVED, Value::Null));
        Err(ApiError::NeedsKey)
    }

    /// The user has entered the recovery code. Returns false if it is the code of another account.
    pub fn unlock(&self, keys: &Keys) -> Result<bool> {
        let _gate = self.gate();
        let token = self.tokens.token().ok_or(ApiError::Unauthorized)?;
        let db = self.storage.read();
        let api = self.api(&db.server);
        let known = match api.key(&token, None, None)? {
            None => api.key(&token, Some(&keys.check), None)?,
            known => known,
        };
        if known.as_ref() != Some(&keys.check) {
            return Ok(false);
        }
        self.tokens.set_secret(Some(&keys.secret), &db.account());
        self.storage.edit(|db| {
            db.main.start_over();
            db.set(CODE_SAVED, true);
        });
        Ok(true)
    }

    /// The code is lost and with it everything on the server. What is on this device stays.
    pub fn replace_key(&self) -> Result<()> {
        let _gate = self.gate();
        let token = self.tokens.token().ok_or(ApiError::Unauthorized)?;
        let db = self.storage.read();
        let (api, keys) = (self.api(&db.server), Keys::random());
        let old = api.key(&token, None, None)?;
        self.tokens.set_secret(Some(&keys.secret), &db.account());
        self.storage.edit(|db| {
            db.main.start_over();
            db.set(CODE_SAVED, false);
        });
        let known = api.key(&token, Some(&keys.check), old.as_deref())?;
        if known.as_ref() == Some(&keys.check) { Ok(()) } else { Err(ApiError::NeedsKey) }
    }
}
