//! Rules that the server and all apps share: tests/rules.json and tests/histories.json.

use crate::day::later;
use crate::keys::{hex, named};
use crate::rows::RowExt;
use crate::*;
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

fn shared(name: &str) -> Value {
    let path = format!("{}/../../tests/{name}", env!("CARGO_MANIFEST_DIR"));
    serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap()
}

fn text(v: &Value) -> &str {
    v.as_str().unwrap_or("")
}

fn row(v: &Value) -> Row {
    v.as_object().unwrap().clone()
}

fn day(y: i32, m: i32, d: i32) -> Day {
    Day::new(y, m, d)
}

macro_rules! cases {
    ($rules:expr, $key:expr) => {
        $rules[$key].as_array().unwrap()
    };
}

#[test]
fn days() {
    assert_eq!(day(1970, 1, 1), Day(0));
    assert_eq!((day(2026, 12, 25).weekday(), day(1969, 12, 28).weekday()), (5, 7));
    assert_eq!(day(2026, 14, 0).iso(), "2027-01-31");
    assert_eq!(Day::parse("2028-02-29T10:00"), Some(day(2028, 2, 29)));
    assert_eq!(Day::parse("tomorrow"), None);
    assert_eq!((day(2026, 12, 27).next_monday().iso(), day(2026, 12, 28).next_monday().iso()), ("2026-12-28".into(), "2027-01-04".into()));
    // The clock goes back on 25 October 2026 and forward on 28 March 2027.
    let zone = chrono_tz::Europe::Berlin;
    assert_eq!(later(day(2026, 10, 24).time_in(9, 0, &zone), 1, &zone), day(2026, 10, 25).time_in(9, 0, &zone));
    assert_eq!(day(2027, 3, 28).time_in(2, 30, &zone), day(2027, 3, 28).time_in(3, 30, &zone));
    assert_eq!(Day::at_in(1_798_131_600_000, &chrono_tz::Asia::Manila).iso(), "2026-12-25");
}

#[test]
fn rules() {
    let rules = shared("rules.json");
    for (name, id) in rules["identifiers"].as_object().unwrap() {
        assert_eq!(named(name), text(id));
    }
    for c in cases!(rules, "recurrence") {
        let (rule, due) = (Recurrence::parse(&c["rule"].to_string()).unwrap(), Day::parse(text(&c["due"])).unwrap());
        assert_eq!(rule.next(due, Day::parse(text(&c["today"])).unwrap_or(due)).iso(), text(&c["next"]), "{c}");
        assert_eq!(Recurrence::parse(&rule.encode()), Some(rule));
    }
    for c in cases!(rules, "merge") {
        let merged = merge(&row(&c["local"]), &row(&c["remote"]), c["linear"] == true, c["copied"] == true);
        assert!(same_rows(&merged, &row(&c["result"])), "{}: {merged:?}", c["name"]);
    }
    for c in cases!(rules, "notes") {
        assert_eq!(merge_text(text(&c["base"]), text(&c["ours"]), text(&c["theirs"])), text(&c["result"]));
    }
    for c in cases!(rules, "joined") {
        assert_eq!(join_text(text(&c["a"]), text(&c["b"])), text(&c["result"]));
    }
    for c in cases!(rules, "versions") {
        assert_eq!(row(&json!({"note": c["note"], "updated_at": c["at"]})).version(), text(&c["mark"]));
    }
    assert_eq!(merge_text("a\r\nb", "a\r\nb\nc", "a\nb"), "a\nb\nc");
}

