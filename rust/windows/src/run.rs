//! From the start of the process to its end.

use crate::account::PUBLIC_SERVER;
use crate::program::{Program, on_screen};
use crate::system::{self, Heard};
use crate::MainWindow;
use asterleo_core::{Storage, Syncer};
use serde_json::{Value, json};
use slint::winit_030::{EventResult, WinitWindowAccessor, winit::event::WindowEvent};
use slint::{CloseRequestResponse, ComponentHandle, PhysicalPosition, PhysicalSize, Timer, TimerMode};
use std::io::{stdin, stdout};
use std::rc::Rc;
use std::sync::atomic::Ordering;
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

static STARTED: OnceLock<Instant> = OnceLock::new();

pub fn run(args: &[String]) {
    let _ = STARTED.set(Instant::now());
    let folder = system::folder();
    // Any page may open a link. Whatever comes with it is a part of the link and not an option for the program.
    let link = args.first().filter(|a| a.starts_with("asterleo:"));
    let has = |name: &str| link.is_none() && args.iter().any(|a| a == name);
    if has("--mcp") {
        // Only the program itself makes a new key: the user has to write the recovery code down.
        let mut syncer = Syncer::new(Storage::new(&folder), system::tokens(&folder), false);
        syncer.public = PUBLIC_SERVER.into();
        return asterleo_core::serve(&syncer, stdin().lock(), stdout().lock(), || {
            system::tell(&folder, "changed");
        });
    }
    if has("--quit") || has("--uninstall") {
        let until = Instant::now() + Duration::from_secs(5);
        while system::tell(&folder, "quit") && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(50));
        }
        if has("--uninstall") {
            system::unregister();
        }
        return;
    }
    let hidden = has("--minimized");
    if !system::alone(&folder) {
        let message = link.map_or("show", String::as_str);
        let until = Instant::now() + Duration::from_secs(3);
        // The other one may still be starting.
        while !hidden && !system::tell(&folder, message) && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(20));
        }
        return;
    }
    system::register(&folder);
    let mut syncer = Syncer::new(Storage::new(&folder), system::tokens(&folder), true);
    syncer.public = PUBLIC_SERVER.into();
    syncer.follow(&syncer.service.moved); // this version may know of a move that the previous one did not
    Program::hear_others(&mut syncer);
    let syncer = Arc::new(syncer);
    let Ok(ui) = MainWindow::new() else { return };
    let program = Program::start(&ui, syncer);
    program.connect_window(&ui);
    system::listen(&folder, |what| on_screen(move |p| p.hear(&what)));
    // The buttons of a reminder do their work without a window.
    let quiet = link.is_some_and(|l| ["done/", "later/", "tomorrow/"].iter().any(|x| l.starts_with(&format!("asterleo://{x}"))));
    if quiet && !system::autostart() {
        program.leave_when_sent();
    } else if quiet || hidden {
        system::set_tray(true);
    } else {
        program.show_window();
    }
    if let Some(link) = link {
        program.open_link(link);
    }
    let _ = slint::run_event_loop_until_quit();
    system::set_tray(false);
    Program::stop();
}

impl Program {
    fn hear(self: &Rc<Self>, what: &Heard) {
        match what {
            Heard::Show => self.show_window(),
            Heard::Link(link) => {
                self.open_link(link);
                if ["task/", "list/", "share/", "auth", "import", "myday", "planned", "add"].iter().any(|x| link.starts_with(&format!("asterleo://{x}"))) {
                    self.show_window();
                }
            }
            Heard::Changed => self.changed_outside(),
            Heard::Awake => self.reconnect(),
            Heard::Quit => self.quit(),
        }
    }

    pub(crate) fn quit(&self) {
        self.ui.upgrade().inspect(|ui| self.keep_place(ui));
        let _ = slint::quit_event_loop();
    }

