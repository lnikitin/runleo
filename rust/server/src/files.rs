//! Files of tasks.
//!
//! A device seals every file with a key of its own and cuts it into parts of 1 MB. The key and the name are in the encrypted row
//! of the task, so all that the server knows is how long a file is and which entries need it.
//!     POST /api/files/ID          {"size": bytes}: makes room, or goes on with an upload that was broken off.
//!                                 Answers {"have": "110…"}, one character for each part: 1 if it is here
//!     PUT  /api/files/ID/N        one part; may be repeated
//!     GET  /api/files/ID/N        for everybody who has an entry that needs the file
//!     POST /api/files/ID/delete   no entry will need the file. Nothing happens if one does
//!     GET  /api/files             {"used", "limit", "file", "task"} in bytes
//!
//! Which files are needed follows from the sync: every entry names its files next to the encrypted data, see `sync::Item`. An
//! entry that is deleted names none. Then the space is free at once, and the file is erased 30 days later, unless the entry has come
//! back in the meantime. When a task moves to another list, its entry there names the same file, so nothing has to be copied.
//!
//! A file counts against the user whose entry needs it, and in a shared list against the one who added it.

use crate::db::Result;
use crate::now_ms;
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::HashMap;
use std::io::Write;
use std::path::{Path, PathBuf};

/// Bytes of a file in one part, and how much longer the part is when it is sealed
pub const PART: i64 = 1 << 20;
pub const SEAL: i64 = 29;
/// Files of one entry
pub const MANY: usize = 1000;

const DAY: i64 = 24 * 3600 * 1000;

#[derive(Clone, Debug)]
pub struct Limits {
    /// Bytes for all files of a user who has no other limit in `plans`; 0 switches files off
    pub user: i64,
    /// Bytes of one file. The apps do not let the files of one task get larger, either.
    pub file: i64,
    /// How long a file stays that nobody needs any more
    pub keep: i64,
}

impl Default for Limits {
    fn default() -> Self {
        Limits { user: 250 << 20, file: 50 << 20, keep: 30 * DAY }
    }
}

/// An upload that has not gone on for so long is given up.
const UNFINISHED: i64 = 7 * DAY;

#[derive(Debug, PartialEq)]
pub enum No {
    TooLarge,
    Full,
    /// Somebody else has a file with this name.
    Taken,
    /// The old content is still being erased.
    Busy,
    Database(rusqlite::Error),
}

impl From<rusqlite::Error> for No {
    fn from(e: rusqlite::Error) -> Self {
        No::Database(e)
    }
}

// ---------- Who needs what ----------

/// An entry that is stored now needs these files and no others. Returns those of them that are not known here.
pub fn need(t: &Connection, store: i64, user: i64, item: &str, files: &[String], now: i64) -> Result<Vec<String>> {
    let old: HashMap<String, bool> = t
        .prepare_cached("SELECT file, gone IS NULL FROM needs WHERE store = ? AND item = ?")?
        .query_map(params![store, item], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_>>()?;
    for (file, _) in old.iter().filter(|(f, needed)| **needed && !files.contains(f)) {
        t.prepare_cached("UPDATE needs SET gone = ? WHERE store = ? AND item = ? AND file = ?")?.execute(params![now, store, item, file])?;
    }
    let mut unknown = Vec::new();
    for file in files {
        match old.get(file) {
            Some(true) => {}
            Some(false) => {
                t.prepare_cached("UPDATE needs SET gone = NULL WHERE store = ? AND item = ? AND file = ?")?.execute(params![store, item, file])?;
            }
            None if !t.prepare_cached("SELECT 1 FROM files WHERE id = ?")?.exists([file])? => unknown.push(file.clone()),
            None if may_read(t, user, file, true)? => {
                // In a shared list whoever added the file pays for it, even if the entry gets another name with the next key.
                t.prepare_cached(
                    "INSERT OR IGNORE INTO needs (store, item, file, payer) VALUES (?1, ?2, ?3, coalesce(
                         (SELECT payer FROM needs WHERE store = ?1 AND file = ?3 AND EXISTS (SELECT 1 FROM spaces WHERE store = ?1) LIMIT 1), ?4))",
                )?
                .execute(params![store, item, file, user])?;
            }
            None => {} // it belongs to others
        }
    }
    Ok(unknown)
}

/// All entries of the store are deleted. With another key they come back under other names.
pub fn need_nothing(t: &Connection, store: i64) -> Result<()> {
    t.execute("UPDATE needs SET gone = ? WHERE store = ? AND gone IS NULL", params![now_ms(), store])?;
    Ok(())
}

/// Somebody has left the shared list. Their files stay there and count against the owner.
pub fn hand_over(t: &Connection, store: i64, user: i64) -> Result<()> {
    t.execute("UPDATE needs SET payer = coalesce((SELECT user_id FROM members WHERE store = ?1 AND owner), payer) WHERE store = ?1 AND payer = ?2", params![store, user])?;
    Ok(())
}

