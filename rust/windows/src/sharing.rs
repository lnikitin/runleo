//! Shared lists: the panel with the members and the link, and joining the list of somebody else.

use crate::account::qr;
use crate::program::{Ask, Program, trimmed, update};
use crate::themes::{PEOPLE, hex};
use crate::words::{self, tr, trf};
use crate::*;
use asterleo_core::*;
use serde_json::Value;
use slint::{Global, Model, VecModel};
use std::cell::{Cell, RefCell};
use std::rc::Rc;

/// What the user has to confirm
#[derive(Clone, PartialEq)]
pub(crate) enum Act {
    NewLink,
    Remove(String),
    Stop,
    Leave,
}

#[derive(Default)]
pub(crate) struct State {
    /// The list in the panel
    list: RefCell<String>,
    /// What the server has said about it
    members: RefCell<Option<Members>>,
    link: RefCell<String>,
    /// Whose names were known at that time
    seen: RefCell<Vec<String>>,
    people: Rc<VecModel<Person>>,
    /// Somebody has sent the user a link. Without it, it was damaged. True: the panel has still to come.
    invitation: RefCell<Option<Option<Link>>>,
    waiting: Cell<bool>,
}

/// A member with the letter and the color of their circle
pub(crate) fn person(db: &Database, list: &str, id: &str, name: &str) -> Person {
    let name = words::called(name);
    let letter: String = name.chars().next().map(|c| c.to_uppercase().collect()).unwrap_or_default();
    Person { letter: letter.into(), color: hex(PEOPLE[db.tone(list, id)]), name: name.into(), id: id.into(), ..Person::default() }
}

impl Program {
    /// How the user was called in the last shared list, or something to begin with
    fn own_name(&self) -> String {
        let db = self.db();
        if let Some(name) = db.settings.get("own_name").and_then(Value::as_str) {
            return name.into();
        }
        let (known, (name, host)) = (db.own_name(), db.username.split_once('@').unwrap_or((&db.username, "")));
        if !known.is_empty() || host == "privaterelay.appleid.com" {
            return known;
        }
        let capital = |x: &str| x.chars().next().map(|c| c.to_uppercase().chain(x.chars().skip(1)).collect::<String>()).unwrap_or_default();
        name.split(['.', '_']).map(capital).collect::<Vec<_>>().join(" ")
    }

    pub(crate) fn show_sharing(self: &Rc<Self>, app: &App, db: &Database) {
        let open = app.get_view().strip_prefix("list:").and_then(|id| db.shared_list(id));
        app.set_list_shared(open.is_some());
        app.set_list_foreign(open.as_ref().is_some_and(|id| !db.owns(id)));
        app.set_list_locked(open.as_ref().is_some_and(|id| db.shared[id].locked));
        // They have joined with a link, here or on another device.
        let invited = self.sharing.invitation.borrow().as_ref().and_then(|i| i.as_ref().map(|l| l.list.clone()));
        if let Some(list) = invited.filter(|l| db.shared.get(l).is_some_and(|s| !s.locked) && db.list(l).is_some()) {
            self.sharing.invitation.take();
            if app.get_panel() == "join" {
                app.set_panel("".into());
            }
            return self.show(&format!("list:{list}"));
        }
        if app.get_panel() != "share" {
            return;
        }
        let list = self.sharing.list.borrow().clone();
        if db.list(&list).is_none() {
            return app.set_panel("".into());
        }
        let on = db.shared_list(&list).is_some();
        app.set_share_on(on);
        app.set_share_title(db.list(&list).as_ref().map(words::list).unwrap_or_default().into());
        app.set_share_owned(on && db.owns(&list));
        let (known, names, me) = (self.sharing.members.borrow().clone(), db.people(&list), db.member(&list));
        let everybody: Vec<(String, bool, bool)> = match &known {
            Some(m) => m.people.iter().map(|p| (p.id.clone(), p.is_owner, p.is_me)).collect(),
            None => names.iter().map(|(id, _)| (id.clone(), false, *id == me)).collect(),
        };
        app.set_share_known(known.is_some());
        app.set_share_open(known.as_ref().is_some_and(|m| m.open));
        let people = everybody.into_iter().map(|(id, owner, me)| {
            let name = names.iter().find(|(x, _)| *x == id).map_or("", |(_, n)| n);
            let role = match (me, owner) {
                (true, true) => format!("{}, {}", tr("You"), words::in_phrase(tr("Owner"))),
                (true, false) => tr("You").into(),
                (false, true) => tr("Owner").into(),
                _ => String::new(),
            };
            Person { role: role.into(), me, ..person(&db, &list, &id, name) }
        });
        update(&self.sharing.people, people.collect());
        // Somebody has joined at this moment.
        let (known, now) = (known.is_some(), names.into_iter().map(|(id, _)| id).collect::<Vec<_>>());
        if on && known && !app.get_busy() && *self.sharing.seen.borrow() != now {
            self.sharing.seen.replace(now);
            self.share_work(|_| Ok(()));
        }
    }

