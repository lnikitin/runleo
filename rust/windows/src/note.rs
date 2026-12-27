//! The note of a task: how it is shown, and how it is written with its formatting.

use crate::program::{Program, trimmed};
use crate::system;
use crate::themes;
use crate::*;
use asterleo_core::*;
use slint::{Color, ComponentHandle, Global, StyledText, Timer, TimerMode};
use std::cell::RefCell;
use std::rc::Rc;
use std::time::Duration;

/// The note that is being written
struct Writing {
    task: String,
    /// The note from which the draft has been made
    start: String,
    draft: NoteDraft,
    /// How the next letters will look, if a button has been pressed while nothing was chosen
    typing: Option<u8>,
    /// Where the field stands in the window, and whether it is seen
    place: ([f32; 4], bool),
}

#[derive(Default)]
pub(crate) struct State {
    now: RefCell<Option<Writing>>,
    pause: Timer,
}

/// What the field of Windows tells
pub enum Told {
    /// Its text and the selection, in UTF-16 units
    Typed(String, usize, usize),
    Moved(usize, usize),
    Format(&'static str),
    /// A click with Ctrl on this place
    Follow(usize),
    Leave,
}

// Reading

/// Text for Slint, where nothing that the user has typed is a sign.
fn escaped(text: &str) -> String {
    let mut out = String::new();
    for c in text.chars() {
        if c.is_ascii_punctuation() {
            out.push('\\');
        }
        out.push(if c == ' ' && (out.is_empty() || out.ends_with('\u{a0}')) { '\u{a0}' } else { c });
    }
    out
}

fn markup(line: &NoteLine) -> String {
    let mut out = String::new();
    for s in &line.spans {
        // The signs stand next to an invisible letter: beside punctuation they would be taken for text.
        let bold = s.style & BOLD != 0 || matches!(line.kind, LineKind::Heading | LineKind::Subheading);
        let (mut before, mut after) = (String::new(), String::new());
        for (on, open, close) in [(s.style & UNDERLINE != 0, "<u>", "</u>"), (bold, "**\u{2060}", "\u{2060}**"), (s.style & ITALIC != 0, "*\u{2060}", "\u{2060}*")] {
            if on {
                before.push_str(open);
                after.insert_str(0, close);
            }
        }
        let text = format!("{before}{}{after}", escaped(&s.text));
        let address = s.link.replace(['<', '>', '\\'], "");
        // And two parts side by side, so that the end of one is not taken for a sign of the other.
        if !out.is_empty() {
            out.push('\u{2060}');
        }
        out.push_str(&if address.is_empty() { text } else { format!("[{text}](<{address}>)") });
    }
    out
}

fn styled(markup: &str, plain: &str) -> StyledText {
    StyledText::from_markdown(markup).unwrap_or_else(|_| StyledText::from_plain_text(plain))
}

pub(crate) fn lines(note: &str) -> Vec<NoteText> {
    if note.trim().is_empty() {
        return Vec::new();
    }
    let kinds = |kind| match kind {
        LineKind::Text => 0,
        LineKind::Heading => 1,
        LineKind::Subheading => 2,
        LineKind::Bullet => 3,
        LineKind::Number => 4,
    };
    read_note(note)
        .into_iter()
        .map(|l| NoteText { text: styled(&markup(&l), &l.text()), kind: kinds(l.kind), level: l.level as i32, mark: l.prefix().trim().into(), linked: l.spans.iter().any(|s| !s.link.is_empty()) })
        .collect()
}

/// The categories of a task, each with its color
pub(crate) fn tags(categories: &[String], color: impl Fn(usize) -> Color) -> StyledText {
    let one = |c: &String| {
        let dot = color(category_tone(c));
        format!("<font color=\"#{:02x}{:02x}{:02x}\">●</font>\u{a0}{}", dot.red(), dot.green(), dot.blue(), escaped(c))
    };
    styled(&categories.iter().map(one).collect::<Vec<_>>().join("  "), &categories.join(", "))
}

// Writing

/// A place in a text in UTF-16 units from one in bytes, and back
fn units(text: &str, bytes: i32) -> usize {
    text.char_indices().take_while(|(i, _)| (*i as i32) < bytes).map(|(_, c)| c.len_utf16()).sum()
}

fn bytes(text: &str, units: usize) -> i32 {
    let mut left = units;
    text.chars().take_while(|c| (left > 0).then(|| left = left.saturating_sub(c.len_utf16())).is_some()).map(char::len_utf8).sum::<usize>() as i32
}

impl Program {
    pub(crate) fn is_writing(&self) -> bool {
        self.note.now.borrow().is_some()
    }

