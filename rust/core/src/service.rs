//! What may change without a new version of the app: the address of the server, and on Windows the program itself. Both come as a line
//! that the operator has signed with a key that is on no server, so it does not matter who hands it over. `signed` in
//! server/tools/asterleo.py explains the rules, and server/tools/sign.py makes the lines.

use crate::api::fetch;
use crate::rows::RowExt;
use crate::{Api, ApiError, Database, Day, Row, Syncer, random_id};
use base64::prelude::*;
use p256::EncodedPoint;
use p256::ecdsa::{Signature, VerifyingKey, signature::Verifier};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

/// design/service.json: the same for all apps
#[derive(Clone, Default, Debug)]
pub struct Service {
    /// The public halves of the keys that the apps believe. Without one, nothing here ever happens.
    pub keys: Vec<String>,
    /// The last message about a move, so that a new version of the app knows of it from the start
    pub moved: String,
    /// Pages with the last message, for when the server does not answer any more
    pub places: Vec<String>,
    /// The page with the message about the newest version for Windows
    pub update: String,
    /// Where each app is updated by hand
    pub stores: HashMap<String, String>,
}

impl Service {
    pub fn built_in() -> Service {
        let v: Value = serde_json::from_str(include_str!("../../../design/service.json")).unwrap_or_default();
        let text = |v: &Value| v.as_str().unwrap_or_default().to_string();
        let list = |v: &Value| v.as_array().into_iter().flatten().map(text).collect();
        Service { keys: list(&v["keys"]), moved: text(&v["moved"]), places: list(&v["places"]), update: text(&v["update"]), stores: v["stores"].as_object().into_iter().flatten().map(|(k, v)| (k.clone(), text(v))).collect() }
    }
}

/// What is signed in this line for this purpose by one of these keys
fn signed(purpose: &str, line: &str, keys: &[String]) -> Option<Row> {
    let parts: Vec<&str> = line.trim().split('.').collect();
    if line.len() > 10_000 || parts.len() < 2 || parts.iter().any(|p| p.is_empty()) {
        return None;
    }
    let parts: Vec<Vec<u8>> = parts.iter().map(|p| BASE64_URL_SAFE_NO_PAD.decode(p).ok()).collect::<Option<_>>()?;
    let message = [format!("asterleo/{purpose}/1\n").as_bytes(), &parts[0]].concat();
    let is_right = |key: &String| {
        let point: Option<[u8; 64]> = BASE64_URL_SAFE_NO_PAD.decode(key).ok().and_then(|k| k.try_into().ok());
        let key = point.and_then(|p| VerifyingKey::from_encoded_point(&EncodedPoint::from_untagged_bytes(&p.into())).ok());
        key.is_some_and(|key| parts[1..].iter().filter_map(|m| Signature::from_slice(m).ok()).any(|m| key.verify(&message, &m).is_ok()))
    };
    if !keys.iter().any(is_right) {
        return None;
    }
    if let Ok(Value::Object(found)) = serde_json::from_slice(&parts[0]) { Some(found) } else { None }
}

/// https:// with a host and perhaps a port, and nothing else
fn is_address(text: &str) -> bool {
    let Some(rest) = text.strip_prefix("https://") else { return false };
    let (host, port) = rest.split_once(':').unwrap_or((rest, "443"));
    let ends = |c: Option<char>| c.is_some_and(|c| c.is_ascii_lowercase() || c.is_ascii_digit());
    host.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '.' || c == '-') && ends(host.chars().next()) && ends(host.chars().last()) && (1..=5).contains(&port.len()) && port.bytes().all(|b| b.is_ascii_digit())
}

/// Where the server is now for an app whose server is `here`, and the number of this message. `number` is that of the last one that the
/// app has followed: an older message never counts again.
pub fn moved(line: &str, keys: &[String], here: &str, number: i64) -> Option<(String, i64)> {
    let m = signed("moved", line, keys)?;
    let (server, new, old) = (m.get("server")?.as_str()?, m.get("number")?.as_i64()?, m.get("from")?.as_array()?);
    (is_address(server) && new > number && new < 1 << 31 && (server == here || old.iter().any(|x| x == here))).then(|| (server.into(), new))
}