    fn connect_window(self: &Rc<Self>, ui: &MainWindow) {
        // The window opens where it was, if there is still a screen.
        if let Some([x, y, width, height, large]) = self.db().settings.get("window").and_then(|w| {
            let numbers: Vec<i32> = w.as_array()?.iter().filter_map(|n| n.as_i64().map(|n| n as i32)).collect();
            <[i32; 5]>::try_from(numbers).ok()
        }) {
            if width >= 200 && height >= 200 && system::is_visible(x, y, width, height) {
                ui.window().set_size(PhysicalSize::new(width as u32, height as u32));
                ui.window().set_position(PhysicalPosition::new(x, y));
            }
            ui.window().set_maximized(large == 1);
        } else if let Some([x, y, width, height]) = system::place(1100, 720) {
            ui.window().set_size(PhysicalSize::new(width as u32, height as u32));
            ui.window().set_position(PhysicalPosition::new(x, y));
        }
        // Files that are dropped on the window go to the task that is open.
        ui.window().on_winit_window_event(|_, event| {
            if let WindowEvent::DroppedFile(path) = event {
                let path = path.clone();
                on_screen(|p| p.add_files(vec![path]));
            }
            EventResult::Propagate
        });
        let program = Rc::downgrade(self);
        ui.window().on_close_requested(move || {
            if let Some(p) = program.upgrade() {
                p.ui.upgrade().inspect(|ui| p.keep_place(ui));
                p.stop_writing();
                system::window_shown(0);
                if system::autostart() {
                    system::set_tray(true);
                } else {
                    p.leave_when_sent();
                }
            }
            CloseRequestResponse::HideWindow
        });
    }

    fn keep_place(&self, ui: &MainWindow) {
        let w = ui.window();
        if !w.is_visible() || w.is_minimized() {
            return;
        }
        let known = self.db().settings.get("window").cloned();
        let (at, size, large) = (w.position(), w.size(), w.is_maximized());
        let place = match (&known, large) {
            // The size before it was maximized stays.
            (Some(Value::Array(old)), true) if old.len() == 5 => json!([old[0], old[1], old[2], old[3], 1]),
            _ => json!([at.x, at.y, size.width, size.height, i32::from(large)]),
        };
        if known.as_ref() != Some(&place) {
            self.syncer.storage.edit(|db| db.set("window", place));
        }
    }

    /// Opens the window or brings it to the front.
    pub fn show_window(self: &Rc<Self>) {
        let Some(ui) = self.ui.upgrade() else { return };
        self.leaving.stop();
        if ui.show().is_err() {
            return;
        }
        ui.window().set_minimized(false);
        system::set_tray(false);
        // The window of the system is there a moment later.
        let program = self.clone();
        Timer::single_shot(Duration::ZERO, move || program.window_is_here());
    }

    pub(crate) fn window_is_here(&self) {
        let Some(ui) = self.ui.upgrade() else { return };
        system::window_shown(system::handle(&ui.window().window_handle()));
        system::set_dark_title(self.is_dark());
        if std::env::var_os("ASTERLEO_MEASURE").is_some() {
            println!("window after {} ms", STARTED.get().map_or(0, |t| t.elapsed().as_millis()));
        }
    }

    /// The window is closed. The process ends when the last changes are on the server, or later if there is no connection.
    fn leave_when_sent(self: &Rc<Self>) {
        let (program, until) = (Rc::downgrade(self), Instant::now() + Duration::from_secs(20));
        self.leaving.start(TimerMode::Repeated, Duration::from_millis(100), move || {
            let Some(p) = program.upgrade() else { return };
            let offline = p.error.borrow().is_some() || p.syncer.tokens.token().is_none();
            let db = p.db();
            // A large file may take some minutes. What is left then goes on at the next start.
            let sent = db.pending() == 0 || offline || Instant::now() > if db.waiting_files() > 0 { until + Duration::from_secs(600) } else { until };
            if sent && p.scheduling.load(Ordering::Relaxed) == 0 {
                let _ = slint::quit_event_loop();
            }
        });
    }

}