    /// Opens the note of the open task to write it.
    pub fn write_note(self: &Rc<Self>) {
        let Some(task) = self.app(|a| a.get_task().to_string()).and_then(|id| self.db().task(&id)) else { return };
        let writing = Writing { task: task.id().into(), start: task.note().into(), draft: NoteDraft::new(task.note()), typing: None, place: Default::default() };
        *self.note.now.borrow_mut() = Some(writing);
        let Some(ui) = self.ui.upgrade() else { return };
        let native = system::open_field(self.is_dark(), &Colors::get(&ui));
        App::get(&ui).set_field_of_windows(native);
        self.show_draft();
        App::get(&ui).set_writing(true);
    }

    pub fn stop_writing(self: &Rc<Self>) {
        if !self.is_writing() {
            return;
        }
        self.save_note();
        self.note.now.take();
        system::close_field();
        self.app(|a| a.set_writing(false));
        self.refresh();
    }

    /// The draft goes to the field and the state of the buttons to the window.
    fn show_draft(&self) {
        let now = self.note.now.borrow();
        let (Some(w), Some(ui)) = (now.as_ref(), self.ui.upgrade()) else { return };
        let (app, style, text) = (App::get(&ui), w.typing.unwrap_or(w.draft.style()), w.draft.text());
        app.set_draft_bold(style & BOLD != 0);
        app.set_draft_italic(style & ITALIC != 0);
        app.set_draft_underline(style & UNDERLINE != 0);
        app.set_draft_linked(!w.draft.link().is_empty());
        app.set_draft_kind(match (w.draft.list(), w.draft.kind()) {
            (Some(LineKind::Bullet), _) => 3,
            (Some(_), _) => 4,
            (_, LineKind::Heading) => 1,
            (_, LineKind::Subheading) => 2,
            _ => 0,
        });
        if app.get_field_of_windows() {
            return system::show_field(&w.draft, style);
        }
        let (from, to) = (bytes(&text, w.draft.from), bytes(&text, w.draft.to));
        if (app.get_draft().as_str(), app.get_draft_from(), app.get_draft_to()) != (&text, from, to) {
            app.set_draft(text.into());
            app.set_draft_from(from);
            app.set_draft_to(to);
            app.set_draft_version(app.get_draft_version() + 1);
        }
    }

    fn change(self: &Rc<Self>, body: impl FnOnce(&mut Writing)) {
        if let Some(w) = &mut *self.note.now.borrow_mut() {
            body(w);
        }
        self.show_draft();
        self.note.pause.start(TimerMode::SingleShot, Duration::from_millis(600), || program::on_screen(Self::save_note));
    }

    fn save_note(self: &Rc<Self>) {
        self.note.pause.stop();
        let saved = self.note.now.borrow_mut().as_mut().and_then(|w| {
            let new = w.draft.note(&w.start);
            (new != w.start).then(|| (w.task.clone(), new.clone(), std::mem::replace(&mut w.start, new)))
        });
        if let Some((task, new, start)) = saved {
            self.edit(|db| db.set_note(&task, &new, &start));
        }
    }

    /// Another device may have changed the note, or deleted the task. What has been typed since then is saved first.
    pub(crate) fn follow_note(self: &Rc<Self>, db: &Database) {
        let Some((task, start)) = self.note.now.borrow().as_ref().map(|w| (w.task.clone(), w.start.clone())) else { return };
        let open = self.app(|a| a.get_task() == task.as_str()).unwrap_or(false);
        let Some(note) = db.task(&task).filter(|_| open).map(|t| t.note().to_string()) else {
            // Not from within the refresh that has noticed it
            return program::on_screen(Self::stop_writing);
        };
        if note != start {
            let followed = self.note.now.borrow_mut().as_mut().is_some_and(|w| {
                let untouched = w.draft.note(&w.start) == w.start;
                if untouched {
                    w.draft.follow(&note);
                    w.start = note;
                }
                untouched
            });
            if followed {
                self.show_draft();
            }
        }
    }

    pub(crate) fn field_told(self: &Rc<Self>, what: Told) {
        match what {
            Told::Typed(text, from, to) => self.change(|w| w.draft.type_text(&text, from, to, w.typing)),
            Told::Moved(from, to) => {
                let moved = self.note.now.borrow_mut().as_mut().is_some_and(|w| {
                    let moved = (w.draft.from, w.draft.to) != (from.min(w.draft.len()), to.min(w.draft.len()));
                    if moved {
                        (w.draft.from, w.draft.to, w.typing) = (from.min(w.draft.len()), to.min(w.draft.len()), None);
                    }
                    moved
                });
                if moved {
                    self.show_draft();
                }
            }
            Told::Format(what) => self.format(what),
            Told::Follow(at) => {
                let address = self.note.now.borrow().as_ref().map(|w| {
                    let mut draft = w.draft.clone();
                    (draft.from, draft.to) = (at.min(draft.len()), at.min(draft.len()));
                    let bare = || draft.addresses().into_iter().find(|a| a.contains(&at)).map(|a| draft.text().encode_utf16().skip(a.start).take(a.len()).collect::<Vec<_>>());
                    let link = draft.link();
                    if link.is_empty() { bare().map(|a| String::from_utf16_lossy(&a)).unwrap_or_default() } else { link }
                });
                self.open_link_of_note(&address.unwrap_or_default());
            }
            Told::Leave => self.stop_writing(),
        }
    }

