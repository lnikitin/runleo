use server::config::Config;
use server::db::Db;
use server::http::{App, serve};
use server::{accounts, log, manage, upkeep};
use std::sync::Arc;

type Failure = Box<dyn std::error::Error>;

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    if let Err(e) = run(&args) {
        eprintln!("{e}");
        std::process::exit(1);
    }
}

fn run(args: &[&str]) -> Result<(), Failure> {
    if let ["help" | "--help" | "-h", ..] = args {
        print!("{}", manage::HELP);
        return Ok(());
    }
    let config = Config::new(|name| std::env::var(name).ok())?;
    if args == ["health"] {
        let port = config.listen.rsplit_once(':').map_or("8080", |(_, p)| p);
        let agent: ureq::Agent = ureq::Agent::config_builder().timeout_global(Some(std::time::Duration::from_secs(5))).proxy(None).build().into();
        agent.get(format!("http://127.0.0.1:{port}/api/health")).call()?;
        return Ok(());
    }
    rights::give_up(&config.db, args.is_empty());
    let folder = config.db.parent().filter(|f| !f.as_os_str().is_empty());
    folder.map_or(Ok(()), std::fs::create_dir_all)?;
    if !args.is_empty() {
        return manage::run(args, &config);
    }
    let blocking = 64; // for the database, passwords and questions to the providers; each has a limit of its own
    tokio::runtime::Builder::new_multi_thread().enable_all().max_blocking_threads(blocking).build()?.block_on(start(Arc::new(config)))
}

async fn start(config: Arc<Config>) -> Result<(), Failure> {
    let stop = stop()?;
    let db = Db::open(&config.db)?;
    // The user from the settings is created on the first start.
    if !config.user.is_empty() && !config.password.is_empty() {
        let c = config.clone();
        let known = db.read(move |t| accounts::find_user(t, &c.user)).await?.is_some();
        if !known {
            if config.password.chars().count() < 8 {
                return Err("RUNLEO_PASSWORD must be at least 8 characters long".into());
            }
            let c = config.clone();
            db.write(move |t| accounts::create_user(t, &c.user, Some(&c.password), None)).await?;
        }
    }
    if config.testing {
        log!("RUNLEO_TEST is set: this server is only for tests");
    }
    let app = Arc::new(App::new(config.clone(), db.clone()));
    tokio::spawn(upkeep::run(db, config.clone()));
    let listener = tokio::net::TcpListener::bind(&config.listen).await.map_err(|e| format!("{}: {e}", config.listen))?;
    log!("RunLeo {} listens on {}", env!("CARGO_PKG_VERSION"), listener.local_addr()?);
    serve(listener, app, stop).await;
    log!("Stopped");
    Ok(())
}

/// Over when the program is asked to end. It listens for that from the call on, not from the first look at the result.
fn stop() -> Result<impl Future<Output = ()>, Failure> {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{SignalKind, signal};
        let (mut term, mut int) = (signal(SignalKind::terminate())?, signal(SignalKind::interrupt())?);
        Ok(async move { tokio::select! { _ = term.recv() => {}, _ = int.recv() => {} } })
    }
    #[cfg(not(unix))]
    Ok(async {
        let _ = tokio::signal::ctrl_c().await;
    })
}

#[cfg(unix)]
mod rights {
    use std::os::unix::fs::{MetadataExt, lchown};
    use std::path::Path;

    /// The container starts as root only to take over a data folder, and goes on without any rights: as the user RUNLEO_UID,
    /// who gets the folder. The commands of the administrator work as the owner of the folder, because new files next to
    /// the database have to belong to them, too. What the program writes is for nobody else to read.
    pub fn give_up(db: &Path, serving: bool) {
        // SAFETY: there is no other thread yet, and none of these calls takes a pointer that is not valid.
        unsafe {
            libc::umask(0o077);
            let mut files = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
            if libc::getrlimit(libc::RLIMIT_NOFILE, &mut files) == 0 {
                // Every open app keeps a connection. macOS has no real upper limit and refuses to go beyond its own.
                files.rlim_cur = files.rlim_max.min(1 << 20);
                libc::setrlimit(libc::RLIMIT_NOFILE, &files);
            }
            if libc::getuid() != 0 {
                return;
            }
        }
        let folder = db.parent().filter(|f| !f.as_os_str().is_empty()).unwrap_or(Path::new("."));
        let wanted = std::env::var("RUNLEO_UID").ok().and_then(|x| x.parse::<u32>().ok()).filter(|_| serving);
        if let Some(uid) = wanted {
            let _ = std::fs::create_dir_all(folder);
            take_over(folder, uid);
        }
        let Some((uid, gid)) = wanted.map(|u| (u, u)).or_else(|| folder.metadata().ok().map(|m| (m.uid(), m.gid()))).filter(|(uid, _)| *uid != 0) else { return };
        // SAFETY: as above
        let gone = unsafe {
            #[cfg(target_os = "linux")]
            {
                libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
                for capability in 0..64 {
                    libc::prctl(libc::PR_CAPBSET_DROP, capability, 0, 0, 0);
                }
            }
            libc::setgroups(0, std::ptr::null()) == 0 && libc::setgid(gid) == 0 && libc::setuid(uid) == 0
        };
        if !gone {
            eprintln!("Giving up the rights of root failed");
            std::process::exit(1);
        }
    }

    fn take_over(path: &Path, uid: u32) {
        let Ok(about) = path.symlink_metadata() else { return };
        if about.uid() != uid || about.gid() != uid {
            if let Err(e) = lchown(path, Some(uid), Some(uid)) {
                eprintln!("{}: {e}", path.display());
            }
        }
        if about.is_dir() {
            for entry in std::fs::read_dir(path).into_iter().flatten().flatten() {
                take_over(&entry.path(), uid);
            }
        }
    }
}

#[cfg(not(unix))]
mod rights {
    pub fn give_up(_: &std::path::Path, _: bool) {}
}