/// Whether the user has added this file or can see an entry that needs it. `lately`: or that has needed it
fn may_read(t: &Connection, user: i64, file: &str, lately: bool) -> Result<bool> {
    t.prepare_cached(
        "SELECT 1 FROM files WHERE id = ?1 AND user_id = ?2
         UNION ALL SELECT 1 FROM needs n WHERE n.file = ?1 AND (n.gone IS NULL OR ?3) AND (
             n.store = (SELECT store FROM users WHERE id = ?2)
             OR EXISTS (SELECT 1 FROM members m JOIN spaces s ON s.store = m.store WHERE m.store = n.store AND m.user_id = ?2 AND m.gone IS NULL AND s.closed IS NULL))",
    )?
    .exists(params![file, user, lately])
}

// ---------- Room ----------

/// What the user may store, and what is taken: by the files that their entries need, and by those that are still on their way.
pub fn usage(t: &Connection, user: i64, limits: &Limits) -> Result<(i64, i64)> {
    let limit = t.query_row("SELECT storage FROM plans WHERE user_id = ?", [user], |r| r.get(0)).optional()?.unwrap_or(limits.user);
    let used = t.query_row(
        "SELECT coalesce(sum(size), 0) FROM files WHERE id IN (
             SELECT file FROM needs WHERE payer = ?1 AND gone IS NULL
             UNION SELECT id FROM files f WHERE user_id = ?1 AND NOT EXISTS (SELECT 1 FROM needs WHERE file = f.id))",
        [user],
        |r| r.get(0),
    )?;
    Ok((used, limit))
}