#[test]
fn encryption() {
    let rules = shared("rules.json");
    for c in cases!(rules, "codes") {
        let keys = Keys::from_code(text(&c["code"])).unwrap();
        assert_eq!((hex(&keys.secret).as_str(), keys.recovery_code().as_str()), (text(&c["secret"]), text(&c["code"])));
        let typed = keys.qr_text().to_lowercase().replace('0', "o").replace('1', "l");
        assert!(Keys::from_code(&format!(" {typed}\n")) == Some(keys));
    }
    for wrong in cases!(rules, "wrong_codes") {
        assert!(Keys::from_code(text(wrong)).is_none(), "{wrong}");
    }
    let (c, keys) = (&rules["encryption"], Keys::from_code(text(&rules["codes"][0]["code"])).unwrap());
    assert_eq!((hex(&keys.secret).as_str(), keys.check.as_str()), (text(&c["secret"]), text(&c["check"])));
    for r in cases!(c, "rows") {
        let (table, content) = (Table::parse(text(&r["table"])).unwrap(), row(&r["row"]));
        assert_eq!(keys.name(table, content.id()), text(&r["name"]));
        let (t, opened) = keys.open(text(&r["name"]), text(&r["data"])).unwrap();
        assert!(t == table && same_rows(&opened, &content));
    }
    for f in cases!(c, "foreign") {
        assert!(keys.open(text(&f[0]), text(&f[1])).is_none());
    }
    let mut task = row(&json!({"id": "t", "title": "Паспорт", "updated_at": 1, "rev": 7, "base": {"note": "private"}}));
    let (name, sealed) = (keys.name(Table::Tasks, "t"), keys.seal(Table::Tasks, &task));
    assert_eq!(keys.open(&name, &sealed).unwrap().1, row(&json!({"id": "t", "title": "Паспорт", "updated_at": 1})));
    assert_ne!(sealed, keys.seal(Table::Tasks, &task));
    task.insert("title".into(), "Билеты и паспорт".into());
    assert_eq!(sealed.len(), keys.seal(Table::Tasks, &task).len());
    assert!(Keys::random().open(&name, &sealed).is_none());
}

#[test]
fn digest() {
    let (rules, keys) = (shared("rules.json"), Keys::random());
    let mut db = Database::default();
    let damaged = cases!(rules["digest"], "items").iter().map(|x| (text(&x["id"]).into(), x["rev"].as_i64().unwrap())).collect();
    db.merge_all(&Reply { cursor: "1.1.x".into(), damaged, ..Reply::default() }, &[], &keys);
    assert_eq!(db.digest(&keys), text(&rules["digest"]["sum"]));
}

#[test]
fn import_from_to_do() {
    let rules = shared("rules.json");
    let c = &rules["todo"];
    let mut lists: Vec<Row> = cases!(c, "lists").iter().map(row).collect();
    // This program asks Microsoft for the times in UTC and does not know other time zones.
    for w in lists.iter_mut().filter_map(|l| l.get_mut("tasks")?.as_array_mut()).flatten().filter_map(|t| t.get_mut("reminderDateTime")?.as_object_mut()) {
        if let Ok(zone) = w.text("timeZone").parse::<chrono_tz::Tz>() {
            let at = w.text("dateTime").get(..19).unwrap().parse::<chrono::NaiveDateTime>().unwrap().and_local_timezone(zone).unwrap();
            *w = row(&json!({"dateTime": at.to_utc().format("%Y-%m-%dT%H:%M:%S").to_string(), "timeZone": "UTC"}));
        }
    }
    let zone: chrono_tz::Tz = text(&c["zone"]).parse().unwrap();
    let data = convert(&lists, text(&c["home"]), &zone);
    for (table, rows) in c["rows"].as_object().unwrap() {
        let made: Vec<&Row> = data.rows.iter().filter(|(t, _)| t.name() == table).map(|(_, r)| r).collect();
        assert_eq!(made.len(), rows.as_array().unwrap().len());
        for (a, b) in made.iter().zip(rows.as_array().unwrap()) {
            assert!(same_rows(a, b.as_object().unwrap()), "{a:?}\n{b}");
        }
    }
    assert_eq!((json!(data.recurrence), json!(data.attachments)), (c["look"]["recurrence"].clone(), c["look"]["attachments"].clone()));
    for x in cases!(c, "again") {
        let fields = import::imported(&row(&x["old"]), &row(&x["new"]), Table::Tasks);
        assert!(same_rows(&fields, &row(&x["fields"])), "{}: {fields:?}", x["name"]);
    }
    let mut db = Database::default();
    db.settle();
    assert_eq!(db.bring(&data, false), Brought { added: 18, ..Brought::default() });
    assert_eq!(db.bring(&data, false), Brought { same: 18, ..Brought::default() });
    let first = db.tasks()[0].clone();
    db.delete(Table::Tasks, first.id());
    assert_eq!(db.bring(&data, false), Brought { same: 17, deleted: 1, ..Brought::default() });
    assert!(db.task(first.id()).is_none());
    assert_eq!(db.bring(&data, true), Brought { added: 1, same: 17, ..Brought::default() });
    assert_eq!(db.task(first.id()).unwrap().title(), first.title());
}

