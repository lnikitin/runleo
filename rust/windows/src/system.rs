//! What Windows does for the program.

use runleo_core::Reminder;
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
    std::env::var_os("RUNLEO_FOLDER").map_or_else(usual_folder, Into::into)
}

/// A reminder with the texts that Windows shows.
#[derive(Clone, PartialEq, Debug)]
pub struct Notice {
    pub reminder: Reminder,
    pub list: String,
}
