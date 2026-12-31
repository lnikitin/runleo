//! The program is made for Windows. This is enough to test and to look at it on another system.

use super::{Heard, News, Notice};
use asterleo_core::TokenStore;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

pub fn usual_folder() -> PathBuf {
    std::env::temp_dir().join("Asterleo")
}

/// What the program has asked for, for the tests
pub static ASKED: Mutex<Vec<String>> = Mutex::new(Vec::new());

fn ask(what: String) {
    ASKED.lock().unwrap().push(what);
}

pub fn language() -> String {
    std::env::var("LANG").unwrap_or_default()
}

pub fn device_name() -> String {
    "Computer".into()
}

pub fn open(address: &str) {
    ask(format!("open {address}"));
}

pub fn copy_secret(text: &str) {
    ask(format!("copy {text}"));
}

pub fn copy(text: &str) {
    ask(format!("copy {text}"));
}

pub fn autostart() -> bool {
    false
}

pub fn set_autostart(on: bool) {
    ask(format!("autostart {on}"));
}

pub fn ask_owner(answer: impl FnOnce(bool) + Send + 'static) {
    answer(true);
}

/// What the user will choose, for the tests
pub static CHOSEN: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());

pub fn choose_files(_title: &str, chosen: impl FnOnce(Vec<PathBuf>) + Send + 'static) {
    chosen(std::mem::take(&mut CHOSEN.lock().unwrap()));
}

pub fn open_file(path: &Path) {
    ask(format!("open {}", path.display()));
}

pub fn is_installed() -> bool {
    true
}

pub fn install(setup: &Path) -> bool {
    ask(format!("install {}", setup.display()));
    true
}

pub fn choose_photo(_title: &str, _chosen: impl FnOnce(PathBuf) + Send + 'static) {}

pub fn add_to_claude(_folder: &Path) -> bool {
    true
}

pub fn schedule(_notices: &[Notice], _past: &[String]) -> Result<(), ()> {
    Ok(())
}

/// What the user would have been told, for the tests
pub static ANNOUNCED: Mutex<Vec<News>> = Mutex::new(Vec::new());

pub fn announce(news: &[News]) -> Result<(), ()> {
    ANNOUNCED.lock().map_err(|_| ())?.extend_from_slice(news);
    Ok(())
}

pub fn is_looking() -> bool {
    false
}

pub fn register(_folder: &Path) {}

pub fn unregister() {}

pub fn alone(_folder: &Path) -> bool {
    true
}

pub fn tell(_folder: &Path, _what: &str) -> bool {
    false
}

pub fn listen(_folder: &Path, _heard: impl Fn(Heard) + Send + Sync + 'static) {}

pub fn set_tray(_on: bool) {}

pub fn window_shown(_handle: isize) {}

pub fn set_dark_title(_dark: bool) {}

pub fn is_visible(_x: i32, _y: i32, _width: i32, _height: i32) -> bool {
    true
}

pub fn place(_width: i32, _height: i32) -> Option<[i32; 4]> {
    None
}

#[derive(Default)]
struct Memory(Mutex<(Option<String>, HashMap<String, [u8; 16]>)>);

impl TokenStore for Memory {
    fn token(&self) -> Option<String> {
        self.0.lock().unwrap().0.clone()
    }
    fn set_token(&self, token: Option<&str>) {
        self.0.lock().unwrap().0 = token.map(Into::into);
    }
    fn secret(&self, account: &str) -> Option<[u8; 16]> {
        self.0.lock().unwrap().1.get(account).copied()
    }
    fn set_secret(&self, secret: Option<&[u8; 16]>, account: &str) {
        let known = &mut self.0.lock().unwrap().1;
        match secret {
            Some(s) => known.insert(account.into(), *s),
            None => known.remove(account),
        };
    }
}

pub fn tokens(_folder: &Path) -> Arc<dyn TokenStore> {
    Arc::new(Memory::default())
}

// Slint shows the note while it is written.

pub fn open_field(_dark: bool, _colors: &crate::Colors) -> bool {
    false
}

pub fn place_field(_place: [i32; 4], _seen: bool) {}

pub fn show_field(_draft: &asterleo_core::NoteDraft, _style: u8) {}

pub fn focus_field() {}

pub fn close_field() {}
