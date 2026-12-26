//! Users, passwords, device tokens, and limits against guessing.

use crate::db::Result;
use crate::{bytes, hex, now_ms, random, same, sha256};
use base64::Engine;
use base64::engine::general_purpose::STANDARD as BASE64;
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::HashMap;
use std::hash::Hash;
use std::sync::Mutex;
use std::time::{Duration, Instant};

// ---------- Passwords ----------

/// scrypt takes 16 MB and some 40 ms per call, so it runs on a thread for slow work, and only two at a time: see `http`.
const COST: (u8, u32, u32) = (14, 8, 1);

fn scrypt(password: &str, salt: &[u8], (log_n, r, p): (u8, u32, u32), length: usize) -> Option<Vec<u8>> {
    let mut out = vec![0; length];
    scrypt::scrypt(password.as_bytes(), salt, &scrypt::Params::new(log_n, r, p).ok()?, &mut out).ok()?;
    Some(out)
}

pub fn hash_password(password: &str) -> String {
    let (salt, (log_n, r, p)) = (bytes::<16>(), COST);
    let hash = scrypt(password, &salt, COST, 32).expect("the parameters are right");
    format!("scrypt${}${r}${p}${}${}", 1u32 << log_n, BASE64.encode(salt), BASE64.encode(hash))
}

pub fn verify_password(password: &str, stored: &str) -> bool {
    let check = || {
        let parts: Vec<&str> = stored.split('$').collect();
        let ["scrypt", n, r, p, salt, hash] = parts[..] else { return None };
        let (n, hash) = (n.parse::<u32>().ok().filter(|n| n.is_power_of_two())?, BASE64.decode(hash).ok()?);
        Some(same(&scrypt(password, &BASE64.decode(salt).ok()?, (n.ilog2() as u8, r.parse().ok()?, p.parse().ok()?), hash.len())?, &hash))
    };
    check().unwrap_or(false)
}

// ---------- Users ----------

pub struct User {
    pub id: i64,
    pub username: String,
    pub password_hash: String,
    pub disabled: bool,
}

pub fn find_user(conn: &Connection, username: &str) -> Result<Option<User>> {
    conn.prepare_cached("SELECT id, username, password_hash, disabled FROM users WHERE username = ?")?
        .query_row([username], |r| Ok(User { id: r.get(0)?, username: r.get(1)?, password_hash: r.get(2)?, disabled: r.get(3)? }))
        .optional()
}

/// Without a password only sign-in with Google, Microsoft or Apple works.
pub fn create_user(conn: &Connection, username: &str, password: Option<&str>, email: Option<&str>) -> Result<i64> {
    let hash = password.map(hash_password).unwrap_or_default();
    let store: i64 = conn.query_row("INSERT INTO stores DEFAULT VALUES RETURNING id", [], |r| r.get(0))?;
    conn.execute("INSERT INTO users (username, password_hash, email, created_at, store) VALUES (?, ?, ?, ?, ?)", params![username, hash, email, now_ms(), store])?;
    Ok(conn.last_insert_rowid())
}

// ---------- Devices ----------

fn token_hash(token: &str) -> String {
    hex(&sha256(token))
}

/// Only [devices] stay signed in: the ones that have been silent for longest have to go.
pub fn issue_token(conn: &Connection, user: i64, device_name: &str, devices: i64) -> Result<String> {
    let (token, now, name) = (random::<32>(), now_ms(), device_name.chars().take(100).collect::<String>());
    conn.execute("INSERT INTO tokens (token_hash, user_id, device_name, created_at, last_used_at) VALUES (?, ?, ?, ?, ?)", params![token_hash(&token), user, name, now, now])?;
    conn.execute(
        "DELETE FROM tokens WHERE user_id = ?1 AND token_hash NOT IN (SELECT token_hash FROM tokens WHERE user_id = ?1 ORDER BY last_used_at DESC, rowid DESC LIMIT ?2)",
        params![user, devices],
    )?;
    Ok(token)
}

#[derive(Clone, Copy, Debug)]
pub struct Device {
    pub user: i64,
    /// Where the rows of the user are
    pub store: i64,
    /// Nobody has noted for an hour that the device is in use.
    pub unseen: bool,
}

pub fn device(conn: &Connection, token: &str) -> Result<Option<Device>> {
    conn.prepare_cached("SELECT u.id, u.store, t.last_used_at FROM tokens t JOIN users u ON u.id = t.user_id WHERE t.token_hash = ? AND NOT u.disabled")?
        .query_row([token_hash(token)], |r| Ok(Device { user: r.get(0)?, store: r.get(1)?, unseen: r.get::<_, i64>(2)? < now_ms() - 3_600_000 }))
        .optional()
}

