//! Data, encryption, sync and rules of Asterleo without any interface, for the program for Windows and the web version.
//! server/tools/asterleo.py has the same rules and explains them; tests/rules.json and tests/histories.json check that all
//! cores agree.

mod activity;
mod api;
mod choices;
mod connector;
mod database;
mod day;
mod draft;
mod entities;
mod files;
mod import;
mod keys;
mod live;
mod marks;
mod notes;
mod queries;
mod recurrence;
mod rows;
mod service;
mod shared;
mod sharing;
mod storage;
mod store;
mod sync;
#[cfg(test)]
mod tests;

pub use activity::{Activity, Deed, Known};
pub use api::{Api, ApiError, AuthOptions, SignIn};
pub use choices::{Habit, category_tone};
pub use connector::{Access, answer, serve};
pub use database::{Database, NewTask};
pub use day::{Day, Moment, now};
pub use draft::{Ink, NoteDraft};
pub use entities::{Entity, ListGroup, Sort, Step, TaskItem, TaskList, View};
pub use files::{Attachment, NoRoom, Room, Upload, file_name, size_text};
pub use import::{Brought, ImportError, MicrosoftToDo, TodoAccess, TodoData, convert};
pub use keys::{Keys, random_id, secret_text, sha256, url_safe};
pub use live::Live;
pub use marks::{BOLD, ITALIC, LineKind, NoteLine, Span, UNDERLINE, edited_note, note_of_page, plain_note, read_note, safe_address, with_links, write_note};
pub use notes::{join_text, merge_text};
pub use queries::{Found, Reminder, Suggestions, mention, tones};
pub use recurrence::{Frequency, Recurrence};
pub use rows::{Row, merge, same, same_rows};
pub use service::{Notice, Service, Update, moved, update};
pub use shared::{Link, Shared};
pub use storage::Storage;
pub use store::{Reply, RowId, Store, Table};
pub use sharing::{Look, Member, Members};
pub use sync::{CODE_SAVED, Syncer, TokenStore};
