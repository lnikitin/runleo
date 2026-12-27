//! Background upkeep: a daily copy of the database and removal of forgotten devices and of files that nobody needs.

use crate::config::{Config, Limits};
use crate::db::{self, Db, Result};
use crate::{date, files, log, now_ms, spaces};
use rusqlite::{Connection, params};
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

const DAY: i64 = 24 * 3600 * 1000;
const DEVICE_LIFE: i64 = 180 * DAY;
const RESTORED: i64 = 30 * DAY; // the devices have this long to bring back what a restored server lacks

pub fn clean(t: &Connection, limits: &Limits) -> Result<()> {
    let heads = limits.heads;
    let old = now_ms() - DEVICE_LIFE;
    t.execute("DELETE FROM tokens WHERE last_used_at < ?", [old])?;
    // A device that comes back later than this reads everything from the beginning.
    t.execute("DELETE FROM heads WHERE at < ? AND rev < (SELECT rev FROM stores WHERE id = store)", [old])?;
    let many: Vec<(i64, i64)> = t
        .prepare("SELECT store, count(*) FROM heads GROUP BY store HAVING count(*) > ?")?
        .query_map([heads], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_>>()?;
    for (store, count) in many {
        t.execute("DELETE FROM heads WHERE store = ?1 AND rev IN (SELECT rev FROM heads WHERE store = ?1 ORDER BY rev LIMIT ?2)", params![store, count - heads])?;
    }
    spaces::clean(t, old)?;
    files::clean(t, &limits.files)?;
    if t.execute("DELETE FROM marks WHERE name = 'restored' AND at < ?", [now_ms() - RESTORED])? > 0 {
        t.execute("UPDATE stores SET copy = NULL", [])?;
    }
    Ok(())
}

/// Makes the copy of the day if there is none yet, and removes the oldest ones.
pub fn back_up(path: &Path, day: &str, keep: usize) -> std::result::Result<(), Box<dyn std::error::Error + Send + Sync>> {
    if keep == 0 {
        return Ok(());
    }
    let folder = path.parent().unwrap_or(Path::new(".")).join("backups");
    std::fs::create_dir_all(&folder)?;
    let target = folder.join(format!("asterleo-{day}.db"));
    if !target.exists() {
        let partial = target.with_extension("tmp");
        let _ = std::fs::remove_file(&partial);
        db::copy_to(&db::open(path)?, &partial)?;
        std::fs::rename(&partial, &target)?;
    }
    let is_copy = |name: &str| name.starts_with("asterleo-") && name.ends_with(".db");
    let mut copies: Vec<_> = std::fs::read_dir(&folder)?.filter_map(|f| Some(f.ok()?.path())).filter(|f| f.file_name().and_then(|n| n.to_str()).is_some_and(is_copy)).collect();
    copies.sort();
    for old in &copies[..copies.len().saturating_sub(keep)] {
        std::fs::remove_file(old)?;
    }
    Ok(())
}

/// Erases the files that have been deleted from the database.
pub async fn sweep(db: &Arc<Db>, config: &Arc<Config>) {
    loop {
        let found = db.read(|t| files::trash(t)).await.unwrap_or_default();
        if found.is_empty() {
            return;
        }
        let root = config.files.clone();
        let erased = tokio::task::spawn_blocking(move || files::erase(&root, found)).await.unwrap_or_default();
        if erased.is_empty() || db.write(move |t| files::erased(t, &erased)).await.is_err() {
            log!("Files that nobody needs could not be erased");
            return;
        }
    }
}

pub async fn run(db: Arc<Db>, config: Arc<Config>) {
    loop {
        let limits = config.limits.clone();
        if let Err(e) = db.write(move |t| clean(t, &limits)).await {
            log!("Cleaning up failed: {e}");
        }
        sweep(&db, &config).await;
        let (path, keep) = (db.path().to_owned(), config.backups);
        if let Ok(Err(e)) = tokio::task::spawn_blocking(move || back_up(&path, &date(now_ms()), keep)).await {
            log!("The daily copy of the database failed: {e}");
        }
        tokio::time::sleep(Duration::from_secs(3600)).await;
    }
}