    pub(crate) fn open_share(self: &Rc<Self>, list: &str) {
        self.sharing.list.replace(list.into());
        self.sharing.members.take();
        self.app(|a| {
            a.set_error("".into());
            a.set_share_link("".into());
            a.set_link_copied(false);
            a.set_own_name(self.own_name().into());
        });
        self.open_panel("share");
        self.refresh();
        if self.db().shared_list(list).is_some() {
            self.share_work(|_| Ok(()));
        }
    }

    /// Does something with the list in the panel and shows how it is then.
    fn share_work(self: &Rc<Self>, act: impl FnOnce(&Syncer) -> Result<(), ApiError> + Send + 'static) {
        let list = self.sharing.list.borrow().clone();
        let about = list.clone();
        self.work(
            move |s| {
                act(s)?;
                let db = s.storage.read();
                if db.shared_list(&list).is_none() {
                    return Ok(None);
                }
                let members = s.members(&list)?;
                let link = if members.open && db.owns(&list) { s.link(&list)? } else { String::new() };
                Ok(Some((list, members, link)))
            },
            move |p, result: Result<_, ApiError>| {
                // By now something else may be open: with the end of the sharing the panel closes at once.
                let here = p.app(|a| a.get_panel()).is_some_and(|panel| panel == "share") && *p.sharing.list.borrow() == about;
                match result {
                    Ok(Some((list, members, link))) if *p.sharing.list.borrow() == list => {
                        p.app(|a| {
                            a.set_share_qr(if link.is_empty() { slint::Image::default() } else { qr(&link) });
                            a.set_share_link(link.as_str().into());
                        });
                        p.sharing.seen.replace(p.db().people(&list).into_iter().map(|(id, _)| id).collect());
                        p.sharing.link.replace(link);
                        p.sharing.members.replace(Some(members));
                    }
                    Ok(Some(_)) => {}
                    Ok(None) if here => p.open_panel(""),
                    Err(e) if here => p.sharing_failed(&e),
                    Ok(None) | Err(_) => {}
                }
                p.refresh();
            },
        );
    }

    fn sharing_failed(&self, e: &ApiError) {
        self.app(|a| a.set_error(words::sharing_problem(e).into()));
    }

    fn take_name(self: &Rc<Self>) -> Option<String> {
        let name = trimmed(&self.app(|a| a.get_own_name())?, 60);
        if name.is_empty() {
            return None;
        }
        self.edit(|db| db.set("own_name", name.as_str()));
        Some(name)
    }

    fn share_list(self: &Rc<Self>) {
        let (Some(name), list) = (self.take_name(), self.sharing.list.borrow().clone()) else { return };
        self.share_work(move |s| s.share(&list, &name));
    }

    /// The panel comes back with the list as it is then.
    pub(crate) fn sharing_confirmed(self: &Rc<Self>, list: &str, act: Act) {
        if *self.sharing.list.borrow() != list {
            self.sharing.list.replace(list.into());
            self.sharing.members.take();
        }
        self.open_panel("share");
        let (list, owner) = (list.to_string(), self.db().owns(list));
        self.share_work(move |s| match act {
            Act::NewLink => s.remove(&list, &[]),
            Act::Remove(member) => s.remove(&list, &[member]),
            Act::Stop => s.leave(&list, owner),
            Act::Leave => s.leave(&list, false),
        });
    }

    /// A member leaves the list, and the owner deletes it for all.
    pub(crate) fn ask_to_leave(self: &Rc<Self>, list: &str) {
        let db = self.db();
        if db.owns(list) {
            let name = db.list(list).as_ref().map(words::list).unwrap_or_default();
            self.ask(Ask::Shared(list.into(), Act::Leave), "Delete list?", trf("“{0}” and all its tasks will be deleted for all members.", &[&name]), "Delete");
        } else {
            let text = tr("The list disappears from your devices. With a link from the owner you can join again.");
            self.ask(Ask::Shared(list.into(), Act::Leave), "Leave list?", text.into(), "Leave");
        }
    }

    pub(crate) fn rename_me(self: &Rc<Self>, name: &str) {
        let list = self.sharing.list.borrow().clone();
        self.edit(|db| {
            db.set("own_name", name);
            db.set_own_name(&list, name);
        });
        self.open_panel("share");
        self.refresh();
    }

