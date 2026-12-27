//! SQLite: connections and schema. What users write is in `items` and can be read only on their devices, see `sync`.

use crate::now_ms;
use rusqlite::{Connection, OpenFlags, OptionalExtension, Transaction, TransactionBehavior, params};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::Semaphore;
use tokio::task::spawn_blocking;

pub type Result<T> = rusqlite::Result<T>;

const SCHEMA: &str = "
-- What belongs to one key: the rows of a user, or those of a shared list.
-- key_check tells whether a device has the right key; the key itself never gets here. rev is the number of the last change.
-- copy is set after a restore: the number of the last change that comes from the copy, 0 if nobody knows it.
-- row_count and byte_count: how many rows there are in `items`, and how long their data is.
CREATE TABLE IF NOT EXISTS stores (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    key_check  TEXT,
    rev        INTEGER NOT NULL DEFAULT 0,
    copy       INTEGER,
    row_count  INTEGER NOT NULL DEFAULT 0,
    byte_count INTEGER NOT NULL DEFAULT 0
);

-- password_hash is empty for those who sign in with Google, Microsoft or Apple; email is the address that leads to the account.
CREATE TABLE IF NOT EXISTS users (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    username      TEXT NOT NULL UNIQUE COLLATE NOCASE,
    password_hash TEXT NOT NULL,
    created_at    INTEGER NOT NULL,
    email         TEXT,
    disabled      INTEGER NOT NULL DEFAULT 0,
    store         INTEGER NOT NULL UNIQUE REFERENCES stores(id)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_email ON users(email COLLATE NOCASE);
CREATE TRIGGER IF NOT EXISTS user_gone AFTER DELETE ON users BEGIN DELETE FROM stores WHERE id = old.store; END;

-- refresh_token and client_id let the server withdraw its access to an Apple account when the user deletes theirs.
CREATE TABLE IF NOT EXISTS identities (
    provider      TEXT NOT NULL,
    subject       TEXT NOT NULL,
    user_id       INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at    INTEGER NOT NULL,
    refresh_token TEXT,
    client_id     TEXT,
    PRIMARY KEY (provider, subject)
);
CREATE INDEX IF NOT EXISTS ix_identities_user ON identities(user_id);

CREATE TABLE IF NOT EXISTS tokens (
    token_hash   TEXT PRIMARY KEY,
    user_id      INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_name  TEXT,
    created_at   INTEGER NOT NULL,
    last_used_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_tokens_user ON tokens(user_id);

-- A random mark for the state after every request that changes something. After a restore from a copy the same numbers get other marks.
CREATE TABLE IF NOT EXISTS heads (
    store INTEGER NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    rev   INTEGER NOT NULL,
    tag   TEXT NOT NULL,
    at    INTEGER NOT NULL,
    PRIMARY KEY (store, rev)
);

-- `copy`: this file was made as a copy; `restored`: since when the server has been running on such a copy.
CREATE TABLE IF NOT EXISTS marks (
    name TEXT PRIMARY KEY,
    at   INTEGER NOT NULL
);

-- One row of a store: a task, a list, a deletion mark… The names and the data say nothing about it.
CREATE TABLE IF NOT EXISTS items (
    store INTEGER NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    id    TEXT NOT NULL,
    rev   INTEGER NOT NULL,
    data  TEXT NOT NULL,
    PRIMARY KEY (store, id)
);
CREATE INDEX IF NOT EXISTS ix_items_store_rev ON items(store, rev);

-- A list that several users share, see `spaces`. epoch counts its keys. invite is the hash of a word that only those know who
-- have the key; open says whether it lets in new members and visitors. closed is the time when the owner stopped sharing.
CREATE TABLE IF NOT EXISTS spaces (
    store  INTEGER PRIMARY KEY REFERENCES stores(id) ON DELETE CASCADE,
    name   TEXT NOT NULL UNIQUE,
    epoch  INTEGER NOT NULL,
    invite TEXT NOT NULL,
    open   INTEGER NOT NULL DEFAULT 1,
    closed INTEGER,
    first  INTEGER NOT NULL DEFAULT 0
);

-- Who shares it. member is a name that the device has made up. envelope is the present key, sealed for this member by the member
-- `sealer`. gone is the time when the member was removed: their devices have to hear of it before the entry can go.
CREATE TABLE IF NOT EXISTS members (
    store     INTEGER NOT NULL REFERENCES spaces(store) ON DELETE CASCADE,
    user_id   INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    member    TEXT NOT NULL,
    owner     INTEGER NOT NULL DEFAULT 0,
    joined_at INTEGER NOT NULL,
    envelope  TEXT,
    sealer    TEXT,
    gone      INTEGER,
    PRIMARY KEY (store, user_id)
);
CREATE INDEX IF NOT EXISTS ix_members_user ON members(user_id);

-- Files of tasks, see `files`. The parts are on the disk; have says for each whether it is there. at is when the upload last went on.
CREATE TABLE IF NOT EXISTS files (
    id      TEXT PRIMARY KEY,
    user_id INTEGER NOT NULL,
    size    INTEGER NOT NULL,
    have    TEXT NOT NULL,
    at      INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_files_user ON files(user_id);

-- Which entries need a file, and whose room it takes up. gone is the time since when the entry does not need it any more.
CREATE TABLE IF NOT EXISTS needs (
    store INTEGER NOT NULL REFERENCES stores(id) ON DELETE CASCADE,
    item  TEXT NOT NULL,
    file  TEXT NOT NULL REFERENCES files(id) ON DELETE CASCADE,
    payer INTEGER NOT NULL,
    gone  INTEGER,
    PRIMARY KEY (store, item, file)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS ix_needs_file ON needs(file);
CREATE INDEX IF NOT EXISTS ix_needs_payer ON needs(payer);

-- Files that still have to be erased from the disk
CREATE TABLE IF NOT EXISTS trash (file TEXT PRIMARY KEY) WITHOUT ROWID;
CREATE TRIGGER IF NOT EXISTS file_gone AFTER DELETE ON files BEGIN INSERT OR IGNORE INTO trash VALUES (old.id); END;

-- Users who have something else than the usual: storage is the room for files in bytes.
CREATE TABLE IF NOT EXISTS plans (
    user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    storage INTEGER NOT NULL
);
";

/// Creates what is missing. A database that was put back from a copy finds out about it here.
pub fn prepare(conn: &mut Connection) -> Result<()> {
    let t = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    t.execute_batch(SCHEMA)?;
    if t.execute("DELETE FROM marks WHERE name = 'copy'", [])? > 0 {
        // The devices bring back what is newer than the copy, see `sync`. If it was restored before, too, only the rows that
        // have not changed since the first time count as old.
        t.execute("INSERT OR REPLACE INTO marks (name, at) VALUES ('restored', ?)", [now_ms()])?;
        t.execute("UPDATE stores SET copy = rev WHERE copy IS NULL", [])?;
    }
    t.commit()
}

/// Makes a copy that knows that it is one. It is taken in one go: writers go on in the meantime, and the copy has the state of its beginning.
pub fn copy_to(conn: &Connection, target: &Path) -> Result<()> {
    let mut copy = Connection::open(target)?;
    rusqlite::backup::Backup::new(conn, &mut copy)?.step(-1)?;
    copy.execute("INSERT OR REPLACE INTO marks (name, at) VALUES ('copy', ?)", [now_ms()])?;
    copy.close().map_err(|(_, e)| e)
}

pub fn open(path: &Path) -> Result<Connection> {
    let conn = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_CREATE | OpenFlags::SQLITE_OPEN_NO_MUTEX)?;
    conn.busy_timeout(Duration::from_secs(30))?; // for the commands of the administrator, which run beside the server
    conn.pragma_update(None, "journal_mode", "WAL")?;
    conn.pragma_update(None, "foreign_keys", true)?;
    conn.pragma_update(None, "synchronous", "FULL")?; // an accepted change survives a power failure
    conn.pragma_update(None, "secure_delete", true)?; // overwrite deleted text instead of leaving it in the file
    conn.set_prepared_statement_cache_capacity(64);
    Ok(conn)
}

/// The connections of the running server. Changes are made one after another, in the order in which they came; reading goes on beside them.
pub struct Db {
    path: PathBuf,
    writer: Arc<tokio::sync::Mutex<Connection>>,
    readers: Mutex<Vec<Connection>>,
    seats: Arc<Semaphore>,
}

const READERS: usize = 8;

impl Db {
    pub fn open(path: &Path) -> Result<Arc<Db>> {
        let mut conn = open(path)?;
        prepare(&mut conn)?;
        Ok(Arc::new(Db { path: path.into(), writer: Arc::new(conn.into()), readers: Mutex::default(), seats: Arc::new(Semaphore::new(READERS)) }))
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub async fn read<T: Send + 'static, E: From<rusqlite::Error> + Send + 'static>(self: &Arc<Self>, body: impl FnOnce(&Transaction) -> std::result::Result<T, E> + Send + 'static) -> std::result::Result<T, E> {
        let seat = self.seats.clone().acquire_owned().await.expect("never closed");
        let db = self.clone();
        joined(spawn_blocking(move || {
            let _seat = seat;
            let kept = db.readers.lock().unwrap_or_else(|e| e.into_inner()).pop();
            let mut conn = match kept {
                Some(c) => c,
                None => open(&db.path)?,
            };
            let result = conn.transaction().map_err(E::from).and_then(|t| body(&t));
            db.readers.lock().unwrap_or_else(|e| e.into_inner()).push(conn);
            result
        }))
        .await
    }

    /// Everything that [body] changes is on the disk when this is over, or nothing if it fails.
    pub async fn write<T: Send + 'static, E: From<rusqlite::Error> + Send + 'static>(self: &Arc<Self>, body: impl FnOnce(&Transaction) -> std::result::Result<T, E> + Send + 'static) -> std::result::Result<T, E> {
        self.write_then(body, |x| x).await
    }

    /// [after] gets the result once the changes are saved, even if the device that sent them has hung up in the meantime.
    pub async fn write_then<T: 'static, R: Send + 'static, E: From<rusqlite::Error> + Send + 'static>(
        self: &Arc<Self>, body: impl FnOnce(&Transaction) -> std::result::Result<T, E> + Send + 'static, after: impl FnOnce(T) -> R + Send + 'static,
    ) -> std::result::Result<R, E> {
        let mut conn = self.writer.clone().lock_owned().await;
        joined(spawn_blocking(move || {
            let t = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let result = body(&t)?;
            t.commit()?;
            drop(conn); // the next one may write
            Ok(after(result))
        }))
        .await
    }
}

async fn joined<T>(task: tokio::task::JoinHandle<T>) -> T {
    match task.await {
        Ok(x) => x,
        Err(e) => std::panic::resume_unwind(e.into_panic()),
    }
}

/// The number for the next change in the store. Call mark() at the end of the transaction.
pub fn next_rev(t: &Connection, store: i64) -> Result<i64> {
    t.prepare_cached("UPDATE stores SET rev = rev + 1 WHERE id = ? RETURNING rev")?.query_row([store], |r| r.get(0))
}

/// Marks the state after the changes. Call at the end of the transaction.
pub fn mark(t: &Connection, store: i64) -> Result<()> {
    t.prepare_cached("INSERT INTO heads (store, rev, tag, at) SELECT id, rev, lower(hex(randomblob(4))), ? FROM stores WHERE id = ?")?.execute(params![now_ms(), store])?;
    Ok(())
}

pub fn count(conn: &Connection, sql: &str, values: impl rusqlite::Params) -> Result<i64> {
    Ok(conn.query_row(sql, values, |r| r.get(0)).optional()?.unwrap_or(0))
}