/// A new version of the program for Windows
#[derive(Clone, PartialEq, Debug)]
pub struct Update {
    pub version: String,
    pub address: String,
    pub size: u64,
    pub sha256: String,
}

fn version(text: &str) -> Option<Vec<u32>> {
    let parts: Vec<&str> = text.split('.').collect();
    (parts.len() == 3 && parts.iter().all(|p| (1..=6).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_digit()))).then(|| parts.iter().filter_map(|p| p.parse().ok()).collect())
}

/// The new version if it is newer than `current`. A signed older one is not taken: it may have a hole that has been closed since.
pub fn update(line: &str, keys: &[String], current: &str) -> Option<Update> {
    let u = signed("update", line, keys)?;
    let text = |name: &str| u.get(name).and_then(Value::as_str);
    let found = Update { version: text("version")?.into(), address: text("address")?.into(), size: u.get("size")?.as_u64()?, sha256: text("sha256")?.into() };
    let is_sum = found.sha256.len() == 64 && found.sha256.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
    (version(&found.version)? > version(current)? && found.address.starts_with("https://") && is_sum && (1..200 << 20).contains(&found.size)).then_some(found)
}

/// What the user has to know about the app and its server
#[derive(Clone, PartialEq, Debug)]
pub enum Notice {
    /// It does not sync any more.
    Outdated,
    /// Another device has a newer app, and what it has written cannot be read here.
    Behind,
    /// It syncs until the end of this day.
    Ends(Day),
    /// The user's own server says that it has another address. Nobody has signed that, so the user decides.
    Moved(String),
}

/// How many days before the end the user hears of it
const NOTICE: i32 = 60;

impl Database {
    /// Another device has a newer app.
    pub fn is_behind(&self) -> bool {
        self.main.is_behind() || self.shared.values().any(|s| s.store.is_behind())
    }

    pub fn notice(&self, error: Option<&ApiError>, today: Day) -> Option<Notice> {
        match error {
            Some(ApiError::OldApp) => return Some(Notice::Outdated),
            Some(ApiError::Moved(to)) => {
                let is_known = Api::is_protected(to) && Api::normalize(to) == *to && !to.contains(['?', '#', '@']);
                return Some(if is_known { Notice::Moved(to.clone()) } else { Notice::Outdated });
            }
            _ if self.is_behind() => return Some(Notice::Behind),
            _ => {}
        }
        Day::parse(self.settings.text("ends")).filter(|d| *d <= today + NOTICE).map(Notice::Ends)
    }
}

impl Syncer {
    /// The address of the public service today. Empty if this app is not made for one.
    pub fn public_server(&self) -> String {
        match self.storage.read().settings.get("moved").and_then(|m| m["server"].as_str()) {
            Some(server) if !self.public.is_empty() => server.into(),
            _ => self.public.clone(),
        }
    }

    /// Goes over to another server if the operator says so. False if this message is not for this app.
    pub fn follow(&self, line: &str) -> bool {
        let server = self.storage.read().server.clone();
        let here = if server.is_empty() { self.public_server() } else { server };
        self.follow_from(&here, line).is_some_and(|server| server != here)
    }

    /// The new address of the server at `here`, if the operator has signed this message
    fn follow_from(&self, here: &str, line: &str) -> Option<String> {
        let db = self.storage.read();
        let number = db.settings.get("moved").and_then(|m| m["number"].as_i64()).unwrap_or(0);
        let (server, number) = moved(line, &self.service.keys, here, number)?;
        if db.server == here {
            self.move_to(&server);
        }
        self.storage.edit(|db| db.set("moved", json!({"number": number, "server": server})));
        Some(server)
    }

    /// The server at `here` names another address, and the operator has not signed it. The user knows whether a server of their own has
    /// moved, but not whether that of the public service has: there only a new version of the app helps.
    pub(crate) fn unsigned(&self, here: &str, line: String) -> ApiError {
        if !here.is_empty() && here == self.public_server() { ApiError::OldApp } else { ApiError::Moved(line) }
    }

