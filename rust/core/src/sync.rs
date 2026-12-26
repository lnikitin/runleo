use crate::api::agent;
use crate::{Api, ApiError, Database, Keys, SignIn, Storage};
use serde_json::Value;
use std::sync::{Arc, Mutex};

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
}

type Result<T> = std::result::Result<T, ApiError>;

impl Syncer {
    pub fn new(storage: Storage, tokens: Arc<dyn TokenStore>, makes_keys: bool) -> Syncer {
        Syncer { storage, tokens, agent: agent(), makes_keys, gate: Mutex::new(()) }
    }

    pub fn api(&self, server: &str) -> Api {
        Api::new(server, &self.agent)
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
    }

    /// Sends local changes and takes in those from other devices. Returns when both sides have the same data. It may be
    /// broken off at any point and started again. With `check` the checksums are compared as well, and if they differ, all
    /// rows are compared one by one.
    pub fn sync(&self, check: bool) -> Result<()> {
        let mut reading = false; // from the beginning: first find out what the server has, then send only what it lacks
        let mut checked = !check;
        let mut refusals = 0;
        loop {
            let Some(token) = self.tokens.token() else { return Ok(()) };
            let start = self.storage.read();
            if !start.has_account() {
                return Ok(());
            }
            let (api, account) = (self.api(&start.server), start.account());
            let keys = {
                let _gate = self.gate.lock();
                match self.keys_of(&start) {
                    Some(keys) => keys,
                    None => self.make_key(&api, &token, &account)?,
                }
            };
            reading |= start.cursor.is_empty();
            let sent = if reading { Vec::new() } else { start.outgoing() };
            let asked = (start.time)();
            let reply = match api.sync(&keys, &start.cursor, &sent, &token, !checked && sent.is_empty()) {
                Err(ApiError::Unauthorized) => {
                    if self.tokens.token().as_deref() == Some(&token) {
                        self.tokens.set_token(None);
                    }
                    return Err(ApiError::Unauthorized);
                }
                Err(ApiError::NeedsKey) => {
                    self.check_key(&api, &token, &account, &keys)?;
                    refusals += 1;
                    if refusals > 3 {
                        return Err(ApiError::Server(409)); // it says one thing and then another
                    }
                    continue;
                }
                reply => reply?,
            };
            if reply.more && reply.cursor == start.cursor {
                return Err(ApiError::NotAsterleo); // this would never end
            }
            let done = self.storage.edit(|db| {
                if db.session != start.session || self.tokens.secret(&account) != Some(keys.secret) {
                    return true; // signed out in the meantime
                }
                // Another process has synced while this request was on its way. Its answer is newer, so ask again.
                if db.cursor != start.cursor {
                    return false;
                }
                db.merge_all(&reply, &sent, &keys);
                db.set_clock(reply.now, asked);
                reading = reply.more && (reading || reply.reset);
                // An edit in the meantime changes the sum, so only quiet moments count.
                if reply.more || db.cursor.is_empty() || db.is_waiting() {
                    return false;
                }
                db.settle();
                if db.is_waiting() {
                    return false;
                }
                if let Some(digest) = &reply.digest {
                    checked = true;
                    db.forget_deletions(&keys);
                    if *digest != db.digest(&keys) {
                        db.start_over();
                    }
                }
                checked && !db.cursor.is_empty()
            });
            if done {
                return Ok(());
            }
        }
    }

    /// The server does not accept the key. Ok if it is right after all.
    fn check_key(&self, api: &Api, token: &str, account: &str, keys: &Keys) -> Result<()> {
        let _gate = self.gate.lock();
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
        let _gate = self.gate.lock();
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
            db.start_over();
            db.set(CODE_SAVED, true);
        });
        Ok(true)
    }

    /// The code is lost and with it everything on the server. What is on this device stays.
    pub fn replace_key(&self) -> Result<()> {
        let _gate = self.gate.lock();
        let token = self.tokens.token().ok_or(ApiError::Unauthorized)?;
        let db = self.storage.read();
        let (api, keys) = (self.api(&db.server), Keys::random());
        let old = api.key(&token, None, None)?;
        self.tokens.set_secret(Some(&keys.secret), &db.account());
        self.storage.edit(|db| {
            db.start_over();
            db.set(CODE_SAVED, false);
        });
        let known = api.key(&token, Some(&keys.check), old.as_deref())?;
        if known.as_ref() == Some(&keys.check) { Ok(()) } else { Err(ApiError::NeedsKey) }
    }
}