pub fn seen(conn: &Connection, token: &str) -> Result<()> {
    conn.execute("UPDATE tokens SET last_used_at = ? WHERE token_hash = ?", params![now_ms(), token_hash(token)])?;
    Ok(())
}

pub fn revoke_token(conn: &Connection, token: &str) -> Result<Option<i64>> {
    conn.query_row("DELETE FROM tokens WHERE token_hash = ? RETURNING user_id", [token_hash(token)], |r| r.get(0)).optional()
}

pub fn sign_out_everywhere(conn: &Connection, user: i64) -> Result<()> {
    conn.execute("DELETE FROM tokens WHERE user_id = ?", [user])?;
    Ok(())
}

// ---------- Limits ----------

/// Protection from guessing: at most N failed attempts per time window.
///
/// An attempt counts from its beginning, so that many at the same moment do not slip through together.
pub struct Throttle {
    failures: usize,
    window: Duration,
    attempts: Mutex<HashMap<String, Vec<Instant>>>,
}

impl Throttle {
    pub fn new(failures: usize, window_s: u64) -> Throttle {
        Throttle { failures, window: Duration::from_secs(window_s), attempts: Mutex::default() }
    }

    /// False if there have been too many.
    pub fn attempt(&self, key: &str) -> bool {
        let mut all = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
        if all.len() > 10_000 {
            all.retain(|_, times| times.last().is_some_and(|t| t.elapsed() < self.window));
        }
        let times = all.entry(key.into()).or_default();
        times.retain(|t| t.elapsed() < self.window);
        let free = times.len() < self.failures;
        if free {
            times.push(Instant::now());
        }
        free
    }

    /// The attempt was not a failure. With [forget] the ones before do not count any more either.
    pub fn succeeded(&self, key: &str, forget: bool) {
        let mut all = self.attempts.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(times) = all.get_mut(key) {
            times.pop();
            if forget || times.is_empty() {
                all.remove(key);
            }
        }
    }
}

/// At most [limit] calls per key within a time window.
pub struct RateLimit<K> {
    limit: u32,
    window: Duration,
    counts: Mutex<(Option<Instant>, HashMap<K, u32>)>,
}

impl<K: Hash + Eq> RateLimit<K> {
    pub fn new(limit: u32, window_s: u64) -> RateLimit<K> {
        RateLimit { limit, window: Duration::from_secs(window_s), counts: Mutex::default() }
    }

    pub fn allow(&self, key: K) -> bool {
        let (begun, counts) = &mut *self.counts.lock().unwrap_or_else(|e| e.into_inner());
        if begun.is_none_or(|b| b.elapsed() >= self.window) {
            *begun = Some(Instant::now());
            counts.clear();
        }
        let n = counts.entry(key).or_insert(0);
        *n = n.saturating_add(1);
        *n <= self.limit
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn passwords() {
        let stored = hash_password("correct horse");
        assert!(stored.starts_with("scrypt$16384$8$1$") && verify_password("correct horse", &stored) && !verify_password("correct hors", &stored));
        // Made by the first server, which was written in Python.
        let old = "scrypt$16384$8$1$AAECAwQFBgcICQoLDA0ODw==$JbN2hANm9NOw4h5BRHZnbjzQ6Jr0QwNWojTOC2WgIbU=";
        assert!(verify_password("correct horse", old));
        for wrong in ["", "x", "scrypt$16384$8$1$x$x", "scrypt$3$8$1$AAEC$AAEC", "scrypt$16384$8$1$AAEC$", "bcrypt$16384$8$1$AAEC$AAEC"] {
            assert!(!verify_password("", wrong) && !verify_password("correct horse", wrong), "{wrong}");
        }
    }

    #[test]
    fn a_success_forgets_failures() {
        let t = Throttle::new(3, 900);
        assert!(t.attempt("a") && t.attempt("a"));
        t.succeeded("a", false);
        assert!(t.attempt("a") && t.attempt("a") && !t.attempt("a") && t.attempt("b"));
        t.succeeded("a", true);
        assert!(t.attempt("a") && t.attempts.lock().unwrap().len() == 2);
    }

    #[test]
    fn a_window_ends() {
        let (t, r) = (Throttle::new(1, 0), RateLimit::new(1, 0));
        assert!(t.attempt("a") && t.attempt("a") && r.allow(1) && r.allow(1));
        let r = RateLimit::new(2, 60);
        assert!(r.allow(1) && r.allow(1) && !r.allow(1) && r.allow(2));
    }
}