    /// Asks a server how one can sign in there. It may be at another address by now: then the new one answers.
    pub fn auth_options(&self, server: &str) -> (String, Result<crate::AuthOptions, ApiError>) {
        let here = Api::normalize(server);
        match self.api(&here).auth_options() {
            Err(ApiError::Moved(line)) => match self.follow_from(&here, &line) {
                Some(server) => (server.clone(), self.api(&server).auth_options()),
                None => {
                    let error = self.unsigned(&here, line);
                    (here, Err(error))
                }
            },
            r => (here, r),
        }
    }

    /// The account is at another address from now on. Its key stays the same, and so does everything that is here: if the new server
    /// lacks something, the next sync brings it there.
    pub fn move_to(&self, server: &str) {
        let _gate = self.gate();
        let db = self.storage.read();
        if db.server == server {
            return;
        }
        let mut new = Database::clone(&db);
        new.server = server.into();
        if let Some(secret) = db.has_account().then(|| self.tokens.secret(&db.account())).flatten() {
            self.tokens.set_secret(Some(&secret), &new.account()); // the old one stays: another device may still look for it there
        }
        self.storage.edit(|db| {
            db.server = server.into();
            db.session = random_id(); // what the old server still answers does not count
            db.touched = true;
        });
    }

    /// The server of the public service does not answer. Perhaps it has another address now. None if there is no connection at all.
    pub(crate) fn look_for_server(&self) -> Option<bool> {
        let server = self.storage.read().server.clone();
        if self.service.keys.is_empty() || server.is_empty() || server != self.public_server() {
            return Some(false);
        }
        let mut answered = false;
        for place in &self.service.places {
            if let Some((200, _, text)) = fetch(&self.agent, place, &[], None) {
                answered = true;
                if String::from_utf8_lossy(&text).lines().any(|line| self.follow(line)) {
                    return Some(true);
                }
            }
        }
        answered.then_some(false)
    }

    /// The new version of the program for Windows, if there is one
    pub fn find_update(&self, current: &str) -> Option<Update> {
        if self.service.keys.is_empty() || self.service.update.is_empty() {
            return None;
        }
        let (status, _, text) = fetch(&self.agent, &self.service.update, &[], None)?;
        (status == 200).then(|| String::from_utf8_lossy(&text).lines().find_map(|line| update(line, &self.service.keys, current))).flatten()
    }

    /// Loads the new version into `folder`. What is there in the end is what the operator has signed, down to the last byte.
    pub fn load_update(&self, update: &Update, folder: &Path, progress: impl Fn(f32)) -> Option<PathBuf> {
        let _ = std::fs::remove_dir_all(folder); // an earlier version, or one that has not come in full
        std::fs::create_dir_all(folder).ok()?;
        let (partial, ready) = (folder.join("Asterleo-Setup.tmp"), folder.join(format!("Asterleo-Setup-{}.exe", update.version)));
        let config = self.agent.get(&update.address).config().timeout_global(Some(Duration::from_secs(3600))).build();
        let mut response = config.call().ok().filter(|r| r.status() == 200)?;
        let mut from = response.body_mut().with_config().limit(update.size + 1).reader();
        let (mut to, mut sum, mut size, mut buffer) = (std::fs::File::create(&partial).ok()?, Sha256::new(), 0u64, vec![0; 1 << 16]);
        loop {
            let n = from.read(&mut buffer).ok()?;
            if n == 0 {
                break;
            }
            size += n as u64;
            if size > update.size {
                break;
            }
            sum.update(&buffer[..n]);
            to.write_all(&buffer[..n]).ok()?;
            progress(size as f32 / update.size as f32);
        }
        to.sync_all().ok()?;
        drop(to);
        if size != update.size || crate::keys::hex(&sum.finalize()) != update.sha256 {
            let _ = std::fs::remove_file(&partial);
            return None;
        }
        std::fs::rename(&partial, &ready).ok()?;
        Some(ready)
    }
}
