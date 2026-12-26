use crate::{Database, Moment};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::SystemTime;

/// The data file. The program and the connector for Claude run in separate processes and both of them edit the file, so
/// every change is made on the latest version of it under a lock.
pub struct Storage {
    folder: PathBuf,
    time: Option<Arc<dyn Fn() -> Moment + Send + Sync>>,
    known: Mutex<Known>,
}

#[derive(Default)]
struct Known {
    db: Arc<Database>,
    stamp: Option<(SystemTime, u64)>,
}

impl Storage {
    pub fn new(folder: impl Into<PathBuf>) -> Storage {
        Self::with_clock(folder, None)
    }

    /// `time` is the clock of the device in tests.
    #[doc(hidden)]
    pub fn with_clock(folder: impl Into<PathBuf>, time: Option<Arc<dyn Fn() -> Moment + Send + Sync>>) -> Storage {
        let folder = folder.into();
        let _ = fs::create_dir_all(&folder);
        Storage { folder, time, known: Mutex::default() }
    }

    pub fn folder(&self) -> &Path {
        &self.folder
    }

    fn file(&self) -> PathBuf {
        self.folder.join("asterleo.json")
    }

    fn lock(&self) -> (MutexGuard<'_, Known>, Option<File>) {
        let known = self.known.lock().unwrap_or_else(|e| e.into_inner());
        let file = OpenOptions::new().create(true).write(true).truncate(false).open(self.folder.join("asterleo.lock")).ok();
        let locked = file.as_ref().is_some_and(|f| f.lock().is_ok());
        (known, file.filter(|_| locked))
    }

    fn stamp(&self) -> Option<(SystemTime, u64)> {
        let about = fs::metadata(self.file()).ok()?;
        Some((about.modified().ok()?, about.len()))
    }

    fn load(&self, known: &mut Known) {
        let stamp = self.stamp();
        if stamp.is_some() && stamp == known.stamp {
            return;
        }
        // If the file is damaged (the power went off, for example), the previous copy is used.
        let files = [self.file(), self.folder.join("asterleo.json.bak")];
        let mut db = files.iter().find_map(|f| Database::parse(&fs::read(f).ok()?)).unwrap_or_default();
        if let Some(time) = &self.time {
            db.time = time.clone();
        }
        *known = Known { db: Arc::new(db), stamp };
    }

    pub fn read(&self) -> Arc<Database> {
        let (mut known, _file) = self.lock();
        self.load(&mut known);
        known.db.clone()
    }

    /// Runs `body` on the latest data and saves the result if it has changed.
    pub fn edit<T>(&self, body: impl FnOnce(&mut Database) -> T) -> T {
        let (mut known, _file) = self.lock();
        self.load(&mut known);
        let db = Arc::make_mut(&mut known.db);
        db.touched = false;
        let result = body(db);
        if known.db.touched {
            // If the disk is full, the change stays in memory, and the next one tries again.
            known.stamp = self.save(&known.db).ok().and_then(|()| self.stamp()).or(known.stamp);
        }
        result
    }

    fn save(&self, db: &Database) -> io::Result<()> {
        let (file, temporary, spare) = (self.file(), self.folder.join("asterleo.json.tmp"), self.folder.join("asterleo.json.bak"));
        let mut out = File::create(&temporary)?;
        out.write_all(&db.data())?;
        out.sync_all()?; // Without this the file may be empty after a power failure.
        drop(out);
        let _ = fs::remove_file(&spare);
        let _ = fs::hard_link(&file, &spare);
        fs::rename(&temporary, &file)
    }
}
