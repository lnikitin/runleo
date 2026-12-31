//! Signing in, the recovery code, the import and the settings of the connector.

use crate::program::{Ask, CODE_LATER, Program, on_screen};
use crate::words::{self, tr, trf};
use crate::*;
use asterleo_core::*;
use serde_json::Value;
use slint::{Global, ModelRc, Rgb8Pixel, SharedPixelBuffer, VecModel};
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

/// Address of the public service, set when the program is built. Empty in builds for self-hosting.
pub(crate) const PUBLIC_SERVER: &str = match option_env!("ASTERLEO_SERVER") {
    Some(server) => server,
    None => "",
};

/// What a browser has been opened for. The answer comes as a link.
struct Journey {
    state: String,
    verifier: String,
    /// The app registration at Microsoft, for the import
    todo: Option<TodoAccess>,
}

#[derive(Default)]
pub(crate) struct State {
    pub offline_since: Cell<bool>,
    /// A panel is shown that the user cannot close.
    forced: Cell<bool>,
    options: RefCell<Option<AuthOptions>>,
    with_password: Cell<bool>,
    own_server: Cell<bool>,
    prepared: Cell<bool>,
    journey: RefCell<Option<Journey>>,
    todo: RefCell<Option<TodoAccess>>,
    going_on: RefCell<Option<Arc<AtomicBool>>>,
    brought: RefCell<Option<(TodoData, Brought, usize)>>,
}

impl Program {
    /// What comes before the tasks: signing in, the recovery code, the first sync.
    pub(crate) fn show_stage(self: &Rc<Self>, app: &App, db: &Database) {
        let error = self.error.borrow().clone();
        let keys = self.syncer.keys();
        let flag = |name: &str| db.settings.get(name).and_then(Value::as_bool);
        let has_token = self.syncer.tokens.token().is_some();
        let needed = if !db.has_account() || !has_token && db.default_list().is_none() {
            "sign-in"
        } else if keys.is_some() && flag(CODE_SAVED) == Some(false) && flag(CODE_LATER) != Some(true) {
            "code"
        } else if db.default_list().is_some() {
            ""
        } else if error == Some(ApiError::NeedsKey) {
            "enter-code"
        } else {
            "first-sync"
        };
        if !needed.is_empty() {
            if app.get_panel() != needed && app.get_panel() != "ask" {
                if needed == "sign-in" {
                    self.prepare_sign_in(app, db);
                } else {
                    app.set_error("".into());
                }
                app.set_panel(needed.into());
            }
            self.account.forced.set(true);
            app.set_code_is_new(needed == "code");
        } else if self.account.forced.replace(false) && app.get_panel() != "ask" {
            app.set_panel("".into());
            app.set_code_is_new(false);
        }
        if needed.is_empty() && app.get_panel().is_empty() {
            self.open_invitation();
        }
        app.set_panel_stays(!needed.is_empty() && app.get_panel() != "ask");
        if needed == "first-sync" {
            app.set_error(error.as_ref().map(words::problem).unwrap_or_default().into());
        }
        if let Some(keys) = keys.filter(|_| app.get_panel() == "code") {
            self.show_keys(app, &keys);
        }

        let news = db.notice(error.as_ref(), Day::today()).filter(|_| has_token);
        let update = self.update_notice();
        let notice = match &error {
            _ if !has_token => tr("Sign in again to sync").into(),
            _ if news.is_some() => match news.as_ref().unwrap() {
                Notice::Outdated => words::problem(&ApiError::OldApp),
                Notice::Behind => tr("Some tasks were changed in a newer version of Asterleo. Update the app to see the changes.").into(),
                Notice::Ends(day) => trf("This version of the app will stop syncing after {0}. Update it in time.", &[&words::date(*day)]),
                Notice::Moved(to) => trf("Your server is now at another address: {0}", &[to]),
            },
            Some(e) => words::problem(e),
            None if update.is_some() => update.clone().unwrap(),
            None if flag(CODE_SAVED) == Some(false) => tr("Save the recovery code: without it you may lose your tasks").into(),
            None => String::new(),
        };
        app.set_notice_is_key(has_token && error.is_none() && news.is_none() && update.is_none());
        let is_update = has_token && (update.is_some() && error.is_none() || news.is_some());
        app.set_notice_is_update(is_update);
        app.set_notice_action(match &news {
            _ if !is_update || self.is_loading() => "",
            Some(Notice::Moved(_)) => tr("Use the new address"),
            _ => tr("Update"),
        }.into());
        app.set_notice_details(if notice.is_empty() || db.pending() == 0 { "".into() } else { trf("Waiting to be sent: {0}", &[&db.pending()]).into() });
        app.set_notice(notice.into());
        app.set_account(if db.username.ends_with("@privaterelay.appleid.com") { tr("Apple account").into() } else { db.username.as_str().into() });
        app.set_host(db.server.split("://").last().unwrap_or("").into());
        app.set_has_terms(flag("terms") == Some(true));
        let access = Access::load(self.syncer.storage.folder());
        app.set_connector(access.enabled);
        app.set_connector_lists(ModelRc::new(VecModel::from(db.lists().iter().map(|l| Choice { id: l.id().into(), title: words::list(l).into() }).collect::<Vec<_>>())));
        app.set_connector_chosen(ModelRc::new(VecModel::from(db.lists().iter().map(|l| access.sees(l.id())).collect::<Vec<_>>())));
    }