/// Makes room for a file. Returns which of its parts are here.
pub fn create(t: &Connection, user: i64, id: &str, size: i64, limits: &Limits) -> std::result::Result<String, No> {
    let known: Option<(i64, i64, String)> = t.query_row("SELECT user_id, size, have FROM files WHERE id = ?", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()?;
    if let Some((owner, length, have)) = known {
        if owner != user || length != size {
            return Err(No::Taken);
        }
        t.execute("UPDATE files SET at = ? WHERE id = ?", params![now_ms(), id])?;
        return Ok(have);
    }
    if t.prepare("SELECT 1 FROM trash WHERE file = ?")?.exists([id])? {
        return Err(No::Busy);
    }
    if size > limits.file {
        return Err(No::TooLarge);
    }
    let (used, limit) = usage(t, user, limits)?;
    if used + size > limit {
        return Err(No::Full);
    }
    // What is deleted may take up as much room once more. Beyond that, the oldest goes earlier.
    let deleted: Vec<(String, i64)> = t
        .prepare("SELECT f.id, f.size FROM files f JOIN needs n ON n.file = f.id WHERE n.payer = ? GROUP BY f.id HAVING count(*) = count(n.gone) ORDER BY max(n.gone) DESC, f.id")?
        .query_map([user], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_>>()?;
    let mut room = limit;
    for (file, size) in deleted {
        room -= size;
        if room < 0 {
            t.execute("DELETE FROM files WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM needs WHERE file = ?1 AND gone IS NULL)", [file])?;
        }
    }
    let have = "0".repeat(parts(size) as usize);
    t.execute("INSERT INTO files (id, user_id, size, have, at) VALUES (?, ?, ?, ?, ?)", params![id, user, size, have, now_ms()])?;
    Ok(have)
}

fn parts(size: i64) -> i64 {
    (size + PART - 1) / PART
}

/// How long part `n` has to be, sealed. None if the user has not begun such an upload.
pub fn expected(t: &Connection, user: i64, id: &str, n: i64) -> Result<Option<i64>> {
    let size: Option<i64> = t.query_row("SELECT size FROM files WHERE id = ? AND user_id = ?", params![id, user], |r| r.get(0)).optional()?;
    Ok(size.filter(|s| (0..parts(*s)).contains(&n)).map(|s| (s - n * PART).min(PART) + SEAL))
}

/// Part `n` is on the disk. False if the file has been deleted in the meantime.
pub fn arrived(t: &Connection, id: &str, n: i64) -> Result<bool> {
    Ok(t.execute("UPDATE files SET have = substr(have, 1, ?1) || '1' || substr(have, ?1 + 2), at = ?2 WHERE id = ?3", params![n, now_ms(), id])? > 0)
}

pub fn readable(t: &Connection, user: i64, id: &str) -> Result<bool> {
    may_read(t, user, id, false)
}

/// The user does not need a file that no entry has asked for. If it has arrived completely, it goes like the files of a deleted
/// entry: the task may still come back.
pub fn give_up(t: &Connection, user: i64, id: &str) -> Result<()> {
    t.execute("DELETE FROM files WHERE id = ?1 AND user_id = ?2 AND instr(have, '0') AND NOT EXISTS (SELECT 1 FROM needs WHERE file = ?1)", params![id, user])?;
    t.execute(
        "INSERT INTO needs (store, item, file, payer, gone) SELECT u.store, '', f.id, u.id, ?3 FROM files f JOIN users u ON u.id = f.user_id
         WHERE f.id = ?1 AND u.id = ?2 AND NOT EXISTS (SELECT 1 FROM needs WHERE file = ?1)",
        params![id, user, now_ms()],
    )?;
    Ok(())
}

/// Before an account is deleted: what no shared list needs goes with it.
pub fn forget(t: &Connection, user: i64) -> Result<()> {
    t.execute("DELETE FROM files WHERE user_id = ?1 AND NOT EXISTS (SELECT 1 FROM needs WHERE file = files.id AND store <> (SELECT store FROM users WHERE id = ?1))", [user])?;
    t.execute("DELETE FROM files WHERE id IN (SELECT file FROM needs WHERE store = (SELECT store FROM users WHERE id = ?1)) AND NOT EXISTS (SELECT 1 FROM needs WHERE file = files.id AND store <> (SELECT store FROM users WHERE id = ?1))", [user])?;
    Ok(())
}

pub fn clean(t: &Connection, limits: &Limits) -> Result<()> {
    let now = now_ms();
    t.execute("DELETE FROM files WHERE at < ?1 AND NOT EXISTS (SELECT 1 FROM needs WHERE file = files.id AND (gone IS NULL OR gone >= ?1))", [now - limits.keep])?;
    t.execute("DELETE FROM files WHERE at < ? AND instr(have, '0') AND NOT EXISTS (SELECT 1 FROM needs WHERE file = files.id)", [now - UNFINISHED])?;
    Ok(())
}

// ---------- On the disk ----------

/// The folder with the parts of a file. Not all of them in one folder: some systems get slow with that.
fn folder(root: &Path, id: &str) -> PathBuf {
    root.join(&id[..2]).join(id)
}

/// It is there completely or not at all, whatever happens in the meantime.
pub fn write(root: &Path, id: &str, n: i64, data: &[u8]) -> std::io::Result<()> {
    let folder = folder(root, id);
    std::fs::create_dir_all(&folder)?;
    let partial = folder.join(format!("{n}-{}.tmp", crate::random::<8>()));
    let done = (|| {
        let mut file = std::fs::File::create(&partial)?;
        file.write_all(data)?;
        file.sync_all()?;
        std::fs::rename(&partial, folder.join(n.to_string()))
    })();
    if done.is_err() {
        let _ = std::fs::remove_file(&partial);
    }
    done
}

pub fn read(root: &Path, id: &str, n: i64) -> std::io::Result<Vec<u8>> {
    std::fs::read(folder(root, id).join(n.to_string()))
}

/// The size of a file that is here although the database does not know it: the database was put back from a copy.
pub fn found(root: &Path, id: &str) -> Option<i64> {
    let mut size = 0;
    for n in 0.. {
        let Ok(about) = std::fs::metadata(folder(root, id).join(n.to_string())) else { break };
        if size % PART != 0 {
            return None;
        }
        size += (about.len() as i64 - SEAL).max(0);
    }
    (size > 0).then_some(size)
}

/// `item` needs a file that was found on the disk.
pub fn take_back(t: &Connection, store: i64, user: i64, item: &str, id: &str, size: i64) -> Result<()> {
    if t.prepare("SELECT 1 FROM items WHERE store = ? AND id = ?")?.exists(params![store, item])? {
        t.execute("INSERT OR IGNORE INTO files (id, user_id, size, have, at) VALUES (?, ?, ?, ?, ?)", params![id, user, size, "1".repeat(parts(size) as usize), now_ms()])?;
        t.execute("INSERT OR IGNORE INTO needs (store, item, file, payer) SELECT ?1, ?2, ?3, ?4 WHERE EXISTS (SELECT 1 FROM files WHERE id = ?3 AND user_id = ?4)", params![store, item, id, user])?;
    }
    Ok(())
}

/// Files that have been deleted from the database
pub fn trash(t: &Connection) -> Result<Vec<String>> {
    t.prepare("SELECT file FROM trash LIMIT 1000")?.query_map([], |r| r.get(0))?.collect()
}

/// Erases them. Returns those that are gone now.
pub fn erase(root: &Path, files: Vec<String>) -> Vec<String> {
    let gone = |id: &String| match std::fs::remove_dir_all(folder(root, id)) {
        Ok(()) => true,
        Err(e) => e.kind() == std::io::ErrorKind::NotFound,
    };
    files.into_iter().filter(gone).collect()
}

pub fn erased(t: &Connection, files: &[String]) -> Result<()> {
    for id in files {
        t.prepare_cached("DELETE FROM trash WHERE file = ?")?.execute([id])?;
    }
    Ok(())
}