/// What a device did in the simulations of server/tests/test_model.py, step by step.
#[test]
fn histories() {
    let table = |v: &Value| Table::parse(text(v)).unwrap();
    let with_rev = |r: &Value, rev: &Value| {
        let mut r = row(r);
        r.insert("rev".into(), rev.clone());
        r
    };
    for history in shared("histories.json").as_array().unwrap() {
        let (mut db, mut sent, mut reading) = (Database::default(), HashMap::new(), false);
        db.signed_in("s", "u");
        let steps = history["steps"].as_array().unwrap();
        for (i, step) in steps.iter().enumerate() {
            let place = format!("history {}, step {i}", history["seed"]);
            let time = step["at"].as_i64().unwrap();
            db.time = Arc::new(move || time);
            let fields = step.get("fields").map(row).unwrap_or_default();
            if let Some(x) = step.get("add") {
                db.add(table(&x[0]), text(&x[1]), fields);
            } else if let Some(x) = step.get("edit") {
                db.edit(table(&x[0]), text(&x[1]), &fields);
            }
            if let Some(id) = step.get("note") {
                db.set_note(text(id), text(&step["text"]), text(&step["start"]));
            }
            if let Some(request) = step.get("send") {
                assert_eq!(text(&request["cursor"]), db.cursor, "{place}");
                reading |= db.cursor.is_empty();
                let mine = if reading { Vec::new() } else { db.outgoing() };
                let expected: HashMap<RowId, Row> = cases!(request, "items").iter().map(|x| ((table(&x[0]), text(&x[2]["id"]).to_string()), with_rev(&x[2], &x[1]))).collect();
                assert_eq!(mine.len(), expected.len(), "{place}");
                for (t, r) in &mine {
                    let mut wire = r.wire();
                    wire.insert("rev".into(), r.rev().max(0).into());
                    assert!(same_rows(&wire, &expected[&(*t, r.id().to_string())]), "{place}: {wire:?}");
                }
                sent.insert(i, mine);
            }
            if let (Some(number), Some(r)) = (step.get("take").and_then(Value::as_u64), step.get("reply")) {
                let reply = Reply {
                    cursor: text(&r["cursor"]).into(),
                    more: r["more"] == true,
                    reset: r["reset"] == true,
                    now: r["now"].as_i64().unwrap(),
                    copy: r["copy"].as_i64().unwrap(),
                    accepted: cases!(r, "accepted").iter().map(|x| ((table(&x[0]), text(&x[1]).to_string()), x[2].as_i64().unwrap())).collect(),
                    items: cases!(r, "items").iter().map(|x| (table(&x[0]), with_rev(&x[2], &x[1]))).collect(),
                    ..Reply::default()
                };
                db.merge(&reply, &sent[&(number as usize)]);
                db.set_clock(reply.now, steps[number as usize]["at"].as_i64().unwrap());
                reading = reply.more && (reading || reply.reset);
            }
            if step.get("settle").is_some() {
                db.settle();
            }
            for (t, rows) in step.get("rows").and_then(Value::as_object).into_iter().flatten() {
                for (id, expected) in rows.as_object().unwrap() {
                    let have = db.row(Table::parse(t).unwrap(), id);
                    assert!(have.is_some_and(|r| same_rows(r, expected.as_object().unwrap())), "{place}, {t} {id}: {have:?}\n{expected}");
                }
            }
            if let Some(pending) = step.get("pending").and_then(Value::as_u64) {
                assert_eq!(db.pending() as u64, pending, "{place}");
            }
        }
    }
}