    /// A panel has been closed: the one with the members comes back after a question about them.
    pub(crate) fn sharing_closed(self: &Rc<Self>, panel: &str, naming: bool) {
        match panel {
            "join" => drop(self.sharing.invitation.take()),
            "ask" if !matches!(self.ask.take(), Some(Ask::Shared(_, act)) if act != Act::Leave) => {}
            "name" if !naming => {}
            "ask" | "name" => self.open_panel("share"),
            _ => {}
        }
    }

    // Joining

    /// The user has opened a link to a shared list.
    pub(crate) fn invited(self: &Rc<Self>, link: &str) {
        self.sharing.invitation.replace(Some(Link::find(link)));
        self.sharing.waiting.set(true);
        self.app(|a| {
            // The recovery code and the like come first.
            if !a.get_panel_stays() {
                a.set_panel("".into());
            }
        });
        self.refresh();
    }

    /// As soon as the user is signed in and nothing else is open
    pub(crate) fn open_invitation(self: &Rc<Self>) {
        if !self.sharing.waiting.replace(false) {
            return;
        }
        self.app(|a| {
            a.set_join_name("".into());
            a.set_own_name(self.own_name().into());
        });
        self.open_panel("join");
        self.look();
    }

    fn look(self: &Rc<Self>) {
        let Some(invitation) = self.sharing.invitation.borrow().clone() else { return };
        let Some(link) = invitation else {
            self.app(|a| a.set_error(tr("The link is damaged. Copy it once more as a whole.").into()));
            return;
        };
        self.work(move |s| s.look(&link), |p, result| match result {
            Ok(look) => {
                let people: Vec<&str> = look.people.iter().map(|n| if n.is_empty() { tr("Without a name") } else { n }).collect();
                p.app(|a| {
                    a.set_join_about(format!("{} · {}", words::task_count(look.tasks.len()), people.join(", ")).into());
                    a.set_join_name(look.name.as_str().into());
                });
            }
            Err(e) => p.sharing_failed(&e),
        });
    }

    fn join(self: &Rc<Self>) {
        let (Some(Some(link)), Some(name)) = (self.sharing.invitation.borrow().clone(), self.take_name()) else { return };
        self.work(move |s| s.join(&link, &name), |p, result| {
            if let Err(e) = result {
                p.sharing_failed(&e);
            }
            p.refresh();
        });
    }

    pub(crate) fn connect_sharing(self: &Rc<Self>, ui: &MainWindow) {
        let app = App::get(ui);
        app.set_people(self.sharing.people.clone().into());
        macro_rules! on {
            ($name:ident, |$p:ident $(, $a:ident)*| $body:expr) => {{
                let program = Rc::downgrade(self);
                app.$name(move |$($a),*| { if let Some($p) = program.upgrade() { let _ = $body; } });
            }};
        }
        let ask = |p: &Rc<Program>, act: Act, title: &str, text: &str, yes: &str| {
            let list = p.sharing.list.borrow().clone();
            p.ask(Ask::Shared(list, act), title, tr(text).into(), yes);
        };
        on!(on_open_share, |p, id| p.open_share(id.trim_start_matches("list:")));
        on!(on_share, |p| p.share_list());
        on!(on_copy_link, |p| {
            system::copy(&p.sharing.link.borrow());
            p.app(|a| a.set_link_copied(true))
        });
        on!(on_set_link_works, |p, on| {
            let list = p.sharing.list.borrow().clone();
            p.share_work(move |s| s.set_open(&list, on))
        });
        on!(on_new_link, |p| ask(&p, Act::NewLink, "Make a new link?", "The old link stops working for good. The members stay.", "Create"));
        on!(on_remove_member, |p, id| {
            let list = p.sharing.list.borrow().clone();
            let name = p.sharing.people.iter().find(|x| x.id == id).map(|x| x.name).unwrap_or_default();
            let text = tr("The list disappears from the devices of this member and gets a new link. What they have already seen cannot be taken back.");
            p.ask(Ask::Shared(list, Act::Remove(id.into())), "Remove from list", text.into(), "Remove from list");
            p.app(|a| a.set_ask_title(trf("Remove {0}?", &[&name]).into()))
        });
        on!(on_stop_sharing, |p| ask(&p, Act::Stop, "Stop sharing?", "The list stays with you and disappears from the devices of the other members.", "Stop sharing"));
        on!(on_leave_list, |p| {
            let list = p.sharing.list.borrow().clone();
            p.ask_to_leave(&list)
        });
        on!(on_join, |p| p.join());
        on!(on_look_again, |p| p.look());
    }
}
