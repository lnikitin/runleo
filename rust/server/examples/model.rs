//! The rules of the sync without a network, for server/tests/test_model.py: reads one JSON request per line and answers each.

use rusqlite::Connection;
use serde_json::{Value, json};
use server::db;
use server::sync::{Item, Limits, Outcome, Request, key, sync};
use std::io::{BufRead, Write};
use std::path::Path;

fn main() {
    let mut conn = Connection::open_in_memory().unwrap();
    let (mut copy, mut limits) = (Vec::<u8>::new(), Limits::default());
    let mut out = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let r: Value = serde_json::from_str(&line.unwrap()).unwrap();
        let answer = match r["do"].as_str().unwrap() {
            "new" => {
                conn = Connection::open_in_memory().unwrap();
                db::prepare(&mut conn).unwrap();
                conn.execute("INSERT INTO users (id, username, password_hash, created_at) VALUES (1, 'u', '', 0)", []).unwrap();
                key(&conn, 1, Some("k"), None).unwrap();
                limits.page = r["page"].as_u64().unwrap() as usize;
                json!({})
            }
            "sync" => {
                let items = r["items"].as_array().unwrap().iter().map(|x| Item { id: x[0].as_str().unwrap().into(), rev: x[1].as_i64().unwrap(), data: x[2].as_str().unwrap().into() }).collect();
                let request = Request { key: "k".into(), cursor: r["cursor"].as_str().unwrap().into(), items, check: false };
                let now = r["now"].as_i64().unwrap();
                let t = conn.transaction().unwrap();
                // The server tries without writing first, too.
                let outcome = match sync(&t, 1, &request, &limits, now, false).unwrap() {
                    Outcome::NeedsWriting => sync(&t, 1, &request, &limits, now, true).unwrap(),
                    done => done,
                };
                t.commit().unwrap();
                let Outcome::Done(reply) = outcome else { panic!("no answer") };
                let real: (i64, i64) = conn.query_row("SELECT count(*), coalesce(sum(length(CAST(data AS BLOB))), 0) FROM items", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
                assert_eq!(real, conn.query_row("SELECT row_count, byte_count FROM users", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap(), "the sums of the account");
                serde_json::to_value(&reply).unwrap()
            }
            "backup" => {
                let file = std::env::temp_dir().join(format!("asterleo-model-{}.db", std::process::id()));
                let _ = std::fs::remove_file(&file);
                db::copy_to(&conn, &file).unwrap();
                copy = std::fs::read(&file).unwrap();
                std::fs::remove_file(&file).unwrap();
                json!({})
            }
            "restore" => {
                let file = std::env::temp_dir().join(format!("asterleo-model-{}.db", std::process::id()));
                std::fs::write(&file, &copy).unwrap();
                conn = restore(&file, r["marked"].as_bool().unwrap());
                std::fs::remove_file(&file).unwrap();
                json!({})
            }
            other => panic!("{other}"),
        };
        writeln!(out, "{answer}").unwrap();
        out.flush().unwrap();
    }
}

/// Not [marked]: the copy was made by other means and does not know that it is one.
fn restore(file: &Path, marked: bool) -> Connection {
    let source = Connection::open(file).unwrap();
    if !marked {
        source.execute("DELETE FROM marks WHERE name = 'copy'", []).unwrap();
    }
    let mut conn = Connection::open_in_memory().unwrap();
    rusqlite::backup::Backup::new(&source, &mut conn).unwrap().step(-1).unwrap();
    db::prepare(&mut conn).unwrap();
    conn
}