/// A database that has already received the default list.
fn seeded() -> Database {
    let mut db = Database::default();
    db.signed_in("https://s", "lev");
    let list = row(&json!({"id": "home", "name": "Задачи", "is_default": true, "position": 0, "updated_at": 1, "deleted": false, "rev": 1}));
    db.merge(&Reply { cursor: "1.1.x".into(), items: vec![(Table::Lists, list)], ..Reply::default() }, &[]);
    db
}

fn task<'a>(title: &'a str) -> NewTask<'a> {
    NewTask { title, ..NewTask::default() }
}

/// The server has taken everything in.
fn accept(db: &mut Database, sent: Option<Vec<(Table, Row)>>) {
    let sent = sent.unwrap_or_else(|| db.outgoing());
    let start = db.revision();
    let accepted = sent.iter().enumerate().map(|(i, (t, r))| ((*t, r.id().to_string()), start + 1 + i as i64)).collect();
    let rev = start + sent.len() as i64;
    db.merge(&Reply { cursor: format!("{rev}.{rev}.x"), accepted, ..Reply::default() }, &sent);
}

fn ids(tasks: &[TaskItem]) -> Vec<&str> {
    tasks.iter().map(|t| t.id()).collect()
}

#[test]
fn repeating_task() {
    let mut db = seeded();
    let due = day(2026, 1, 31);
    let id = db.add_task(NewTask { due: Some(due), reminder: Some(due.time(9, 0)), recurrence: Some(Recurrence::every(Frequency::Monthly)), ..task("Аренда") }).unwrap();
    db.add_step("Перевести", &id);
    let mut other = db.clone();
    db.set_done_at(&id, true, due.time(12, 0));
    other.set_done_at(&id, true, due.time(12, 1));
    let next = &db.open(&View::Planned, due)[0];
    assert_eq!((next.due(), next.reminder()), (Some(day(2026, 2, 28)), Some(day(2026, 2, 28).time(9, 0))));
    assert_eq!(next.recurrence().unwrap().day, Some(31));
    assert_eq!(db.steps_of(next.id()).iter().map(Step::is_done).collect::<Vec<_>>(), [false]);
    assert!(db.task(&id).unwrap().recurrence().is_none());
    assert_eq!(other.open(&View::Planned, due)[0].id(), next.id());
    db.set_done(&id, false);
    db.set_done_at(&id, true, due.time(12, 0));
    assert_eq!(db.tasks().len(), 2);
}

#[test]
fn due_date_and_repeat() {
    let mut db = seeded();
    let id = db.add_task_on(NewTask { recurrence: Some(Recurrence::every(Frequency::Monthly)), ..task("Т") }, day(2026, 12, 31)).unwrap();
    assert_eq!(db.task(&id).unwrap().due(), Some(day(2026, 12, 31)));
    db.set_due(&id, Some(day(2027, 1, 15)));
    assert_eq!(db.task(&id).unwrap().recurrence().unwrap().day, Some(15));
    db.set_due(&id, None);
    assert!(db.task(&id).unwrap().recurrence().is_none());
    db.set_recurrence_on(&id, Some(Recurrence::every(Frequency::Daily)), day(2026, 12, 25));
    assert_eq!(db.task(&id).unwrap().due(), Some(day(2026, 12, 25)));
}

