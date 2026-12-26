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
-- key_check tells whether a device has the right key; the key itself never gets here. rev is the number of the last change.
-- copy is set after a restore: the number of the last change that comes from the copy, 0 if nobody knows it.
-- row_count and byte_count: how many rows there are in `items`, and how long their data is.
CREATE TABLE IF NOT EXISTS users (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    username      TEXT NOT NULL UNIQUE COLLATE NOCASE,
    password_hash TEXT NOT NULL,
    created_at    INTEGER NOT NULL,
    email         TEXT,
    disabled      INTEGER NOT NULL DEFAULT 0,
    key_check     TEXT,
    rev           INTEGER NOT NULL DEFAULT 0,
    copy          INTEGER,
    row_count     INTEGER NOT NULL DEFAULT 0,
    byte_count    INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_users_email ON users(email COLLATE NOCASE);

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
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    rev     INTEGER NOT NULL,
    tag     TEXT NOT NULL,
    at      INTEGER NOT NULL,
    PRIMARY KEY (user_id, rev)
);

-- `copy`: this file was made as a copy; `restored`: since when the server has been running on such a copy.
CREATE TABLE IF NOT EXISTS marks (
    name TEXT PRIMARY KEY,
    at   INTEGER NOT NULL
);

-- One row of a user: a task, a list, a deletion mark… The names and the data say nothing about it.
CREATE TABLE IF NOT EXISTS items (
    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id      TEXT NOT NULL,
    rev     INTEGER NOT NULL,
    data    TEXT NOT NULL,
    PRIMARY KEY (user_id, id)
);
CREATE INDEX IF NOT EXISTS ix_items_user_rev ON items(user_id, rev);
";

/// Creates what is missing. A database that was put back from a copy finds out about it here.
pub fn prepare(conn: &mut Connection) -> Result<()> {
    let t = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    t.execute_batch(SCHEMA)?;
    if !t.prepare("SELECT 1 FROM pragma_table_info('users') WHERE name = 'row_count'")?.exists([])? {
        // Made by the first server, which was written in Python.
        t.execute_batch("ALTER TABLE users ADD COLUMN row_count INTEGER NOT NULL DEFAULT 0; ALTER TABLE users ADD COLUMN byte_count INTEGER NOT NULL DEFAULT 0;
            UPDATE users SET (row_count, byte_count) = (SELECT count(*), coalesce(sum(length(data)), 0) FROM items WHERE user_id = users.id);")?;
    }
    if t.execute("DELETE FROM marks WHERE name = 'copy'", [])? > 0 {
        // The devices bring back what is newer than the copy, see `sync`. If it was restored before, too, only the rows that
        // have not changed since the first time count as old.
        t.execute("INSERT OR REPLACE INTO marks (name, at) VALUES ('restored', ?)", [now_ms()])?;
        t.execute("UPDATE users SET copy = rev WHERE copy IS NULL", [])?;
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

/// The number for the next change in the data of the user. Call mark() at the end of the transaction.
pub fn next_rev(t: &Connection, user: i64) -> Result<i64> {
    t.prepare_cached("UPDATE users SET rev = rev + 1 WHERE id = ? RETURNING rev")?.query_row([user], |r| r.get(0))
}

/// Marks the state after the changes. Call at the end of the transaction.
pub fn mark(t: &Connection, user: i64) -> Result<()> {
    t.prepare_cached("INSERT INTO heads (user_id, rev, tag, at) SELECT id, rev, lower(hex(randomblob(4))), ? FROM users WHERE id = ?")?.execute(params![now_ms(), user])?;
    Ok(())
}

pub fn count(conn: &Connection, sql: &str, values: impl rusqlite::Params) -> Result<i64> {
    Ok(conn.query_row(sql, values, |r| r.get(0)).optional()?.unwrap_or(0))
}
