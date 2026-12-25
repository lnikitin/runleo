//! The program for Windows. Everything but src/system.rs also runs on other systems, where the tests draw its windows.

slint::include_modules!();

mod account;
pub mod program;
pub mod system;
mod texts;
pub mod themes;
pub mod words;