    fn show_keys(&self, app: &App, keys: &Keys) {
        app.set_code(keys.recovery_code().into());
        app.set_qr(qr(&keys.qr_text()));
    }

    /// Runs outside the thread of the interface; [then] gets the result back in it.
    pub(crate) fn work<T: Send + 'static>(self: &Rc<Self>, body: impl FnOnce(&Syncer) -> T + Send + 'static, then: impl FnOnce(&Rc<Program>, T) + Send + 'static) {
        self.app(|a| {
            a.set_busy(true);
            a.set_error("".into());
        });
        let syncer = self.syncer.clone();
        thread::spawn(move || {
            let result = body(&syncer);
            on_screen(move |p| {
                p.app(|a| a.set_busy(false));
                then(p, result);
            });
        });
    }

    fn fail(&self, e: &ApiError) {
        self.app(|a| a.set_error(words::problem(e).into()));
    }

    // Signing in

    fn prepare_sign_in(self: &Rc<Self>, app: &App, db: &Database) {
        app.set_password("".into());
        app.set_error("".into());
        if self.account.prepared.replace(true) {
            return self.show_sign_in(app);
        }
        let public = self.syncer.public_server();
        let server = if db.server.is_empty() { &public } else { &db.server };
        app.set_server(server.into());
        app.set_username(db.username.as_str().into());
        app.set_has_public_server(!public.is_empty());
        self.account.own_server.set(public.is_empty() || *server != public);
        self.show_sign_in(app);
        if !server.is_empty() {
            self.connect();
        }
    }

    fn show_sign_in(&self, app: &App) {
        let options = self.account.options.borrow();
        let has = |name: &str| options.as_ref().is_some_and(|o| o.providers.iter().any(|p| p == name));
        app.set_with_google(has("google"));
        app.set_with_microsoft(has("microsoft"));
        app.set_has_providers(has("google") || has("microsoft"));
        app.set_sign_in_stage(match &*options {
            None => 0,
            Some(_) if self.account.with_password.get() || !app.get_has_providers() => 2,
            Some(_) => 1,
        });
    }

    fn connect(self: &Rc<Self>) {
        let Some(server) = self.app(|a| a.get_server().to_string()).filter(|s| !s.trim().is_empty()) else { return };
        self.work(move |syncer| syncer.auth_options(&server), |p, (server, result)| match result {
            Ok(options) => {
                p.app(|a| a.set_server(server.into()));
                p.edit(|db| db.set("terms", options.terms));
                *p.account.options.borrow_mut() = Some(options);
                p.app(|a| p.show_sign_in(&a));
            }
            Err(e) => p.fail(&e),
        });
    }

    fn signed_in(self: &Rc<Self>, result: Result<SignIn, ApiError>) {
        match result {
            Ok(s) => {
                self.syncer.sign_in(&s);
                *self.error.borrow_mut() = None;
                self.app(|a| {
                    a.set_password("".into());
                    a.set_panel("".into());
                });
                self.go_live();
                self.refresh();
            }
            Err(e) => self.fail(&e),
        }
    }

    fn sign_in(self: &Rc<Self>) {
        let Some((server, name, password)) = self.app(|a| (a.get_server(), a.get_username(), a.get_password())) else { return };
        self.work(move |syncer| syncer.api(&server).login(name.trim(), &password, &system::device_name()), |p, result| p.signed_in(result));
    }

    /// Google and Microsoft open in the browser of the user, so the program never sees their passwords.
    fn sign_in_with(self: &Rc<Self>, provider: &str) {
        let journey = Journey { state: secret_text(), verifier: secret_text(), todo: None };
        let server = self.app(|a| a.get_server()).unwrap_or_default();
        let address = self.syncer.api(&server).start_url(provider, &journey.state, &url_safe(sha256(&journey.verifier)), words::Language::current().code());
        *self.account.journey.borrow_mut() = Some(journey);
        system::open(&address);
    }

    /// asterleo://auth, import, myday, planned, add, done/ID, later/ID, tomorrow/ID, task/ID, list/ID, share/…
    pub fn open_link(self: &Rc<Self>, link: &str) {
        let Some((path, query)) = link.trim().strip_prefix("asterleo://").map(|l| l.split_once('?').unwrap_or((l, ""))) else { return };
        let (place, id) = path.trim_end_matches('/').split_once('/').unwrap_or((path.trim_end_matches('/'), ""));
        let value = |name: &str| query.split('&').filter_map(|x| x.split_once('=')).find(|(k, _)| *k == name).map(|(_, v)| decode(v));
        match place {
            "auth" | "import" => {
                let Some(journey) = self.account.journey.borrow_mut().take_if(|j| Some(&j.state) == value("state").as_ref() && j.todo.is_some() == (place == "import")) else { return };
                let (code, error) = (value("code"), value("error"));
                match journey.todo {
                    None => match code {
                        Some(code) => {
                            let server = self.app(|a| a.get_server()).unwrap_or_default();
                            self.work(move |syncer| syncer.api(&server).exchange(&code, &journey.verifier, &system::device_name()), |p, result| p.signed_in(result));
                        }
                        None => self.fail(&ApiError::Refused(error.unwrap_or_default())),
                    },
                    Some(access) => match code {
                        Some(code) => self.import(access, code, journey.verifier),
                        None if error.as_deref() == Some("access_denied") => {}
                        None => drop(self.app(|a| a.set_error(words::import_problem(&ImportError::Refused).into()))),
                    },
                }
            }
            "share" => self.invited(link),
            "task" => self.open_task(id),
            "note" => {
                self.open_task(id);
                self.write_note();
            }
            "list" => {
                let (list, task) = id.split_once('/').unwrap_or((id, ""));
                self.show(&format!("list:{list}"));
                if !task.is_empty() {
                    self.open_task(task);
                }
            }
            "myday" | "planned" => self.show(place),
            "done" => self.edit(|db| db.set_done(id, true)),
            "later" => self.edit(|db| db.set_reminder(id, Some(now() + 3_600_000))),
            "tomorrow" => {
                let Some(t) = self.db().task(id) else { return };
                let (today, at) = (Day::today(), t.reminder().unwrap_or(now()));
                let days = (today + 1 - Day::at(at)).max(1);
                self.edit(|db| {
                    db.set_reminder(id, Some(later_here(at, days)));
                    if t.due().is_some_and(|d| d <= today) {
                        db.set_due(id, Some(today + 1));
                    }
                });
            }
            _ => {}
        }
    }

    // Recovery code

    fn enter_code(self: &Rc<Self>) {
        let Some(keys) = self.app(|a| a.get_typed_code()).and_then(|c| Keys::from_code(&c)) else {
            self.app(|a| a.set_error(tr("There is a mistake in the code. Check the characters.").into()));
            return;
        };
        self.work(move |syncer| syncer.unlock(&keys), |p, result| match result {
            Ok(true) => {
                *p.error.borrow_mut() = None;
                p.app(|a| {
                    a.set_typed_code("".into());
                    a.set_panel("".into());
                });
                p.go_live();
                p.refresh();
            }
            Ok(false) => drop(p.app(|a| a.set_error(tr("This is the code of another account").into()))),
            Err(e) => p.fail(&e),
        });
    }

    fn answered(self: &Rc<Self>) {
        let Some(what) = self.ask.take() else { return };
        self.app(|a| a.set_panel("".into()));
        match what {
            Ask::DeleteList(id) => self.edit(|db| db.delete_list(&id)),
            Ask::DeleteTasks(ids) => self.remove_tasks(&ids),
            Ask::DeleteFile(task, id) => self.edit(|db| db.remove_file(&task, &id)),
            Ask::Shared(list, act) => self.sharing_confirmed(&list, act),
            Ask::MoveTo(server) => {
                self.syncer.move_to(&server);
                *self.error.borrow_mut() = None;
                self.reconnect();
                self.refresh();
            }
            Ask::StartOver => self.work(|s| s.replace_key(), |p, result| {
                match result {
                    Ok(()) => *p.error.borrow_mut() = None,
                    Err(e) => p.fail(&e),
                }
                p.go_live();
                p.refresh();
            }),
            Ask::SignOut | Ask::SignOutEverywhere | Ask::DeleteAccount => {
                let delete = what == Ask::DeleteAccount;
                self.work(
                    move |s| {
                        let (Some(token), api) = (s.tokens.token(), s.api(&s.storage.read().server)) else { return Ok(()) };
                        let result = if delete { api.delete_account(&token) } else { api.sign_out(&token, what == Ask::SignOutEverywhere) };
                        // Without a connection the token stays valid until the user signs out elsewhere.
                        if what == Ask::SignOut { Ok(()) } else { result }
                    },
                    move |p, result| {
                        if let Err(e) = result {
                            return p.fail(&e);
                        }
                        p.syncer.sign_out(delete);
                        p.edit(|db| {
                            db.set(CODE_SAVED, Value::Null);
                            db.set(CODE_LATER, Value::Null);
                        });
                        *p.error.borrow_mut() = None;
                        p.show("myday");
                    },
                );
            }
        }
        self.refresh();
    }

    // Import from Microsoft To Do

    fn open_import(self: &Rc<Self>) {
        self.app(|a| {
            a.set_import_stage(0);
            a.set_import_ready(false);
            a.set_import_missing(false);
        });
        self.open_panel("import");
        let server = self.db().server.clone();
        self.work(move |s| s.api(&server).auth_options(), |p, result| match result {
            Ok(options) => {
                p.app(|a| {
                    a.set_import_ready(options.todo.is_some());
                    a.set_import_missing(options.todo.is_none());
                });
                *p.account.todo.borrow_mut() = options.todo;
            }
            Err(e) => p.fail(&e),
        });
    }

    fn start_import(self: &Rc<Self>) {
        let Some(access) = self.account.todo.borrow().clone() else { return };
        let journey = Journey { state: secret_text(), verifier: secret_text(), todo: Some(access.clone()) };
        let address = MicrosoftToDo::new(access, &self.syncer.agent).sign_in_url(&journey.state, &journey.verifier);
        *self.account.journey.borrow_mut() = Some(journey);
        system::open(&address);
    }

    fn import(self: &Rc<Self>, access: TodoAccess, code: String, verifier: String) {
        let going_on = Arc::new(AtomicBool::new(true));
        *self.account.going_on.borrow_mut() = Some(going_on.clone());
        self.app(|a| {
            a.set_import_stage(1);
            a.set_import_files_now(false);
            a.set_import_progress(0.0);
            a.set_import_lists("".into());
            a.set_import_tasks("".into());
        });
        self.open_panel("import");
        let files_go_on = going_on.clone();
        self.work(
            move |s| {
                let microsoft = MicrosoftToDo::new(access, &s.agent);
                let token = microsoft.token(&code, &verifier)?;
                let lists = microsoft.read(&token, |done, all, tasks| {
                    on_screen(move |p| {
                        p.app(|a| {
                            a.set_import_progress(done as f32 / all.max(1) as f32);
                            a.set_import_lists(trf("Lists: {0} of {1}", &[&done, &all]).into());
                            a.set_import_tasks(trf("Tasks: {0}", &[&tasks]).into());
                        });
                    });
                    going_on.load(Ordering::Relaxed)
                })?;
                let _ = s.sync(false); // another device may have imported or changed something
                let home = s.storage.read().default_list().ok_or(ImportError::Offline)?;
                Ok((convert(&lists, home.id(), &chrono::Local), microsoft, token))
            },
            |p, result: Result<(TodoData, MicrosoftToDo, String), ImportError>| match result {
                Ok((data, microsoft, token)) => {
                    let brought = p.edit(|db| db.bring(&data, false));
                    if data.attachments.is_empty() { p.imported(data, brought, 0) } else { p.import_files(data, brought, microsoft, token, files_go_on) }
                }
                Err(e) => {
                    p.app(|a| {
                        a.set_import_stage(0);
                        a.set_error(if e == ImportError::Cancelled { "".into() } else { words::import_problem(&e).into() });
                    });
                }
            },
        );
    }

    /// The tasks are here already. Whoever does not want to wait for the files goes on without them.
    fn import_files(self: &Rc<Self>, mut data: TodoData, brought: Brought, microsoft: MicrosoftToDo, token: String, going_on: Arc<AtomicBool>) {
        self.app(|a| {
            a.set_import_files_now(true);
            a.set_import_progress(0.0);
            a.set_import_lists("".into());
            a.set_import_tasks("".into());
        });
        self.work(
            move |s| {
                let added = s.bring_files(&microsoft, &token, &mut data, |done, all| {
                    on_screen(move |p| {
                        p.changed_outside();
                        p.app(|a| {
                            a.set_import_progress(done as f32 / all.max(1) as f32);
                            a.set_import_lists(trf("Tasks with files: {0} of {1}", &[&done, &all]).into());
                        });
                    });
                    going_on.load(Ordering::Relaxed)
                });
                (data, added)
            },
            move |p, (data, added)| {
                p.changed_outside();
                p.imported(data, brought, added);
            },
        );
    }

    fn imported(&self, data: TodoData, b: Brought, files: usize) {
        let db = self.db();
        let lines = [("Tasks added: {0}", b.added, true), ("Files added: {0}", files, false), ("Tasks updated: {0}", b.changed, false), ("Already up to date: {0}", b.same, false), ("Deleted in Asterleo and not brought back: {0}", b.deleted, false)];
        let lines: Vec<slint::SharedString> = lines.iter().filter(|(_, n, always)| *always || *n > 0).map(|(text, n, _)| trf(text, &[n]).into()).collect();
        let tasks = |ids: &[String]| {
            let found: Vec<Choice> = ids.iter().filter_map(|id| db.task(id)).map(|t| Choice { id: t.id().into(), title: t.title().into() }).collect();
            ModelRc::new(VecModel::from(found))
        };
        self.app(|a| {
            a.set_import_results(ModelRc::new(VecModel::from(lines)));
            a.set_import_deleted(b.deleted > 0);
            a.set_import_repeat(tasks(&data.recurrence));
            a.set_import_files(tasks(&data.attachments));
            a.set_import_stage(2);
        });
        *self.account.brought.borrow_mut() = Some((data, b, files));
    }

    fn bring_back(self: &Rc<Self>) {
        let Some((data, before, files)) = self.account.brought.take() else { return };
        let now = self.edit(|db| db.bring(&data, true));
        self.imported(data, Brought { added: before.added + now.added, deleted: 0, ..before }, files);
    }

    fn page(&self, name: &str) {
        let server = if self.db().server.is_empty() { self.app(|a| Api::normalize(&a.get_server())).unwrap_or_default() } else { self.db().server.clone() };
        match name {
            "source" => system::open("https://github.com/lnikitin/runleo"),
            "import" => system::open("https://github.com/lnikitin/runleo#3-moving-from-microsoft-to-do"),
            _ => system::open(&format!("{server}/{name}")),
        }
    }

    pub(crate) fn connect_account(self: &Rc<Self>, ui: &MainWindow) {
        let app = App::get(ui);
        macro_rules! on {
            ($name:ident, |$p:ident $(, $a:ident)*| $body:expr) => {{
                let program = Rc::downgrade(self);
                app.$name(move |$($a),*| { if let Some($p) = program.upgrade() { let _ = $body; } });
            }};
        }
        on!(on_connect, |p| p.connect());
        on!(on_sign_in, |p| p.sign_in());
        on!(on_sign_in_with, |p, provider| p.sign_in_with(&provider));
        on!(on_use_password, |p, on| {
            p.account.with_password.set(on);
            p.app(|a| {
                a.set_error("".into());
                p.show_sign_in(&a)
            })
        });
        on!(on_other_server, |p| {
            let public = p.syncer.public_server();
            let own = !p.account.own_server.get() || p.account.options.borrow().is_some() && public.is_empty();
            p.account.own_server.set(own);
            p.account.options.take();
            p.account.with_password.set(false);
            p.app(|a| {
                a.set_error("".into());
                if own && a.get_server() == public {
                    a.set_server("".into());
                } else if !own {
                    a.set_server(public.into());
                }
                p.show_sign_in(&a);
            });
            if !own { p.connect() }
        });
        on!(on_page, |p, name| p.page(&name));
        on!(on_notice_clicked, |p| {
            let error = p.error.borrow().clone();
            match error {
                _ if p.syncer.tokens.token().is_none() => {
                    p.app(|a| p.prepare_sign_in(&a, &p.db()));
                    p.open_panel("sign-in")
                }
                _ if p.act_on_news() => {}
                Some(ApiError::NeedsKey) => {
                    p.app(|a| a.set_error("".into()));
                    p.open_panel("enter-code")
                }
                Some(_) => if let Some(live) = &*p.live.borrow() { live.nudge() },
                None => p.show_code(),
            }
        });
        on!(on_sync_now, |p| if let Some(live) = &*p.live.borrow() { live.reconnect() });
        on!(on_leave, |p, how| match how.as_str() {
            "out" => {
                let waiting = p.db().pending();
                let text = if waiting == 0 { tr("Your data stays on the server.").into() } else { trf("Changes not sent yet: {0}. They will be lost if you sign out.", &[&waiting]) };
                p.ask(Ask::SignOut, "Sign out?", text, "Sign out")
            }
            "everywhere" => p.ask(Ask::SignOutEverywhere, "Sign out on all devices?", tr("You will need to sign in again everywhere. Changes that a device has not sent yet will be lost.").into(), "Sign out"),
            _ => p.ask(Ask::DeleteAccount, "Delete account?", tr("Your account and all your lists and tasks will be deleted permanently. This cannot be undone.").into(), "Delete"),
        });
        on!(on_answered, |p| p.answered());
        on!(on_show_code, |p| p.show_code());
        on!(on_copy_code, |p| {
            system::copy_secret(&p.app(|a| {
                a.set_code_copied(true);
                a.get_code()
            }).unwrap_or_default())
        });
        on!(on_code_saved, |p| {
            p.edit(|db| db.set(CODE_SAVED, true));
            p.close_panel()
        });
        on!(on_code_later, |p| p.edit(|db| db.set(CODE_LATER, true)));
        on!(on_enter_code, |p| p.enter_code());
        on!(on_start_over, |p| p.ask(
            Ask::StartOver,
            "Start over?",
            tr("Without the code nobody can read the tasks on the server. They will be deleted, and you will get a new code. Tasks that are still on your other devices will come back when you enter the new code there.").into(),
            "Delete and start over"
        ));
        on!(on_open_import, |p| p.open_import());
        on!(on_start_import, |p| p.start_import());
        on!(on_stop_import, |p| {
            if let Some(going_on) = p.account.going_on.take() { going_on.store(false, Ordering::Relaxed) }
            if !p.app(|a| a.get_import_files_now()).unwrap_or_default() { p.close_panel() }
        });
        on!(on_bring_back, |p| p.bring_back());
        on!(on_set_connector, |p, on| {
            let folder = p.syncer.storage.folder();
            let mut access = Access::load(folder);
            access.enabled = on;
            access.save(folder);
            p.app(|a| a.set_connector_text("".into()));
            p.refresh()
        });
        on!(on_toggle_connector_list, |p, id| {
            let folder = p.syncer.storage.folder();
            let mut access = Access::load(folder);
            access.toggle(&id);
            access.save(folder);
            p.refresh()
        });
        on!(on_add_to_claude, |p| {
            let done = system::add_to_claude(p.syncer.storage.folder());
            let text = if done { tr("Claude opens a window: confirm the installation there.") } else { tr("Claude is not installed on this computer.") };
            p.app(|a| a.set_connector_text(text.into()))
        });
        on!(on_copy_command, |p| {
            system::copy(&connector_command());
            p.app(|a| a.set_connector_text(tr("Copied. Paste it where the other program asks for the command of an MCP server.").into()))
        });
    }

    fn show_code(self: &Rc<Self>) {
        system::ask_owner(|yes| {
            on_screen(move |p| {
                let Some(keys) = p.syncer.keys().filter(|_| yes) else { return };
                p.app(|a| {
                    a.set_code_copied(false);
                    a.set_code_is_new(false);
                    p.show_keys(&a, &keys);
                });
                p.open_panel("code");
            });
        });
    }
}

