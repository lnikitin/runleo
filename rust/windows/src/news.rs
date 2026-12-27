//! New versions of the program, and a server that has moved.

use crate::program::{Ask, Program, on_screen};
use crate::system;
use crate::words::{tr, trf};
use asterleo_core::{ApiError, Day, Notice, Update};
use slint::{Timer, TimerMode};
use std::rc::Rc;
use std::thread;
use std::time::Duration;

/// A new version that has been found
#[derive(Default)]
pub(crate) struct State {
    found: Option<Update>,
    /// How much of it is here, in percent
    loaded: Option<u32>,
    timer: Timer,
}

impl Program {
    /// Looks for a new version soon after the start and then once a day. What it finds waits for the user.
    pub(crate) fn look_for_update(self: &Rc<Self>) {
        if self.syncer.service.keys.is_empty() {
            return;
        }
        self.update.borrow().timer.start(TimerMode::Repeated, Duration::from_secs(24 * 3600), || on_screen(|p| p.look_now()));
        Timer::single_shot(Duration::from_secs(20), || on_screen(|p| p.look_now()));
    }

    pub fn look_now(self: &Rc<Self>) {
        let (syncer, is_loading) = (self.syncer.clone(), self.is_loading());
        thread::spawn(move || {
            if !is_loading {
                // The installer that has brought this version
                let _ = std::fs::remove_dir_all(syncer.storage.folder().join("update"));
            }
            if let Some(update) = syncer.find_update(env!("CARGO_PKG_VERSION")) {
                on_screen(move |p| {
                    p.update.borrow_mut().found = Some(update);
                    p.refresh();
                });
            }
        });
    }

    pub(crate) fn update_notice(&self) -> Option<String> {
        let state = self.update.borrow();
        state.found.as_ref()?;
        Some(state.loaded.map_or_else(|| tr("A new version is ready").into(), |n| trf("Loading the new version: {0}%", &[&n])))
    }

    pub(crate) fn is_loading(&self) -> bool {
        self.update.borrow().loaded.is_some()
    }

    /// The user has pressed the notice. False if it is about something else.
    pub(crate) fn act_on_news(self: &Rc<Self>) -> bool {
        let error = self.error.borrow().clone();
        match self.db().notice(error.as_ref(), Day::today()) {
            Some(Notice::Moved(to)) => {
                let text = trf("The server {0} says that it is now at {1}. Agree only if you or its administrator have moved it. Your tasks stay where they are.", &[&self.db().server, &to]);
                self.ask(Ask::MoveTo(to), "Use the new address?", text, "Use the new address");
            }
            None if error.as_ref().is_some_and(|e| *e != ApiError::Offline) || self.update.borrow().found.is_none() => return false,
            _ => self.load_update(),
        }
        true
    }

    /// Loads the new version and starts its installer, which closes this program and opens the new one.
    fn load_update(self: &Rc<Self>) {
        let update = self.update.borrow().found.clone().filter(|_| system::is_installed());
        let Some(update) = update else {
            // Nobody has signed a new version yet, or this program was not installed: then the user does it by hand.
            return system::open(self.syncer.service.stores.get("windows").map_or("https://github.com/lnikitin/runleo/releases/latest", String::as_str));
        };
        if self.is_loading() {
            return;
        }
        self.update.borrow_mut().loaded = Some(0);
        self.refresh();
        let (syncer, folder) = (self.syncer.clone(), self.syncer.storage.folder().join("update"));
        thread::spawn(move || {
            let shown = std::cell::Cell::new(0);
            let ready = syncer.load_update(&update, &folder, |part| {
                let percent = (part * 100.0) as u32;
                if shown.replace(percent) != percent {
                    on_screen(move |p| {
                        p.update.borrow_mut().loaded = Some(percent);
                        p.refresh();
                    });
                }
            });
            on_screen(move |p| {
                p.update.borrow_mut().loaded = None;
                if ready.is_some_and(|file| system::install(&file)) {
                    p.quit();
                } else {
                    p.say(tr("The new version could not be loaded. Please try again later.").into());
                }
                p.refresh();
            });
        });
    }
}