#[test]
fn views() {
    let (mut db, today) = (seeded(), day(2026, 12, 25));
    let work = db.add_list("Работа", None);
    let a = db.add_task_on(NewTask { important: true, my_day: true, ..task("Б") }, today).unwrap();
    let b = db.add_task(NewTask { list: Some(&work), due: Some(today - 1), ..task("А") }).unwrap();
    let c = db.add_task_on(NewTask { list: Some(&work), my_day: true, ..task("В") }, today - 1).unwrap();
    assert_eq!(ids(&db.open(&View::MyDay, today)), [&a]);
    assert_eq!(ids(&db.open(&View::Important, today)), [&a]);
    assert_eq!(ids(&db.open(&View::Planned, today)), [&b]);
    assert_eq!(ids(&db.open(&View::All, today)), [&a, &c, &b]); // by list, new ones first
    let s = db.suggestions(today);
    assert_eq!((ids(&s.due), ids(&s.earlier), s.recent.len()), (vec![b.as_str()], vec![c.as_str()], 0));
    db.change(Table::Lists, &work, [("sort_by", "title".into())]);
    assert_eq!(db.open(&View::List(work.clone()), today).iter().map(TaskItem::title).collect::<Vec<_>>(), ["А", "В"]);
    db.set_done(&b, true);
    assert_eq!(ids(&db.done(&View::List(work.clone()), today)), [&b]);
    db.add_step("купить билеты", &c);
    db.change(Table::Tasks, &a, [("note", "первая\nномер Билета 5".into())]);
    let found: HashSet<String> = db.search(" билет ").inside.into_iter().map(|x| x.1).collect();
    assert_eq!(found, HashSet::from(["купить билеты".into(), "номер Билета 5".into()]));
    db.delete_list(&work);
    assert_eq!(ids(&db.tasks()), [&a]);
}

#[test]
fn reordering() {
    let mut db = seeded();
    let mut made: Vec<String> = (0..4).map(|n| db.add_task(task(&n.to_string())).unwrap()).collect();
    made.reverse();
    assert_eq!(ids(&db.tasks()), made);
    db.reorder(Table::Tasks, db.tasks(), 0, 2);
    assert_eq!(ids(&db.tasks()), [&made[1], &made[2], &made[0], &made[3]]);
    for _ in 0..60 {
        db.reorder(Table::Tasks, db.tasks(), 3, 1); // the gaps run out
    }
    assert_eq!(db.tasks().iter().map(|t| t.position().to_bits()).collect::<HashSet<_>>().len(), 4);
}

#[test]
fn edit_during_a_request() {
    let mut db = seeded();
    let id = db.add_task(task("Старое")).unwrap();
    accept(&mut db, None);
    assert_eq!(db.pending(), 0);
    db.change(Table::Tasks, &id, [("title", "Первое".into()), ("extra", 5.into())]);
    let sent = db.outgoing();
    db.change(Table::Tasks, &id, [("title", "Новое".into())]); // while the request is on its way
    db.set_note(&id, "текст", "");
    accept(&mut db, Some(sent));
    assert_eq!(db.task(&id).unwrap().title(), "Новое");
    let waiting = db.outgoing();
    assert_eq!((&waiting[0].1["extra"], waiting[0].1.rev(), &waiting[0].1["base"]["note"]), (&json!(5), db.revision(), &json!("")));
    accept(&mut db, None);
    assert!(db.outgoing().is_empty() && !db.row(Table::Tasks, &id).unwrap().contains_key("base"));
    db.change(Table::Tasks, &id, [("title", "Новое".into())]);
    db.set_note(&id, "текст", "");
    assert_eq!(db.pending(), 0); // nothing has changed
}

#[test]
fn undo_of_a_deletion_is_an_edit() {
    let mut db = seeded();
    let id = db.add_task(task("Билеты")).unwrap();
    db.add_task(task("Другая"));
    accept(&mut db, None);
    db.reorder(Table::Tasks, db.tasks(), 1, 0); // the last change before the deletion is only a move
    let before = db.task(&id).unwrap();
    db.delete(Table::Tasks, &id);
    let deletion = db.outgoing()[0].1.wire();
    assert!(!deletion.contains_key("title")); // deleted means deleted
    accept(&mut db, None);
    assert!(!db.row(Table::Tasks, &id).unwrap().contains_key("title"));
    db.restore(&before);
    let back = &db.outgoing()[0].1;
    assert_eq!((back.text("title"), &merge(back, &deletion, true, false)["deleted"]), ("Билеты", &json!(false)));
}

