//! User management from the command line, beside the running server.

use crate::config::Config;
use crate::{accounts, date, db, files, now_ms, spaces, sso, upkeep};
use rusqlite::{Connection, params};
use std::io::{BufRead, IsTerminal, Write};
use std::path::Path;

pub const HELP: &str = "\
The Asterleo server.

  asterleo                       start the server; the settings come from the environment
  asterleo health                ask the running server whether it answers

  asterleo list                  show users
  asterleo stats                 number of users, devices and encrypted rows
  asterleo adduser NAME          create a user with a password
  asterleo passwd NAME           change a password
  asterleo email NAME ADDRESS    let this user sign in with Google, Microsoft or Apple and keep their tasks
  asterleo disable NAME          sign the user out everywhere and block sign-in; tasks are kept
  asterleo enable NAME           undo disable
  asterleo storage NAME MB       room for files of tasks for this user, instead of ASTERLEO_MAX_FILES_MB; - is the usual
  asterleo delete NAME           delete the user with all tasks
  asterleo clean                 erase now what is deleted every hour: files that nobody has needed for 30 days
  asterleo copy FILE             make a copy of the database now
";

type Failure = Box<dyn std::error::Error>;

/// From the keyboard without showing it, or one line from a pipe.
fn ask_password() -> Result<String, Failure> {
    let password = if std::io::stdin().is_terminal() {
        let password = rpassword::prompt_password("Password: ")?;
        if password != rpassword::prompt_password("Repeat: ")? {
            return Err("The passwords do not match".into());
        }
        password
    } else {
        line()?
    };
    if password.chars().count() < 8 { Err("The password must be at least 8 characters long".into()) } else { Ok(password) }
}

fn line() -> Result<String, Failure> {
    let mut line = String::new();
    std::io::stdin().lock().read_line(&mut line)?;
    Ok(line.trim_end_matches(['\r', '\n']).into())
}

fn confirm(question: &str) -> Result<(), Failure> {
    print!("{question} Type yes: ");
    std::io::stdout().flush()?;
    if line()? == "yes" { Ok(()) } else { Err("Cancelled".into()) }
}

fn show_users(conn: &Connection) -> db::Result<()> {
    let mut q = conn.prepare(
        "SELECT username, email, password_hash <> '', disabled, (SELECT group_concat(provider, ', ') FROM identities WHERE user_id = u.id), (SELECT max(last_used_at) FROM tokens WHERE user_id = u.id)
         FROM users u ORDER BY username",
    )?;
    let mut rows = q.query([])?;
    while let Some(r) = rows.next()? {
        let methods: Vec<String> = [r.get::<_, bool>(2)?.then(|| "password".into()), r.get(4)?].into_iter().flatten().collect();
        println!(
            "{}  email: {}  sign-in: {}  last seen: {}{}",
            r.get::<_, String>(0)?,
            r.get::<_, Option<String>>(1)?.unwrap_or("-".into()),
            if methods.is_empty() { "-".into() } else { methods.join(", ") },
            r.get::<_, Option<i64>>(5)?.map_or("never".into(), date),
            if r.get(3)? { "  DISABLED" } else { "" }
        );
    }
    Ok(())
}

fn show_stats(conn: &Connection, path: &Path) -> Result<(), Failure> {
    println!("Users: {}", db::count(conn, "SELECT count(*) FROM users", [])?);
    for days in [1, 7, 30] {
        let since = now_ms() - days * 24 * 3600 * 1000;
        println!(
            "  new in {days} d: {}  active in {days} d: {}",
            db::count(conn, "SELECT count(*) FROM users WHERE created_at > ?", [since])?,
            db::count(conn, "SELECT count(DISTINCT user_id) FROM tokens WHERE last_used_at > ?", [since])?
        );
    }
    println!("Devices: {}", db::count(conn, "SELECT count(*) FROM tokens", [])?);
    println!("Shared lists: {}  their members: {}", db::count(conn, "SELECT count(*) FROM spaces WHERE closed IS NULL", [])?, db::count(conn, "SELECT count(*) FROM members WHERE gone IS NULL", [])?);
    println!("Encrypted rows: {}", db::count(conn, "SELECT count(*) FROM items", [])?);
    println!(
        "Files: {}  {:.1} MB  of them deleted, but kept for 30 days: {}",
        db::count(conn, "SELECT count(*) FROM files", [])?,
        db::count(conn, "SELECT coalesce(sum(size), 0) FROM files", [])? as f64 / 1e6,
        db::count(conn, "SELECT count(*) FROM files f WHERE EXISTS (SELECT 1 FROM needs WHERE file = f.id) AND NOT EXISTS (SELECT 1 FROM needs WHERE file = f.id AND gone IS NULL)", [])?
    );
    println!("Database: {:.1} MB", std::fs::metadata(path)?.len() as f64 / 1e6);
    Ok(())
}