/// An empty picture if the text is too long.
pub(crate) fn qr(text: &str) -> slint::Image {
    let Ok(qr) = qrcodegen::QrCode::encode_text(text, qrcodegen::QrCodeEcc::Medium) else { return slint::Image::default() };
    let size = qr.size();
    let mut picture = SharedPixelBuffer::<Rgb8Pixel>::new(size as u32, size as u32);
    for (i, p) in picture.make_mut_slice().iter_mut().enumerate() {
        let c = if qr.get_module(i as i32 % size, i as i32 / size) { 0 } else { 255 };
        *p = Rgb8Pixel { r: c, g: c, b: c };
    }
    slint::Image::from_rgb8(picture)
}

/// How another program starts the connector.
pub fn connector_command() -> String {
    let path = std::env::current_exe().unwrap_or_default();
    format!("\"{}\" --mcp", path.display())
}

fn later_here(at: Moment, days: i32) -> Moment {
    let day = Day::at(at);
    (day + days).time(0, 0) + (at - day.time(0, 0))
}

fn decode(text: &str) -> String {
    let (mut out, bytes, mut i) = (Vec::new(), text.as_bytes(), 0);
    while i < bytes.len() {
        let code = (bytes[i] == b'%').then(|| text.get(i + 1..i + 3).and_then(|x| u8::from_str_radix(x, 16).ok())).flatten();
        out.push(code.unwrap_or(if bytes[i] == b'+' { b' ' } else { bytes[i] }));
        i += if code.is_some() { 3 } else { 1 };
    }
    String::from_utf8_lossy(&out).into()
}
