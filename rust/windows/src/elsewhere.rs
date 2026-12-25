//! The program is made for Windows. This is enough to test and to look at it on another system.

use super::Notice;
use runleo_core::TokenStore;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

pub fn usual_folder() -> PathBuf {
    std::env::temp_dir().join("RunLeo")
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

pub fn is_owner() -> bool {
    true
}

pub fn choose_photo(_title: &str) -> Option<PathBuf> {
    None
}

pub fn add_to_claude(_folder: &Path) -> bool {
    true
}

pub fn schedule(_notices: &[Notice]) {}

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

pub fn tokens() -> Arc<dyn TokenStore> {
    Arc::new(Memory::default())
}