fn erase(conn: &Connection, config: &Config) -> Result<(), Failure> {
    loop {
        let erased = files::erase(&config.files, files::trash(conn)?);
        if erased.is_empty() {
            return Ok(());
        }
        files::erased(conn, &erased)?;
    }
}

pub fn run(args: &[&str], config: &Config) -> Result<(), Failure> {
    let mut conn = db::open(&config.db)?;
    db::prepare(&mut conn)?;
    let (command, name, address) = match *args {
        ["list"] => return Ok(show_users(&conn)?),
        ["stats"] => return show_stats(&conn, &config.db),
        ["clean"] => {
            let t = conn.transaction()?;
            upkeep::clean(&t, &config.limits)?;
            t.commit()?;
            return erase(&conn, config);
        }
        ["copy", file] => {
            if Path::new(file).exists() {
                return Err("This file already exists".into());
            }
            return Ok(db::copy_to(&conn, Path::new(file))?);
        }
        [command @ ("adduser" | "passwd" | "disable" | "enable" | "delete"), name] => (command, name, ""),
        ["email", name, address] if address.contains('@') => ("email", name, address),
        ["storage", name, room] if room == "-" || room.parse::<u32>().is_ok() => ("storage", name, room),
        _ => return Err(HELP.into()),
    };
    let user = accounts::find_user(&conn, name)?;
    if command == "adduser" {
        if user.is_some() {
            return Err("This user already exists".into());
        }
        accounts::create_user(&conn, name, Some(&ask_password()?), None)?;
        println!("Done");
        return Ok(());
    }
    let user = user.ok_or("User not found")?;
    match command {
        "passwd" => {
            let hash = accounts::hash_password(&ask_password()?);
            conn.execute("UPDATE users SET password_hash = ? WHERE id = ?", params![hash, user.id])?;
            accounts::sign_out_everywhere(&conn, user.id)?;
            println!("All devices have been signed out. Sign in on them again.");
        }
        "email" => {
            conn.execute("UPDATE users SET email = ? WHERE id = ?", params![address.trim().to_lowercase(), user.id]).map_err(|e| match e.sqlite_error_code() {
                Some(rusqlite::ErrorCode::ConstraintViolation) => Failure::from("Another user already has this address"),
                _ => e.into(),
            })?;
        }
        "delete" => {
            confirm(&format!("Delete {} and all tasks?", user.username))?;
            let access = sso::access_to_revoke(&conn, user.id)?;
            let t = conn.transaction()?;
            spaces::forget(&t, user.id)?;
            files::forget(&t, user.id)?;
            t.execute("DELETE FROM users WHERE id = ?", [user.id])?;
            t.commit()?;
            erase(&conn, config)?;
            sso::revoke(config, &access);
        }
        "storage" => {
            conn.execute("DELETE FROM plans WHERE user_id = ?", [user.id])?;
            if let Ok(mb) = address.parse::<u32>() {
                conn.execute("INSERT INTO plans (user_id, storage) VALUES (?, ?)", params![user.id, i64::from(mb) << 20])?;
            }
        }
        _ => {
            conn.execute("UPDATE users SET disabled = ? WHERE id = ?", params![command == "disable", user.id])?;
            if command == "disable" {
                accounts::sign_out_everywhere(&conn, user.id)?;
            }
        }
    }
    println!("Done");
    Ok(())
}
