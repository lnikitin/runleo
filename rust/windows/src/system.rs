//! What Windows does for the program.

use asterleo_core::Reminder;
use std::path::PathBuf;

#[cfg(windows)]
#[path = "windows.rs"]
mod inside;

#[cfg(not(windows))]
#[path = "elsewhere.rs"]
mod inside;

pub use inside::*;

/// Where the data lives. Automated tests use a folder of their own.
pub fn folder() -> PathBuf {
    std::env::var_os("ASTERLEO_FOLDER").map_or_else(usual_folder, Into::into)
}

/// A reminder with the texts that Windows shows.
#[derive(Clone, PartialEq, Debug)]
pub struct Notice {
    pub reminder: Reminder,
    pub list: String,
}

/// What others have done in a shared list, with the texts that Windows shows. `task` is empty if there is more than one.
#[derive(Clone, PartialEq, Debug)]
pub struct News {
    pub title: String,
    pub body: String,
    pub list: String,
    pub task: String,
}

/// The kind of a file as its name gives it, in capital letters: "PDF"
pub fn kind(name: &str) -> String {
    let kind = name.rsplit_once('.').map_or("", |(_, kind)| kind);
    if (1..=4).contains(&kind.chars().count()) && kind.chars().all(char::is_alphanumeric) { kind.to_uppercase() } else { String::new() }
}

/// Messages of Windows and of other processes
pub enum Heard {
    /// The user has started the program again.
    Show,
    Link(String),
    /// The connector has changed the data.
    Changed,
    /// The computer has slept.
    Awake,
    Quit,
}

/// The number by which Windows knows the window. 0 if it has none.
pub fn handle(window: &slint::WindowHandle) -> isize {
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    match window.window_handle().map(|h| h.as_raw()) {
        Ok(RawWindowHandle::Win32(h)) => h.hwnd.get(),
        _ => 0,
    }
}
