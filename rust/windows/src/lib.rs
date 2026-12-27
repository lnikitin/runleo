//! The program for Windows. Everything but src/windows.rs also runs on other systems, where the tests draw its windows.

slint::include_modules!();

mod account;
#[cfg_attr(not(windows), allow(dead_code))]
mod bundle;
mod news;
pub mod program;
mod run;
mod sharing;
pub mod system;
mod texts;
pub mod themes;
pub mod words;

pub use run::run;