#[test]
fn refused_damaged_and_forgotten_rows() {
    let mut db = seeded();
    let bad = db.add_task(task("bad")).unwrap();
    db.merge(&Reply { cursor: "2.2.x".into(), rejected: HashSet::from([(Table::Tasks, bad.clone())]), ..Reply::default() }, &db.outgoing());
    assert!(db.outgoing().is_empty() && !db.is_waiting() && db.pending() == 1);
    db.change(Table::Tasks, &bad, [("title", "better".into())]);
    assert_eq!(db.outgoing().len(), 1);

    let (mut db, keys) = (seeded(), Keys::random());
    let (id, old) = (db.add_task(task("Т")).unwrap(), db.add_task(task("Старая")).unwrap());
    accept(&mut db, None);
    let sum = db.digest(&keys);
    // The row on the server cannot be read, but it is here: it goes there again.
    let damaged = HashMap::from([(keys.name(Table::Tasks, &id), 7), ("unknown".into(), 6)]);
    db.merge_all(&Reply { cursor: "7.7.x".into(), damaged, ..Reply::default() }, &[], &keys);
    assert_eq!(db.outgoing().iter().map(|(_, r)| r.rev()).collect::<Vec<_>>(), [7]);
    assert_ne!(db.digest(&keys), sum);
    accept(&mut db, None);
    // Old deletions are only remembered by their names.
    db.delete(Table::Tasks, &old);
    accept(&mut db, None);
    let before = db.digest(&keys);
    db.time = Arc::new(|| now() + 61 * 24 * 3_600_000);
    db.forget_deletions(&keys);
    assert!(db.row(Table::Tasks, &old).is_none());
    assert_eq!(db.digest(&keys), before);
    assert_eq!(Database::parse(&db.data()).unwrap().digest(&keys), before);
}

#[test]
fn settling_and_order_of_deletions() {
    let mut db = Database::default();
    db.signed_in("s", "u");
    assert!(db.add_task(task("Т")).is_none());
    db.settle();
    db.settle();
    assert!(db.default_list().is_some() && db.pending() == 1);
    let list = db.add_list("Л", None);
    db.add_task(NewTask { list: Some(&list), ..task("Т") });
    db.delete(Table::Lists, &list); // another device has deleted it with the tasks that it knew
    db.settle();
    assert_eq!(db.tasks()[0].list(), db.default_list().unwrap().id());

    let mut db = seeded();
    let list = db.add_list("Л", None);
    for _ in 0..5 {
        db.add_task(NewTask { list: Some(&list), ..task("Т") });
    }
    accept(&mut db, None);
    db.delete_list(&list);
    let lists = |rows: Vec<(Table, Row)>| rows.iter().filter(|(t, _)| *t == Table::Lists).count();
    assert_eq!((lists(db.outgoing_up_to(5, 1_000_000)), lists(db.outgoing_up_to(6, 1_000_000))), (0, 1));
}

#[test]
fn device_clock() {
    let mut db = seeded();
    db.time = Arc::new(|| 1_000_000);
    db.set_clock(9_000_000, 1_000_000);
    let id = db.add_task(task("Т")).unwrap();
    assert_eq!(db.task(&id).unwrap().0.updated(), 9_000_000);
    db.set_clock(1_000_500, 1_000_000);
    assert_eq!(db.clock, 500);
    // The answer was ten seconds on its way.
    db.time = Arc::new(|| 1_010_000);
    db.set_clock(1_000_700, 1_000_000);
    assert_eq!(db.clock, 500);
}

