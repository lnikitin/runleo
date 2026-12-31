//! Rules that the server and all apps share: tests/rules.json and tests/histories.json.

use crate::database::fields;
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
    let people = ["Анна Петрова", "Lev", "Петя", "anna"].map(|n| (n.to_string(), n.to_string()));
    let line = |v: &Value| {
        let kinds = [("text", LineKind::Text), ("h1", LineKind::Heading), ("h2", LineKind::Subheading), ("bullet", LineKind::Bullet), ("number", LineKind::Number)];
        let spans = v["spans"].as_array().unwrap().iter().map(|s| Span {
            text: text(&s["text"]).into(),
            style: [("b", BOLD), ("i", ITALIC), ("u", UNDERLINE)].iter().filter(|x| text(&s["style"]).contains(x.0)).map(|x| x.1).sum(),
            link: text(&s["link"]).into(),
        });
        NoteLine { kind: kinds.iter().find(|k| k.0 == text(&v["kind"])).unwrap().1, level: v["level"].as_u64().unwrap() as usize, number: v["number"].as_u64().unwrap() as usize, spans: spans.collect() }
    };
    for c in cases!(rules["marks"], "read") {
        let lines: Vec<NoteLine> = c["lines"].as_array().unwrap().iter().map(line).collect();
        assert_eq!(read_note(text(&c["note"])), lines, "{}", c["note"]);
        assert_eq!((plain_note(text(&c["note"])).as_str(), write_note(&lines).as_str()), (text(&c["plain"]), text(&c["again"])));
    }
    for c in cases!(rules["marks"], "write") {
        assert_eq!(write_note(&c["lines"].as_array().unwrap().iter().map(line).collect::<Vec<_>>()), text(&c["note"]), "{}", c["lines"]);
    }
    for c in cases!(rules["marks"], "edited") {
        assert_eq!(edited_note(text(&c["note"]), &c["lines"].as_array().unwrap().iter().map(line).collect::<Vec<_>>()), text(&c["result"]));
    }
    for c in cases!(rules["marks"], "pages") {
        assert_eq!(write_note(&note_of_page(text(&c["page"]))), text(&c["note"]), "{}", c["page"]);
    }
    for c in cases!(rules, "mentions") {
        let found = mention(text(&c["text"]), &people).map(|(rest, who)| json!([rest, who.into_iter().map(|p| p.1).collect::<Vec<_>>()]));
        assert_eq!(found.unwrap_or_default(), c["result"], "{c}");
    }
    for c in cases!(rules, "tones") {
        let members: Vec<&str> = c["members"].as_array().unwrap().iter().map(|m| m.as_str().unwrap()).collect();
        assert_eq!(json!(tones(&members)), c["result"], "{c}");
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
    db.merge(None, &Reply { cursor: "1.1.x".into(), damaged, ..Reply::default() }, &[], &keys);
    assert_eq!(db.main.digest(&keys), text(&rules["digest"]["sum"]));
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
        let (mut db, mut sent, keys) = (Database::default(), HashMap::new(), Keys::random());
        db.signed_in("s", "u");
        let steps = history["steps"].as_array().unwrap();
        for (i, step) in steps.iter().enumerate() {
            let place = format!("history {}, step {i}", history["seed"]);
            let time = step["at"].as_i64().unwrap();
            db.time = Arc::new(move || time);
            let fields = step.get("fields").map(row).unwrap_or_default();
            if let Some(x) = step.get("add") {
                db.add(None, table(&x[0]), text(&x[1]), fields);
            } else if let Some(x) = step.get("edit") {
                db.edit(table(&x[0]), text(&x[1]), &fields);
            }
            if let Some(id) = step.get("note") {
                db.set_note(text(id), text(&step["text"]), text(&step["start"]));
            }
            if let Some(request) = step.get("send") {
                assert_eq!(text(&request["cursor"]), db.main.cursor, "{place}");
                let mine = db.outgoing(None);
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
                db.merge(None, &reply, &sent[&(number as usize)], &keys);
                db.set_clock(reply.now, steps[number as usize]["at"].as_i64().unwrap());
            }
            if step.get("settle").is_some() {
                db.settle();
            }
            for (t, rows) in step.get("rows").and_then(Value::as_object).into_iter().flatten() {
                for (id, expected) in rows.as_object().unwrap() {
                    let have = db.main.row(Table::parse(t).unwrap(), id);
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
    db.merge(None, &Reply { cursor: "1.1.x".into(), items: vec![(Table::Lists, list)], ..Reply::default() }, &[], &Keys::random());
    db
}

fn task<'a>(title: &'a str) -> NewTask<'a> {
    NewTask { title, ..NewTask::default() }
}

/// The server has taken everything in.
fn accept(db: &mut Database, sent: Option<Vec<(Table, Row)>>) {
    let sent = sent.unwrap_or_else(|| db.outgoing(None));
    let start = db.main.revision();
    let accepted = sent.iter().enumerate().map(|(i, (t, r))| ((*t, r.id().to_string()), start + 1 + i as i64)).collect();
    let rev = start + sent.len() as i64;
    db.merge(None, &Reply { cursor: format!("{rev}.{rev}.x"), accepted, ..Reply::default() }, &sent, &Keys::random());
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

/// The settings are the same on all devices, and they do what those of Microsoft To Do do.
#[test]
fn choices() {
    let (mut db, today) = (seeded(), day(2026, 12, 25));
    let (a, b) = (db.add_task(task("А")).unwrap(), db.add_task(task("Б")).unwrap());
    let home = View::List(db.default_list().unwrap().id().into());
    assert_eq!(ids(&db.open(&home, today)), [&b, &a]); // new ones first
    db.set_important(&a, true);
    assert_eq!(ids(&db.open(&home, today)), [&a, &b]); // an important one goes to the top
    db.choose(Habit::NewBelow, true);
    db.choose(Habit::ImportantFirst, false);
    let c = db.add_task(task("В")).unwrap();
    db.set_important(&c, true);
    assert_eq!(ids(&db.open(&home, today)), [&a, &b, &c]);
    assert_eq!(Habit::ALL.map(|x| db.chosen(x)), [true, false, true, false, false]);

    // Due today: in My Day by itself, unless it is sent away
    db.set_due(&b, Some(today));
    assert!(db.open(&View::MyDay, today).is_empty());
    assert_eq!(ids(&db.suggestions(today).due), [&b]);
    db.choose(Habit::DueInMyDay, true);
    assert_eq!(ids(&db.open(&View::MyDay, today)), [&b]);
    assert!(db.suggestions(today).due.is_empty() && db.open(&View::MyDay, today + 1).is_empty());
    db.set_my_day_on(&b, false, today);
    assert!(db.open(&View::MyDay, today).is_empty() && db.task(&b).unwrap().my_day().is_none());
    db.set_due(&b, Some(today + 1));
    assert_eq!(ids(&db.open(&View::MyDay, today + 1)), [&b]);
    db.set_my_day_on(&b, true, today + 1);
    db.choose(Habit::DueInMyDay, false);
    assert_eq!(ids(&db.open(&View::MyDay, today + 1)), [&b]);

    assert!(db.shows(&View::Important, today) && db.shows(&View::Completed, today));
    db.hide(&View::Important, true);
    db.choose(Habit::HideEmpty, true);
    assert!(!db.shows(&View::Important, today) && !db.shows(&View::Completed, today) && db.shows(&View::Planned, today) && db.shows(&View::MyDay, today));
    db.hide(&View::Important, false);
    assert!(db.shows(&View::Important, today));
    db.set_theme(&View::Important, Some("ocean"));
    assert!(!db.hides(&View::Important));

    db.set_categories(&a, &["Дом".into(), " дача ".into(), "Дом".into(), " ".into()]);
    db.set_categories(&b, &["Работа".into()]);
    assert_eq!((db.task(&a).unwrap().categories(), db.categories()), (vec!["Дом".to_string(), "дача".into()], vec!["дача".to_string(), "Дом".into(), "Работа".into()]));
    assert_eq!(ids(&db.search("РАБО").inside.into_iter().map(|x| x.0).collect::<Vec<_>>()), [&b]);
    assert_eq!(["Дом", "Работа", "Red category"].map(category_tone), [0, 6, 4]);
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
    let sent = db.outgoing(None);
    db.change(Table::Tasks, &id, [("title", "Новое".into())]); // while the request is on its way
    db.set_note(&id, "текст", "");
    accept(&mut db, Some(sent));
    assert_eq!(db.task(&id).unwrap().title(), "Новое");
    let waiting = db.outgoing(None);
    assert_eq!((&waiting[0].1["extra"], waiting[0].1.rev(), &waiting[0].1["base"]["note"]), (&json!(5), db.main.revision(), &json!("")));
    accept(&mut db, None);
    assert!(db.outgoing(None).is_empty() && !db.main.row(Table::Tasks, &id).unwrap().contains_key("base"));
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
    let deletion = db.outgoing(None)[0].1.wire();
    assert!(!deletion.contains_key("title")); // deleted means deleted
    accept(&mut db, None);
    assert!(!db.main.row(Table::Tasks, &id).unwrap().contains_key("title"));
    db.restore(&before);
    let back = &db.outgoing(None)[0].1;
    assert_eq!((back.text("title"), &merge(back, &deletion, true, false)["deleted"]), ("Билеты", &json!(false)));
}

#[test]
fn refused_damaged_and_forgotten_rows() {
    let mut db = seeded();
    let bad = db.add_task(task("bad")).unwrap();
    let sent = db.outgoing(None);
    db.merge(None, &Reply { cursor: "2.2.x".into(), rejected: HashSet::from([(Table::Tasks, bad.clone())]), ..Reply::default() }, &sent, &Keys::random());
    assert!(db.outgoing(None).is_empty() && !db.is_waiting(None) && db.pending() == 1);
    db.change(Table::Tasks, &bad, [("title", "better".into())]);
    assert_eq!(db.outgoing(None).len(), 1);

    let (mut db, keys) = (seeded(), Keys::random());
    let (id, old) = (db.add_task(task("Т")).unwrap(), db.add_task(task("Старая")).unwrap());
    accept(&mut db, None);
    let sum = db.main.digest(&keys);
    // The row on the server cannot be read, but it is here: it goes there again.
    let damaged = HashMap::from([(keys.name(Table::Tasks, &id), 7), ("unknown".into(), 6)]);
    db.merge(None, &Reply { cursor: "7.7.x".into(), damaged, ..Reply::default() }, &[], &keys);
    assert_eq!(db.outgoing(None).iter().map(|(_, r)| r.rev()).collect::<Vec<_>>(), [7]);
    assert_ne!(db.main.digest(&keys), sum);
    accept(&mut db, None);
    // Old deletions are only remembered by their names.
    db.delete(Table::Tasks, &old);
    accept(&mut db, None);
    let before = db.main.digest(&keys);
    db.time = Arc::new(|| now() + 61 * 24 * 3_600_000);
    let now = (db.time)();
    db.main.forget_deletions(&keys, now);
    assert!(db.main.row(Table::Tasks, &old).is_none());
    assert_eq!(db.main.digest(&keys), before);
    assert_eq!(Database::parse(&db.data()).unwrap().main.digest(&keys), before);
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
    assert_eq!((lists(db.main.outgoing(|_, _| false, 5, 1_000_000)), lists(db.main.outgoing(|_, _| false, 6, 1_000_000))), (0, 1));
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
    assert!(db.has_account() && db.main.cursor.is_empty() && db.pending() == 2); // everything is compared with the server
    assert_eq!(Database::parse(&db.data()).unwrap().task("t").unwrap().title(), "Old");
}

pub(crate) fn folder() -> std::path::PathBuf {
    std::env::temp_dir().join(format!("asterleo-{}", random_id()))
}

/// A list of the user, who is "m1" there, and of two others called Anna
pub(crate) fn share_a_list(db: &mut Database) -> String {
    let list = "0000000a-0000-4000-8000-00000000000a";
    db.enter(list, [7; 16], fields([("epoch", 1.into()), ("member", "m1".into()), ("owner", true.into())]));
    let store = &mut db.shared.get_mut(list).unwrap().store;
    store.put(Table::Lists, fields([("id", list.into()), ("updated_at", 1.into()), ("name", "Поездка".into())]));
    for (id, name) in [("m1", "Лев"), ("m2", "Анна Петрова"), ("m3", "Анна")] {
        store.put(Table::People, fields([("id", id.into()), ("updated_at", 1.into()), ("name", name.into())]));
    }
    list.into()
}

#[test]
fn assigned_tasks() {
    let (mut db, today) = (seeded(), day(2026, 12, 27));
    let list = share_a_list(&mut db);
    let new = |title, assignee| NewTask { list: Some(&list), assignee, ..task(title) };
    let (a, b) = (db.add_task(new("Билеты", Some("m2"))).unwrap(), db.add_task(new("Отель", None)).unwrap());
    let who = |db: &Database, id: &str| db.assignee(&db.task(id).unwrap()).map(|(_, name)| name);
    assert_eq!((who(&db, &a).as_deref(), who(&db, &b)), (Some("Анна Петрова"), None));
    assert!(db.open(&View::Assigned, today).is_empty());
    db.assign(&b, Some("m1"));
    assert_eq!(db.open(&View::Assigned, today).iter().map(|t| t.id().to_string()).collect::<Vec<_>>(), [b.clone()]);
    db.set_done(&b, true);
    assert_eq!(db.completer(&db.task(&b).unwrap()), Some(("m1".into(), "Лев".into())));
    assert!(db.open(&View::Assigned, today).is_empty() && db.completer(&db.task(&a).unwrap()).is_none());
    // Somebody who has gone, and a list with other members
    db.assign(&a, Some("m9"));
    assert_eq!(who(&db, &a), None);
    db.assign(&a, Some("m1"));
    let home = db.default_list().unwrap().id().to_string();
    db.change(Table::Tasks, &a, [("list_id", home.into())]);
    assert!(who(&db, &a).is_none() && db.open(&View::Assigned, today).is_empty() && db.task(&a).is_some());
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
    assert!(db.main.row(Table::Views, &named("home/myday")).is_some());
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
    db.merge(None, &given("known", 5), &[], &Keys::random());
    assert_eq!(db.pending(), before);
    db.merge(None, &given("older", 6), &[], &Keys::random());
    let now = db.main.row(Table::Tasks, "r1").unwrap();
    assert!(same_rows(&now.wire(), &row(&c["known"])) && now.rev() == 6 && db.pending() == before + 1, "{now:?}");
    let year_2100 = 4_102_444_800_000;
    db.set_clock(i64::MAX, 0);
    assert!(((db.time)() + db.clock - year_2100).abs() < 10_000);
}

// ---------- Shared lists ----------

#[test]
fn links_and_envelopes() {
    let rules = &shared("rules.json")["shared"];
    let keys = |v: &Value| Keys::from_secret(crate::keys::unhex(text(v)).unwrap());
    for c in cases!(rules, "words") {
        assert_eq!(keys(&c["secret"]).word, text(&c["word"]));
    }
    for c in cases!(rules, "links") {
        let link = Link { list: text(&c["id"]).into(), secret: keys(&c["secret"]).secret };
        assert_eq!(link.text(text(&c["web"])).unwrap(), text(&c["link"]));
        assert_eq!(Link::find(text(&c["link"])), Some(link));
    }
    for c in cases!(rules, "found") {
        assert_eq!(Link::find(text(&c[0])).is_some(), c[1] == true, "{c}");
    }
    let open = |c: &Value, envelope: &str| crate::shared::open_key(text(&c["private"]), text(&c["public"]), text(&c["list"]), text(&c["check"]), envelope);
    for c in cases!(rules, "envelopes") {
        assert_eq!(open(c, text(&c["envelope"])).map(|s| hex(&s)).as_deref(), c["secret"].as_str(), "{c}");
    }
    let (a, b) = (&rules["envelopes"][0], &rules["envelopes"][1]);
    let sealed = crate::shared::seal_key(text(&a["private"]), text(&a["public"]), text(&a["list"]), &keys(&a["secret"])).unwrap();
    assert_eq!(open(b, &sealed), Some(keys(&a["secret"]).secret));
    assert!(crate::shared::Pair::random().public.len() == 86);
    for c in cases!(rules, "names") {
        assert_eq!(keys(&rules["words"][0]["secret"]).name(Table::parse(text(&c["table"])).unwrap(), text(&c["id"])), text(&c["name"]));
    }
}

struct Pocket(std::sync::Mutex<Option<String>>, [u8; 16]);

impl TokenStore for Pocket {
    fn token(&self) -> Option<String> {
        self.0.lock().unwrap().clone()
    }
    fn set_token(&self, token: Option<&str>) {
        *self.0.lock().unwrap() = token.map(Into::into);
    }
    fn secret(&self, _: &str) -> Option<[u8; 16]> {
        Some(self.1)
    }
    fn set_secret(&self, _: Option<&[u8; 16]>, _: &str) {}
}

/// What the operator has signed, and rows that a newer app has sealed
#[test]
fn signed_messages() {
    let rules = &shared("rules.json")["signed"];
    let keys: Vec<String> = rules["keys"].as_array().unwrap().iter().map(|k| text(k).into()).collect();
    for x in cases!(rules, "moved") {
        let expected = x["result"].as_array().map(|r| (text(&r[0]).to_string(), r[1].as_i64().unwrap()));
        assert_eq!(crate::moved(text(&x["line"]), &keys, text(&x["here"]), x["number"].as_i64().unwrap()), expected, "{x}");
    }
    for x in cases!(rules, "updates") {
        let expected = x["result"].as_object().map(|r| Update { version: r.text("version").into(), address: r.text("address").into(), size: r["size"].as_u64().unwrap(), sha256: r.text("sha256").into() });
        assert_eq!(crate::update(text(&x["line"]), &keys, text(&x["version"])), expected, "{x}");
    }
    assert_eq!(crate::moved(text(&rules["moved"][0]["line"]), &[], "https://api.old.example", 0), None);
    for x in cases!(shared("rules.json"), "newer") {
        assert_eq!(Keys::is_newer(text(&x[0])), x[1] == true, "{x}");
    }
    Service::built_in().keys.iter().for_each(|k| assert_eq!(k.len(), 86)); // the file can be read
    assert!(Service::built_in().update.starts_with("https://"));
}

#[derive(Default)]
struct Safe(std::sync::Mutex<std::collections::HashMap<String, [u8; 16]>>);

impl TokenStore for Safe {
    fn token(&self) -> Option<String> {
        Some("token".into())
    }
    fn set_token(&self, _: Option<&str>) {}
    fn secret(&self, account: &str) -> Option<[u8; 16]> {
        self.0.lock().unwrap().get(account).copied()
    }
    fn set_secret(&self, secret: Option<&[u8; 16]>, account: &str) {
        self.0.lock().unwrap().insert(account.into(), *secret.unwrap());
    }
}

/// An app that has lost its server finds the new one on another page, and takes the account and its key along.
#[test]
fn a_new_address() {
    use std::io::{Read, Write};
    let rules = &shared("rules.json")["signed"];
    let (line, forged) = (text(&rules["moved"][0]["line"]).to_string(), text(&rules["moved"][4]["line"]).to_string());
    let page = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let place = format!("http://{}/moved.txt", page.local_addr().unwrap());
    let answer = format!("{forged}\n{line}\n");
    std::thread::spawn(move || {
        for mut s in page.incoming().flatten() {
            let _ = s.read(&mut [0; 4096]);
            let _ = write!(s, "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{answer}", answer.len());
        }
    });
    let folder = std::env::temp_dir().join(format!("asterleo-{}", crate::random_id()));
    let mut s = Syncer::new(Storage::new(&folder), std::sync::Arc::new(Safe::default()), true);
    let keys = rules["keys"].as_array().unwrap().iter().map(|k| text(k).into()).collect();
    (s.public, s.service) = ("https://api.old.example".into(), Service { keys, places: vec!["http://127.0.0.1:1/x".into(), place], ..Service::default() });
    s.sign_in(&SignIn { server: "https://todo.example.com".into(), username: "anna".into(), token: "token".into() });
    assert!(s.look_for_server() == Some(false) && !s.follow(&line)); // the user has a server of their own
    s.sign_in(&SignIn { server: "https://api.old.example".into(), username: "anna".into(), token: "token".into() });
    s.tokens.set_secret(Some(&[7; 16]), "anna https://api.old.example");
    s.storage.edit(|db| {
        let list = db.add_list("Дом", None);
        db.add_task(NewTask { list: Some(&list), ..task("Налоги") })
    });
    let before = s.storage.read();
    assert!(!s.follow(&forged) && !s.follow("https://evil.example"));
    assert_eq!(s.look_for_server(), Some(true));
    let db = s.storage.read();
    assert_eq!((db.server.as_str(), db.username.as_str(), db.tasks().len(), s.keys().unwrap().secret), ("https://api.new.example", "anna", 1, [7; 16]));
    assert!(db.session != before.session && s.public_server() == "https://api.new.example");
    assert!(!s.follow(&line)); // it counts once
    // Without an account the next sign-in goes to the new address at once.
    s.sign_out(false);
    assert_eq!((s.storage.read().server.as_str(), s.public_server().as_str()), ("https://api.new.example", "https://api.new.example"));
    s.service.places.clear();
    assert_eq!(s.look_for_server(), None);
    let _ = std::fs::remove_dir_all(folder);
}

/// Only the very file that the operator has signed becomes an installer.
#[test]
fn a_new_version() {
    use std::io::{Read, Write};
    let file: std::sync::Arc<Vec<u8>> = std::sync::Arc::new((0..300_000u32).map(|i| (i * 7 % 251) as u8).collect());
    let page = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}/", page.local_addr().unwrap());
    let content = file.clone();
    std::thread::spawn(move || {
        for mut s in page.incoming().flatten() {
            let mut asked = [0; 4096];
            let n = s.read(&mut asked).unwrap_or(0);
            let asked = String::from_utf8_lossy(&asked[..n]).into_owned();
            let mut body = content.to_vec();
            if asked.contains("/longer") { body.push(1) }
            if asked.contains("/shorter") { body.truncate(299_999) }
            if asked.contains("/other") { body[77] ^= 1 }
            // One that breaks off promises more than it gives.
            let length = if asked.contains("/broken") { std::mem::take(&mut body).len() } else { body.len() };
            let status = if asked.contains("/missing") { 404 } else { 200 };
            let _ = write!(s, "HTTP/1.1 {status} X\r\nContent-Length: {length}\r\nConnection: close\r\n\r\n").and_then(|()| s.write_all(&body));
        }
    });
    let folder = std::env::temp_dir().join(format!("asterleo-{}", crate::random_id()));
    let s = Syncer::new(Storage::new(&folder), std::sync::Arc::new(Safe::default()), true);
    let sum = { use sha2::Digest; crate::keys::hex(&sha2::Sha256::digest(&*file)) };
    let load = |name: &str| s.load_update(&Update { version: "2.0.0".into(), address: format!("{address}{name}"), size: 300_000, sha256: sum.clone() }, &folder.join("update"), |part| assert!(part > 0.0 && part <= 1.0));
    for bad in ["longer", "shorter", "other", "broken", "missing"] {
        assert_eq!(load(bad), None, "{bad}");
        assert!(!folder.join("update").read_dir().unwrap().flatten().any(|f| f.path().extension().is_some_and(|e| e == "exe")));
    }
    let ready = load("right").unwrap();
    assert_eq!((ready.file_name().unwrap().to_str(), std::fs::read(&ready).unwrap() == *file), (Some("Asterleo-Setup-2.0.0.exe"), true));
    let _ = std::fs::remove_dir_all(folder);
}

#[test]
fn notices() {
    let mut db = seeded();
    let today = Day::parse("2027-03-01").unwrap();
    assert_eq!(db.notice(None, today), None);
    db.set("ends", "2027-05-01");
    assert_eq!(db.notice(None, today), None);
    let last = Day::parse("2027-04-30").unwrap();
    db.set("ends", "2027-04-30");
    assert_eq!(db.notice(Some(&ApiError::Offline), today), Some(Notice::Ends(last)));
    assert_eq!(db.notice(Some(&ApiError::OldApp), today), Some(Notice::Outdated));
    assert_eq!(db.notice(Some(&ApiError::Moved("https://todo.example.com".into())), today), Some(Notice::Moved("https://todo.example.com".into())));
    for wrong in ["http://todo.example.com", "https://todo.example.com/", "https://me@todo.example.com", "abc.def", ""] {
        assert_eq!(db.notice(Some(&ApiError::Moved(wrong.into())), today), Some(Notice::Outdated), "{wrong}");
    }
}

/// How files are sealed and named, and which fields of a row are files
#[test]
fn files_of_tasks() {
    use crate::files::{files, needed};
    let rules = &shared("rules.json")["files"];
    let whole: Vec<u8> = (0..(1u64 << 20) + 5).map(|i| (i * i % 251) as u8).collect();
    for x in cases!(rules, "parts") {
        let n = |f: &str| x[f].as_u64().unwrap();
        let f = Attachment { id: text(&rules["id"]).into(), name: String::new(), size: n("size"), key: crate::keys::unhex(text(&rules["key"])).unwrap(), at: 0 };
        let (from, to) = ((n("part") << 20).min(f.size) as usize, ((n("part") + 1) << 20).min(f.size) as usize);
        let sealed = f.seal(n("part"), whole[from..to].to_vec(), crate::keys::unhex(text(&rules["nonce"])).unwrap());
        assert_eq!((f.length(), sealed.len() as u64, crate::keys::hex(&sha256(&sealed)).as_str()), (n("length"), n("sealed"), text(&x["sha256"])));
        assert_eq!(f.open(n("part"), &sealed).as_deref(), Some(&whole[from..to]));
        assert!(f.open(n("part") + 1, &sealed).is_none() && f.open(n("part"), &sealed[1..]).is_none() && f.open(0, &[]).is_none());
        assert!(Attachment { size: f.size + (1 << 15), ..f.clone() }.open(n("part"), &sealed).is_none());
    }
    for x in cases!(rules, "imported") {
        let (id, key) = Keys::from_secret(crate::keys::unhex(text(&x["secret"])).unwrap()).file(text(&x["source"]));
        assert_eq!((id.as_str(), url_safe(key).as_str()), (text(&x["id"]), text(&x["key"])));
    }
    let mut r = row(&rules["row"]);
    let found: Vec<Value> = files(&r).iter().map(|f| json!({"id": f.id, "name": f.name, "size": f.size, "key": url_safe(f.key), "at": f.at})).collect();
    assert_eq!((json!(found), json!(needed(&r))), (rules["files"].clone(), rules["needed"].clone()));
    assert!(same_rows(&r.wire(), &row(&rules["wire"][1])));
    r.insert("deleted".into(), true.into());
    assert!(same_rows(&r.wire(), &row(&rules["wire"][0])) && needed(&r).is_empty());
    for x in cases!(rules, "names") {
        assert_eq!(file_name(text(&x[0])), text(&x[1]));
    }
    for x in cases!(rules, "sizes") {
        assert_eq!(size_text(x[0].as_u64().unwrap()), (text(&x[1]).into(), x[2] == "MB"), "{}", x[0]);
    }
}

#[test]
fn room_for_files() {
    let mut db = seeded();
    let id = db.add_task(task("Налоги")).unwrap();
    assert!(!db.allows_files());
    db.room = Some(Room { used: 100, limit: 250 << 20, file: 50 << 20, task: 50 << 20 });
    assert_eq!((db.allows_files(), db.check_file(&id, 50 << 20), db.check_file(&id, (50 << 20) + 1)), (true, Ok(()), Err(NoRoom::TooLarge)));
    let one = db.add_upload(&id, "a/b.pdf", 30 << 20, None);
    assert_eq!((one.name.as_str(), db.check_file(&id, 20 << 20), db.check_file(&id, 21 << 20)), ("a_b.pdf", Ok(()), Err(NoRoom::TaskFull)));
    db.room = Some(Room { used: 215 << 20, ..db.room.unwrap() });
    assert_eq!((db.check_file("another", 5 << 20), db.check_file("another", 6 << 20)), (Ok(()), Err(NoRoom::Full)));
    // The data file keeps what is waiting, and another account does not get it.
    let mut again = Database::parse(&db.data()).unwrap();
    assert_eq!((&again.uploads, again.room), (&db.uploads, db.room));
    again.remove_file(&id, &one.id);
    assert_eq!((again.uploads_of(&id).count(), again.uploads.len()), (0, 1)); // the server has to hear of it
    again.sign_out();
    assert!(again.uploads.is_empty() && again.room.is_none());
}

/// What the server hears and answers in one step
#[derive(Default)]
struct Script {
    place: String,
    requests: std::collections::VecDeque<Value>,
    /// Secrets by what the server knows of them
    keys: HashMap<String, Keys>,
}

impl Script {
    /// The rows of a request, in the order of the script
    fn opened(&self, body: &Value) -> Vec<Value> {
        let keys = &self.keys[body.get("key").or(body.get("word")).and_then(Value::as_str).unwrap()];
        let mut rows: Vec<(Table, Row, Value, Option<Value>)> = cases!(body, "items").iter().map(|x| {
            let (t, row) = keys.open(text(&x["id"]), text(&x["data"])).unwrap();
            (t, row, x["rev"].clone(), x.get("files").cloned())
        }).collect();
        rows.sort_by(|a, b| (a.0.name(), a.1.id()).cmp(&(b.0.name(), b.1.id())));
        rows.into_iter().map(|(t, row, rev, files)| files.map_or(json!([t.name(), rev, row]), |files| json!([t.name(), rev, row, files]))).collect()
    }

    fn answer(&mut self, path: &str, body: Option<&Value>, word: Option<&str>) -> Option<(u16, Value)> {
        let place = &self.place;
        let next = self.requests.pop_front().unwrap_or_else(|| panic!("{place}: nobody expects {path} {body:?}"));
        assert_eq!((path, word), (text(&next["path"]), next["word"].as_str()), "{place}, instead of {next}");
        let mut mine = body.cloned().unwrap_or(Value::Null);
        if mine.get("items").is_some() {
            mine["items"] = self.opened(body.unwrap()).into();
        }
        if let Some(envelopes) = mine.get("envelopes") {
            let mut names: Vec<String> = envelopes.as_object().unwrap().keys().cloned().collect();
            names.sort();
            mine["envelopes"] = names.into();
        }
        let expected = next.get("body").unwrap_or(&Value::Null);
        assert!(same(&mine, expected), "{place}, {path}:\n{mine}\n{expected}");
        match next["status"].as_u64() {
            Some(0) => None,
            Some(status) => Some((status as u16, json!({}))),
            None => Some((200, next["reply"].clone())),
        }
    }
}

/// What devices did with shared lists in the tests of server/tests/test_spaces.py: every request, and the rows after it.
#[test]
fn shared_histories() {
    use std::sync::Mutex;
    use std::sync::atomic::{AtomicI64, Ordering};
    let all = shared("shared.json");
    let mut keys = HashMap::new();
    for device in all.as_array().unwrap() {
        for k in cases!(device, "known").iter().chain([&device["secret"]]).map(|s| Keys::from_secret(crate::keys::unhex(text(s)).unwrap())) {
            keys.insert(k.check.clone(), k.clone());
            keys.insert(k.word.clone(), k);
        }
    }
    let folder = std::env::temp_dir().join(format!("asterleo-shared-{}", std::process::id()));
    for (n, device) in all.as_array().unwrap().iter().enumerate() {
        let (time, script) = (Arc::new(AtomicI64::new(0)), Arc::new(Mutex::new(Script { keys: keys.clone(), ..Script::default() })));
        let clock = time.clone();
        let storage = Storage::with_clock(folder.join(n.to_string()), Some(Arc::new(move || clock.load(Ordering::SeqCst))));
        storage.edit(|db| db.signed_in("https://s", "u"));
        let mut syncer = Syncer::new(storage, Arc::new(Pocket(Mutex::new(Some("t".into())), crate::keys::unhex(text(&device["secret"])).unwrap())), false);
        let server = script.clone();
        syncer.stand_in = Some(Arc::new(move |path, body, word| server.lock().unwrap().answer(path, body, word)));
        for (i, step) in cases!(device, "steps").iter().enumerate() {
            let place = format!("{} (device {n}), step {i}, {}", device["name"], step["do"]);
            time.store(step["at"].as_i64().unwrap(), Ordering::SeqCst);
            {
                let mut s = script.lock().unwrap();
                s.place = place.clone();
                s.requests = step.get("http").and_then(Value::as_array).into_iter().flatten().cloned().collect();
            }
            let mut with = step.get("with").map(row).unwrap_or_default();
            let mut take = |f: &str| with.remove(f).unwrap_or(Value::Null);
            let (id, table) = (take("id"), Table::parse(text(&take("table"))));
            let id = text(&id);
            let edit = |body: &mut dyn FnMut(&mut Database)| {
                syncer.storage.edit(|db| body(db));
                Ok(())
            };
            let secret = |v: Value| crate::keys::unhex(text(&v)).unwrap();
            let pair = |v: Value| crate::shared::Pair { private: text(&v[0]).into(), public: text(&v[1]).into() };
            let done = match text(&step["do"]) {
                "add" => edit(&mut |db| db.add(None, table.unwrap(), id, with.clone())),
                "new_task" => {
                    let list = take("list_id");
                    edit(&mut |db| db.put_task(id, text(&list), with.clone()))
                }
                "new_step" => {
                    let task = take("task_id");
                    edit(&mut |db| db.put_step(id, text(&task), with.clone()))
                }
                "change" => edit(&mut |db| db.apply(table.unwrap(), id, with.clone())),
                "note" => edit(&mut |db| db.set_note(id, text(&with["text"]), text(&with["start"]))),
                "finish" => {
                    let next = take("next_id");
                    let now = step["at"].as_i64().unwrap();
                    edit(&mut |db| db.finish(id, true, now, next.as_str().map(|next| (next, with.clone()))))
                }
                "share" => syncer.share_with(id, text(&take("name")), secret(take("secret")), text(&take("member")).into(), pair(take("pair"))),
                "join" => match Link::find(text(&take("text"))) {
                    Some(link) => syncer.join_with(&link, text(&take("name")), text(&take("member")).into(), pair(take("pair"))),
                    None => Ok(()),
                },
                "remove" => {
                    let who: Vec<String> = take("who").as_array().unwrap().iter().map(|m| text(m).into()).collect();
                    syncer.remove_with(id, &who, secret(take("secret")))
                }
                "leave" => syncer.leave(id, true),
                "sync" => syncer.sync(take("check") == true),
                other => panic!("{other}"),
            };
            assert_eq!(done.is_err(), step["fails"] == true, "{place}: {done:?}");
            assert!(script.lock().unwrap().requests.is_empty(), "{place}: {:?} was not sent", script.lock().unwrap().requests[0]["path"]);
            let db = syncer.storage.read();
            assert_eq!(db.shared.keys().cloned().collect::<HashSet<_>>(), cases!(step, "stores").iter().map(|s| text(s).to_string()).collect(), "{place}");
            for (list, tables) in step.get("rows").and_then(Value::as_object).into_iter().flatten() {
                for (t, rows) in tables.as_object().unwrap() {
                    for (id, expected) in rows.as_object().unwrap() {
                        let have = db.store(Some(list.as_str()).filter(|l| !l.is_empty())).unwrap().row(Table::parse(t).unwrap(), id);
                        assert!(have.is_some_and(|r| same_rows(r, expected.as_object().unwrap())), "{place}, {list} {t} {id}:\n{}\n{expected}", json!(have));
                    }
                }
            }
            let locked: Vec<&str> = db.shared.iter().filter(|(_, s)| s.locked).map(|(id, _)| id.as_str()).collect();
            assert_eq!((json!(db.pending()), json!(locked)), (step["pending"].clone(), step.get("locked").cloned().unwrap_or(json!([]))), "{place}");
            // The file keeps everything.
            assert_eq!(serde_json::from_slice::<Value>(&Database::parse(&db.data()).unwrap().data()).unwrap()["shared"].as_object().unwrap().len(), db.shared.len());
        }
        let db = syncer.storage.read();
        for (name, mine) in [("tasks", db.tasks().into_iter().map(|x| x.0).collect::<Vec<Row>>()), ("lists", db.lists().into_iter().map(|x| x.0).collect()), ("todo", db.steps().into_iter().map(|x| x.0).collect())] {
            assert!(same(&json!(mine), &device[name]), "{} (device {n}):\n{}\n{}", device["name"], json!(mine), device[name]);
        }
    }
    let _ = std::fs::remove_dir_all(folder);
}

// The draft of a note, the same as NoteDraftTest.kt

fn draft(note: &str, from: usize, to: usize) -> NoteDraft {
    let mut d = NoteDraft::new(note);
    if from < usize::MAX {
        (d.from, d.to) = (from, to);
    }
    d
}

fn at_end(note: &str) -> NoteDraft {
    draft(note, usize::MAX, 0)
}

/// Puts a text in the place of what is chosen, as a text field does.
fn put(d: &mut NoteDraft, from: usize, new: &str, typing: Option<u8>) {
    let (mut text, new): (Vec<u16>, Vec<u16>) = (d.text().encode_utf16().collect(), new.encode_utf16().collect());
    let to = from + new.len();
    text.splice(from..d.to, new);
    d.type_text(&String::from_utf16(&text).unwrap(), to, to, typing);
}

fn type_in(d: &mut NoteDraft, text: &str, typing: Option<u8>) {
    for c in text.chars() {
        put(d, d.from, &c.to_string(), typing);
    }
}

fn back(d: &mut NoteDraft) {
    let text: Vec<u16> = d.text().encode_utf16().collect();
    let one = if d.from > 1 && (0xDC00..0xE000).contains(&text[d.from - 1]) { 2 } else { 1 };
    put(d, if d.from < d.to { d.from } else { d.from - one }, "", None);
}

fn after(mut d: NoteDraft, change: impl Fn(&mut NoteDraft)) -> NoteDraft {
    change(&mut d);
    d
}

#[test]
fn draft_typing() {
    let mut d = at_end("");
    type_in(&mut d, "План на ", None);
    type_in(&mut d, "неделю", Some(BOLD));
    type_in(&mut d, ", см. www.a.b", Some(0));
    type_in(&mut d, "\n- хлеб\n2 * 3\n", None);
    assert_eq!(d.note(""), "План на **неделю**, см. www.a.b\n- хлеб\n- 2 * 3\n- ");
    assert_eq!(after(d, |d| type_in(d, "\nконец", None)).text(), "План на неделю, см. www.a.b\n• хлеб\n• 2 * 3\nконец");
    assert_eq!(after(at_end(""), |d| { type_in(d, "1. раз\nдва\n", None); back(d) }).text(), "1. раз\n2. два\n");
    assert_eq!(after(draft("- a\n- b", 6, 6), back).text(), "• a\nb");
}

#[test]
fn draft_buttons() {
    let word = || draft("один два три\nещё", 5, 8);
    let all = || draft("один два три\nещё", 0, 16);
    assert_eq!(after(word(), |d| d.toggle(BOLD)).note("один два три\nещё"), "один **два** три\nещё");
    assert_eq!(after(word(), |d| { d.toggle(BOLD); d.toggle(BOLD) }).note(""), "один два три\nещё");
    assert_eq!(after(word(), |d| d.set_link("https://a.b")).note(""), "один [два](https://a.b) три\nещё");
    assert_eq!(after(word(), |d| d.become_kind(LineKind::Heading)).note(""), "# один два три\nещё");
    assert_eq!(after(word(), |d| { d.become_kind(LineKind::Subheading); d.become_kind(LineKind::Text) }).note(""), "один два три\nещё");
    let (bullet, number) = (Some(LineKind::Bullet), Some(LineKind::Number));
    assert_eq!(after(all(), |d| d.toggle_list(number)).note(""), "1. один два три\n2. ещё");
    assert_eq!(after(all(), |d| { d.toggle_list(number); d.toggle_list(bullet) }).note(""), "- один два три\n- ещё");
    assert_eq!(after(all(), |d| { d.toggle_list(bullet); d.toggle_list(bullet) }).note(""), "один два три\nещё");
    assert_eq!(after(all(), |d| { d.toggle_list(bullet); d.become_kind(LineKind::Subheading) }).note(""), "## один два три\n## ещё");
    assert_eq!(after(at_end("# a"), |d| type_in(d, "\nb", None)).note(""), "# a\nb");
    assert_eq!(after(at_end("[a](https://b.c)"), |d| type_in(d, "d", None)).note(""), "[a](https://b.c)d");
    // An address is a link by itself, also after it has been changed.
    assert_eq!(after(draft("https://a.b/c", 12, 12), |d| type_in(d, "x", None)).note(""), "https://a.b/xc");
    assert_eq!(at_end("https://a.b").link(), "https://a.b");
    assert_eq!(after(draft("[ab](https://a.b) e", 1, 1), |d| d.set_link("https://c.d")).note(""), "[ab](https://c.d) e");
    assert_eq!(after(at_end("a "), |d| d.set_link("https://c.d")).note(""), "a https://c.d");
    assert_eq!(after(draft("[ab](https://a.b) e", 1, 1), |d| d.set_link("")).note(""), "ab e");
}

/// Whatever happens, the text is what the field has, and the note says the same.
#[test]
fn draft_anything() {
    let mut state = 7u64;
    let mut random = |n: usize| {
        state = state.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((state >> 33) as usize) % n
    };
    let bits = ["a", "б ", "\n", "* ", "- ", "1. ", "• ", "**", "🙂", "https://a.b", "# ", " ", "x"];
    for _ in 0..3000 {
        let some = |random: &mut dyn FnMut(usize) -> usize| (0..random(8)).map(|_| bits[random(bits.len())]).collect::<String>();
        let start = some(&mut random);
        let mut d = NoteDraft::new(&start);
        assert_eq!(d.note(&start), start);
        for _ in 0..1 + random(11) {
            let units: Vec<u16> = d.text().encode_utf16().collect();
            let whole = |i: usize| if units.get(i).is_some_and(|u| (0xDC00..0xE000).contains(u)) { i - 1 } else { i };
            let a = whole(random(d.len() + 1));
            let b = a.max(whole(a + random(d.len() + 1 - a)));
            (d.from, d.to) = (a, b);
            match random(10) {
                0 => d.toggle([BOLD, ITALIC, UNDERLINE][random(3)]),
                1 => d.become_kind([LineKind::Text, LineKind::Heading, LineKind::Subheading][random(3)]),
                2 => d.toggle_list(Some([LineKind::Bullet, LineKind::Number][random(2)])),
                3 => d.set_link("https://x.y"),
                4 if b > 0 => back(&mut d),
                5 => d.follow(&some(&mut random)),
                _ => put(&mut d, a, bits[random(bits.len())], None),
            }
            assert_eq!(d.stretches().last().map_or(0, |x| x.0.end), d.len());
            assert!(d.from <= d.to && d.to <= d.len());
        }
        let note = d.note(&start);
        assert_eq!(plain_note(&note), d.text());
        assert_eq!(NoteDraft::new(&note).note(&note), note);
    }
}

#[test]
fn addresses_end_with_the_line() {
    let draft = NoteDraft::new("см. https://example.com/seats_1\nИ [гостиница](https://example.com/hotel) рядом");
    assert_eq!(draft.addresses(), [4..31]);
    assert_eq!(draft.stretches().iter().map(|(r, i)| (r.clone(), i.link.as_str())).collect::<Vec<_>>(), [(0..34, ""), (34..43, "https://example.com/hotel"), (43..49, "")]);
}

#[test]
fn activity_of_others() {
    let rules = &shared("rules.json")["activity"];
    let words = [(Deed::Assigned, "assigned"), (Deed::Completed, "completed"), (Deed::Added, "added")];
    for c in cases!(rules, "happened") {
        let (new, old) = (row(&c["new"]), c["old"].is_object().then(|| row(&c["old"])).filter(|r| !r.is_deleted()));
        let old = old.as_ref().map(|r| (r.flag("is_completed"), r.get("assigned_to").and_then(Value::as_str)));
        let found = crate::activity::happened(old, &new, "me", c["since"].as_i64().unwrap());
        assert_eq!(found.map_or(Value::Null, |(deed, who, _)| json!([words.iter().find(|w| w.0 == deed).unwrap().1, who])), c["result"], "{c}");
    }
    for c in cases!(rules, "worth") {
        assert_eq!(crate::activity::worth_telling(&row(&c["row"]), "me", c["told"].as_i64().unwrap()), c["result"] == true, "{c}");
    }
}