    fn open_link_of_note(&self, address: &str) {
        let address = if address.starts_with("www.") { format!("https://{address}") } else { address.into() };
        let safe = safe_address(&address);
        if !safe.is_empty() {
            system::open(&safe);
        }
    }

    pub(crate) fn format(self: &Rc<Self>, what: &str) {
        let style = match what {
            "bold" => BOLD,
            "italic" => ITALIC,
            "underline" => UNDERLINE,
            "link" => {
                let old = self.note.now.borrow().as_ref().map(|w| w.draft.link()).unwrap_or_default();
                return self.ask_name("link", "Address of the link", if old.is_empty() { "https://" } else { &old });
            }
            _ => {
                self.change(|w| {
                    w.typing = None;
                    match what {
                        "bullets" => w.draft.toggle_list(Some(LineKind::Bullet)),
                        "numbers" => w.draft.toggle_list(Some(LineKind::Number)),
                        _ => {
                            let kind = if what == "heading" { LineKind::Heading } else { LineKind::Subheading };
                            w.draft.become_kind(if w.draft.kind() == kind { LineKind::Text } else { kind });
                        }
                    }
                });
                return system::focus_field();
            }
        };
        self.change(|w| {
            if w.draft.from < w.draft.to {
                w.draft.toggle(style);
            } else {
                w.typing = Some(w.typing.unwrap_or(w.draft.style()) ^ style);
            }
        });
        system::focus_field();
    }

    /// The address that the user has entered for a link. An empty one takes the link away.
    pub(crate) fn link_given(self: &Rc<Self>, typed: &str) {
        let typed = trimmed(typed, 2000);
        let has_scheme = typed.split_once(':').is_some_and(|(s, _)| !s.is_empty() && s.chars().all(|c| c.is_ascii_alphabetic()));
        let address = safe_address(&if has_scheme { typed.clone() } else { format!("https://{typed}") });
        if typed.is_empty() || !address.is_empty() {
            self.change(|w| w.draft.set_link(&address));
        }
    }

    pub(crate) fn connect_note(self: &Rc<Self>, ui: &MainWindow) {
        let app = App::get(ui);
        macro_rules! on {
            ($name:ident, |$p:ident $(, $a:ident)*| $body:expr) => {{
                let program = Rc::downgrade(self);
                app.$name(move |$($a),*| { if let Some($p) = program.upgrade() { $body; } });
            }};
        }
        on!(on_write_note, |p| p.write_note());
        on!(on_stop_writing, |p| p.stop_writing());
        on!(on_open_link, |p, address| p.open_link_of_note(&address));
        on!(on_draft_typed, |p, text, from, to| {
            p.app(|a| {
                a.set_draft(text.clone());
                a.set_draft_from(from);
                a.set_draft_to(to);
            });
            let (from, to) = (units(&text, from), units(&text, to));
            p.field_told(Told::Typed(text.into(), from, to))
        });
        on!(on_draft_moved, |p, from, to| {
            // While something is typed, the cursor moves before the text is known.
            // And behind a question the field loses its selection, but the user has not moved it.
            if p.app(|a| a.get_panel() != "").unwrap_or(true) {
                return;
            }
            let text = p.app(|a| a.get_draft()).unwrap_or_default();
            if from <= text.len() as i32 && to <= text.len() as i32 && p.app(|a| a.get_draft_from() != from || a.get_draft_to() != to).unwrap_or(false) {
                p.app(|a| {
                    a.set_draft_from(from);
                    a.set_draft_to(to);
                });
                p.field_told(Told::Moved(units(&text, from), units(&text, to)));
            }
        });
        on!(on_format, |p, what| p.format(&what));
        on!(on_place_field, |p, x, y, width, height, seen| p.place_field([x, y, width, height], seen));
    }

    fn place_field(&self, place: [f32; 4], seen: bool) {
        let new = (place, seen);
        let changed = self.note.now.borrow_mut().as_mut().is_some_and(|w| std::mem::replace(&mut w.place, new) != new);
        if let (true, Some(ui)) = (changed, self.ui.upgrade()) {
            let scale = ui.window().scale_factor();
            system::place_field(place.map(|x| (x * scale).round() as i32), seen);
        }
    }
}

/// The color of a category, which can be read on this background
pub(crate) fn tone(dark: bool) -> impl Fn(usize) -> Color {
    move |i| {
        let color = themes::PEOPLE[i];
        if dark { Color::from_rgb_u8((color >> 16) as u8, (color >> 8) as u8, color as u8).brighter(0.4) } else { Color::from_rgb_u8((color >> 16) as u8, (color >> 8) as u8, color as u8) }
    }
}