#[test]
fn file_of_the_first_version() {
    let text = r#"{"rows":{"lists":[{"id":"d","is_default":true,"updated_at":1}],"tasks":[{"id":"t","list_id":"d","title":"Old","updated_at":5}]},"dirty":{"tasks":["t"]},"rev":7,"server":"https://s","username":"lev","session":"x","settings":{"lang":"ru"}}"#;
    let db = Database::parse(text.as_bytes()).unwrap();
    assert!(db.has_account() && db.cursor.is_empty() && db.pending() == 2); // everything is compared with the server
    assert_eq!(Database::parse(&db.data()).unwrap().task("t").unwrap().title(), "Old");
}

pub(crate) fn folder() -> std::path::PathBuf {
    std::env::temp_dir().join(format!("asterleo-{}", random_id()))
}

#[test]
fn storage_is_shared_between_processes() {
    let dir = folder();
    let (app, connector) = (Storage::new(&dir), Storage::new(&dir));
    app.edit(|db| {
        *db = seeded();
        db.touched = true;
    });
    let id = app.edit(|db| db.add_task(task("Из приложения"))).unwrap();
    connector.edit(|db| db.set_done(&id, true));
    app.edit(|db| db.change(Table::Tasks, &id, [("title", "Правка".into())]));
    let seen = connector.read().task(&id).unwrap();
    assert!(seen.is_done() && seen.title() == "Правка");
    std::thread::scope(|s| {
        for n in 0..40 {
            let storage = if n % 2 == 0 { &app } else { &connector };
            s.spawn(move || storage.edit(|db| db.add_task(task(&n.to_string()))));
        }
    });
    assert_eq!(app.read().tasks().len(), 41);
    // A damaged file: the previous copy is used.
    std::fs::write(dir.join("asterleo.json"), "{").unwrap();
    assert!(Storage::new(&dir).read().tasks().len() >= 40);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn reminders_and_themes() {
    let (mut db, now) = (seeded(), day(2026, 12, 25).time(12, 0));
    for n in 0..70 {
        db.add_task(NewTask { reminder: Some(now + (70 - n) * 60_000), ..task(&n.to_string()) });
    }
    db.add_task(NewTask { reminder: Some(now - 1), ..task("прошло") });
    let r = db.reminders(now, 60);
    assert_eq!((r.len(), r[0].title.as_str()), (60, "69"));
    db.set_theme(&View::MyDay, Some("ocean"));
    db.set_theme(&View::List("home".into()), Some("forest"));
    assert_eq!((db.theme(&View::MyDay).as_deref(), db.theme(&View::List("home".into())).as_deref(), db.theme(&View::Planned)), (Some("ocean"), Some("forest"), None));
    assert!(db.row(Table::Views, &named("home/myday")).is_some());
}

#[test]
fn addresses() {
    assert_eq!(Api::normalize(" todo.example.com// "), "https://todo.example.com");
    assert_eq!(Api::normalize("http://192.168.1.10:8080"), "http://192.168.1.10:8080");
    for c in cases!(shared("rules.json"), "protected") {
        assert_eq!(Api::is_protected(text(&c[0])), c[1] == true, "{c}");
    }
    let agent = crate::api::agent();
    assert_eq!(Api::new("http://todo.example.com", &agent).login("lev", "x", ""), Err(crate::ApiError::NotProtected));
}

#[test]
fn an_old_version_does_not_come_back() {
    let c = shared("rules.json")["rollback"].clone();
    let given = |name: &str, rev: i64| {
        let mut r = row(&c[name]);
        r.insert("rev".into(), rev.into());
        Reply { cursor: format!("{rev}.{rev}.x"), items: vec![(Table::Tasks, r)], ..Reply::default() }
    };
    let mut db = seeded();
    let before = db.pending();
    db.merge(&given("known", 5), &[]);
    assert_eq!(db.pending(), before);
    db.merge(&given("older", 6), &[]);
    let now = db.row(Table::Tasks, "r1").unwrap();
    assert!(same_rows(&now.wire(), &row(&c["known"])) && now.rev() == 6 && db.pending() == before + 1, "{now:?}");
    let year_2100 = 4_102_444_800_000;
    db.set_clock(i64::MAX, 0);
    assert!(((db.time)() + db.clock - year_2100).abs() < 10_000);
}
