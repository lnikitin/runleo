/** Rules that the server and all apps share: tests/rules.json and tests/histories.json. */

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { happened, worthTelling } from "../src/core/activity.ts";
import { Database } from "../src/core/database.ts";
import { fileName, filesOf, lengthOf, needed, openPart, sealPart, sizeText } from "../src/core/files.ts";
import { day, dayAt, isoDay, later, nextMonday, parseDay, timeOn, weekday } from "../src/core/day.ts";
import { hex, named, sha1, sha256, unhex, urlSafe, utf8 } from "../src/core/hash.ts";
import type { View } from "../src/core/entities.ts";
import { convert, imported, marks } from "../src/core/import.ts";
import { Keys, isNewer, qrText, readCode, recoveryCode } from "../src/core/keys.ts";
import { findLink, linkText, newPair, openKey, sealKey } from "../src/core/links.ts";
import { categories, categoryTone, choose, chosen, hide, hides, setCategories, setImportant, setMyDay, shows, CHOICES, type Choice } from "../src/core/choices.ts";
import { editedNote, noteOfPage, plainNote, readNote, received, writeNote } from "../src/core/marks.ts";
import { joinText, mergeText } from "../src/core/notes.ts";
import * as queries from "../src/core/queries.ts";
import { encodeRule, every, nextDay, parseRule } from "../src/core/recurrence.ts";
import { type Row, type Table, merge, revOf, same, textOf, version, wire } from "../src/core/rows.ts";
import type { Reply } from "../src/core/rowstore.ts";
import { Store } from "../src/core/store.ts";
import { Syncer } from "../src/core/sync.ts";

const shared = (name: string): any => JSON.parse(readFileSync(new URL(`../../tests/${name}`, import.meta.url), "utf8"));
const rules = shared("rules.json");
const anyKeys = await Keys.fromSecret(new Uint8Array(16));
const reply = (r: Partial<Reply>): Reply => ({ cursor: "", more: false, reset: false, now: 0, copy: 0, accepted: new Map(), items: [], rejected: new Set(), damaged: new Map(), newer: new Map(), digest: null, ...r });

/** The time zone of the program */
function inZone<T>(zone: string, body: () => T): T {
  const old = process.env.TZ;
  process.env.TZ = zone;
  try { return body(); } finally {
    if (old === undefined) delete process.env.TZ;
    else process.env.TZ = old;
  }
}

test("hashes", async () => {
  for (const length of [0, 1, 55, 56, 63, 64, 65, 1000]) {
    const data = crypto.getRandomValues(new Uint8Array(length));
    assert.equal(hex(sha256(data)), hex(new Uint8Array(await crypto.subtle.digest("SHA-256", data))));
    assert.equal(hex(sha1(data)), hex(new Uint8Array(await crypto.subtle.digest("SHA-1", data))));
  }
});

test("days", () => {
  assert.equal(day(1970, 1, 1), 0);
  assert.deepEqual([weekday(day(2026, 12, 25)), weekday(day(1969, 12, 28))], [5, 7]);
  assert.equal(isoDay(day(2026, 14, 0)), "2027-01-31");
  assert.equal(parseDay("2028-02-29T10:00"), day(2028, 2, 29));
  assert.equal(parseDay("tomorrow"), null);
  assert.deepEqual([isoDay(nextMonday(day(2026, 12, 27))), isoDay(nextMonday(day(2026, 12, 28)))], ["2026-12-28", "2027-01-04"]);
  // The clock goes back on 25 October 2026 and forward on 28 March 2027.
  inZone("Europe/Berlin", () => {
    assert.equal(later(timeOn(day(2026, 10, 24), 9), 1), timeOn(day(2026, 10, 25), 9));
    assert.equal(timeOn(day(2027, 3, 28), 2, 30), timeOn(day(2027, 3, 28), 3, 30));
  });
  assert.equal(inZone("Asia/Manila", () => isoDay(dayAt(1_798_131_600_000))), "2026-12-25");
});

test("an old version does not come back", () => {
  const { known, older } = rules.rollback, db = new Database(), given = (row: Row, rev: number) => reply({ cursor: `${rev}.${rev}.x`, items: [["tasks", { ...row, rev }]] });
  db.merge(null, given(known, 5), [], anyKeys);
  const before = db.pending;
  db.merge(null, given(older, 6), [], anyKeys);
  const now = db.main.row("tasks", "r1")!;
  assert.ok(same(wire(now), known) && revOf(now) === 6);
  assert.deepEqual([before, db.pending], [0, 1]);
  db.setClock(9e15, 0);
  assert.ok(Math.abs(db.time() + db.clock - 4_102_444_800_000) < 10_000);
});

test("rules", () => {
  for (const [name, id] of Object.entries(rules.identifiers)) assert.equal(named(name), id);
  for (const c of rules.recurrence) {
    const rule = parseRule(JSON.stringify(c.rule))!, due = parseDay(c.due)!;
    assert.equal(isoDay(nextDay(rule, due, parseDay(c.today) ?? due)), c.next, JSON.stringify(c));
    assert.deepEqual(parseRule(encodeRule(rule)), rule);
  }
  for (const c of rules.merge) {
    const merged = merge(c.local, c.remote, c.linear === true, c.copied === true);
    assert.ok(same(merged, c.result), `${c.name}: ${JSON.stringify(merged)}`);
  }
  for (const c of rules.notes) assert.equal(mergeText(c.base, c.ours, c.theirs), c.result);
  const people = ["Анна Петрова", "Lev", "Петя", "anna"].map((name) => ({ id: name, name, tone: 0 }));
  for (const c of rules.marks.read) {
    assert.deepEqual(readNote(c.note), c.lines, c.note);
    assert.deepEqual([plainNote(c.note), writeNote(c.lines)], [c.plain, c.again], c.note);
  }
  for (const c of rules.marks.write) assert.equal(writeNote(c.lines), c.note, JSON.stringify(c.lines));
  for (const c of rules.marks.received) assert.deepEqual(Object.values(received(...(c.given as [string, string, string]))), c.result);
  for (const c of rules.marks.edited) assert.equal(editedNote(c.note, c.lines), c.result);
  for (const c of rules.marks.pages) assert.equal(writeNote(noteOfPage(c.page)), c.note, c.page);
  for (const c of rules.mentions) {
    const m = queries.mention(c.text, people);
    assert.deepEqual(m && [m.rest, m.found.map((p) => p.name)], c.result, c.text);
  }
  for (const c of rules.tones) assert.deepEqual(queries.tones(c.members), c.result);
  for (const c of rules.joined) assert.equal(joinText(c.a, c.b), c.result);
  for (const c of rules.versions) assert.equal(version({ note: c.note, updated_at: c.at }), c.mark);
  assert.equal(mergeText("a\r\nb", "a\r\nb\nc", "a\nb"), "a\nb\nc");
});

test("encryption", async () => {
  for (const c of rules.codes) {
    const secret = readCode(c.code)!;
    assert.deepEqual([hex(secret), recoveryCode(secret)], [c.secret, c.code]);
    assert.deepEqual(readCode(` ${qrText(c.code).toLowerCase().replaceAll("0", "o").replaceAll("1", "l")}\n`), secret);
  }
  for (const wrong of rules.wrong_codes) assert.equal(readCode(wrong), null, wrong);
  const c = rules.encryption, keys = await Keys.fromSecret(readCode(rules.codes[0].code)!);
  assert.equal(keys.check, c.check);
  for (const r of c.rows) {
    await keys.learn([[r.table, r.row.id]]);
    assert.equal(keys.name(r.table, r.row.id), r.name);
    const [table, row] = (await keys.open(r.name, r.data))!;
    assert.ok(table === r.table && same(row, r.row));
  }
  for (const [name, data] of c.foreign) assert.equal(await keys.open(name, data), null);
  const task: Row = { id: "t", title: "Паспорт", updated_at: 1, rev: 7, base: { note: "private", at: 1 } };
  await keys.learn([["tasks", "t"]]);
  const name = keys.name("tasks", "t"), sealed = await keys.seal("tasks", task);
  assert.deepEqual((await keys.open(name, sealed))![1], { id: "t", title: "Паспорт", updated_at: 1 });
  assert.notEqual(sealed, await keys.seal("tasks", task));
  assert.equal(sealed.length, (await keys.seal("tasks", { ...task, title: "Билеты и паспорт" })).length);
  assert.equal(await (await Keys.fromSecret(crypto.getRandomValues(new Uint8Array(16)))).open(name, sealed), null);
  // Nobody gets the keys out of the browser.
  for (const key of [keys.names, keys.rows]) {
    assert.equal(key.extractable, false);
    await assert.rejects(crypto.subtle.exportKey("raw", key));
  }
});

test("rows of a newer app", () => {
  for (const [data, expected] of rules.newer) assert.equal(isNewer(data), expected, data);
});

test("digest", async () => {
  const db = new Database(), keys = await Keys.fromSecret(crypto.getRandomValues(new Uint8Array(16)));
  db.merge(null, reply({ cursor: "1.1.x", damaged: new Map(rules.digest.items.map((x: any) => [x.id, x.rev])) }), [], keys);
  assert.equal(db.main.digest(keys), rules.digest.sum);
});

test("import from To Do", () => {
  const c = rules.todo;
  // This program asks Microsoft for the times in UTC and does not know other time zones.
  const lists = structuredClone(c.lists);
  for (const t of lists.flatMap((l: any) => l.tasks ?? [])) {
    const w = t.reminderDateTime;
    if (!w || w.timeZone === "UTC") continue;
    const [d, time] = w.dateTime.split("T"), at = inZone(w.timeZone, () => timeOn(parseDay(d)!, +time.slice(0, 2), +time.slice(3, 5)));
    t.reminderDateTime = { dateTime: new Date(at).toISOString().slice(0, 19), timeZone: "UTC" };
  }
  const data = inZone(c.zone, () => convert(lists, c.home));
  for (const [table, rows] of Object.entries<Row[]>(c.rows)) {
    const made = data.rows.filter(([t]) => t === table).map(([, r]) => r);
    assert.equal(made.length, rows.length);
    made.forEach((a, i) => assert.ok(same(a, rows[i]), `${JSON.stringify(a)}\n${JSON.stringify(rows[i])}`));
  }
  assert.deepEqual([data.recurrence, data.attachments], [c.look.recurrence, c.look.attachments]);
  for (const x of c.again) assert.ok(same(imported(x.old, x.new, "tasks"), x.fields), x.name);
  assert.equal(typeof marks(data.rows[0][1], "lists"), "string");
  const db = new Database();
  db.settle();
  assert.deepEqual(db.bring(data, false), { added: 18, changed: 0, same: 0, deleted: 0 });
  assert.deepEqual(db.bring(data, false), { added: 0, changed: 0, same: 18, deleted: 0 });
  const first = db.tasks[0];
  db.delete("tasks", first.id);
  assert.deepEqual(db.bring(data, false), { added: 0, changed: 0, same: 17, deleted: 1 });
  assert.equal(db.task(first.id), null);
  assert.deepEqual(db.bring(data, true), { added: 1, changed: 0, same: 17, deleted: 0 });
  assert.equal(db.task(first.id)!.title, first.title);
});

/** What a device did in the simulations of server/tests/test_model.py, step by step. */
test("histories", () => {
  for (const history of shared("histories.json")) {
    let db = new Database();
    const sent = new Map<number, [Table, Row][]>();
    db.signedIn("s", "u");
    history.steps.forEach((step: any, i: number) => {
      const place = `history ${history.seed}, step ${i}`;
      if (i % 7 === 3) db = Database.parse(db.text()); // the program is closed and opened again
      db.time = () => step.at;
      if (step.add) db.add(step.add[0], step.add[1], step.fields);
      else if (step.edit) db.edit(step.edit[0], step.edit[1], step.fields);
      if (step.note) db.setNote(step.note, step.text, step.start);
      if (step.send) {
        assert.equal(step.send.cursor, db.main.cursor, place);
        const mine = db.outgoing(null), expected = new Map<string, Row>(step.send.items.map(([t, rev, r]: any) => [`${t}/${r.id}`, { ...r, rev }]));
        assert.equal(mine.length, expected.size, place);
        for (const [t, r] of mine) assert.ok(same({ ...wire(r), rev: Math.max(0, revOf(r)) }, expected.get(`${t}/${r.id}`)!), place);
        sent.set(i, mine);
      }
      if (step.take !== undefined && step.reply) {
        const r = step.reply;
        const got = reply({ ...r, accepted: new Map(r.accepted.map(([t, id, rev]: any) => [`${t}/${id}`, rev])), items: r.items.map(([t, rev, x]: any) => [t, { ...x, rev }]), rejected: new Set(), damaged: new Map(), digest: null });
        db.merge(null, got, sent.get(step.take)!, anyKeys);
        db.setClock(got.now, history.steps[step.take].at);
      }
      if (step.settle) db.settle();
      for (const [t, rows] of Object.entries<any>(step.rows ?? {})) {
        for (const [id, expected] of Object.entries<any>(rows)) assert.ok(same(db.main.row(t as Table, id), expected), `${place}, ${t} ${id}: ${JSON.stringify(db.main.row(t as Table, id))}\n${JSON.stringify(expected)}`);
      }
      if (step.pending !== undefined) assert.equal(db.pending, step.pending, place);
    });
  }
});

test("what others do in shared lists", () => {
  for (const c of rules.activity.happened) {
    const old = c.old && !c.old.deleted ? { done: c.old.is_completed === true, assignee: textOf(c.old, "assigned_to") } : null;
    assert.deepEqual(happened(old, c.new, "me", c.since)?.slice(0, 2) ?? null, c.result, JSON.stringify(c));
  }
  for (const c of rules.activity.worth) assert.equal(worthTelling(c.row, "me", c.told), c.result, JSON.stringify(c));
});

/** A database that has already received the default list. */
function seeded(): Database {
  const db = new Database();
  db.signedIn("https://s", "lev");
  db.merge(null, reply({ cursor: "1.1.x", items: [["lists", { id: "home", name: "Задачи", is_default: true, position: 0, updated_at: 1, deleted: false, rev: 1 }]] }), [], anyKeys);
  return db;
}

/** The server has taken everything in. */
function accept(db: Database, sent = db.outgoing(null)): void {
  const start = db.main.revision, rev = start + sent.length;
  db.merge(null, reply({ cursor: `${rev}.${rev}.x`, accepted: new Map(sent.map(([t, r], i) => [`${t}/${textOf(r, "id")}`, start + 1 + i])) }), sent, anyKeys);
}

test("a repeating task", () => {
  const db = seeded(), due = day(2026, 1, 31), id = db.addTask({ title: "Аренда", due, reminder: timeOn(due, 9), rule: every("monthly") })!;
  db.addStep("Перевести", id);
  const other = Database.parse(db.text());
  db.setDone(id, true, timeOn(due, 12));
  other.setDone(id, true, timeOn(due, 12, 1));
  const next = queries.open(db, "planned", due)[0];
  assert.deepEqual([next.due, next.reminder, next.rule!.day], [day(2026, 2, 28), timeOn(day(2026, 2, 28), 9), 31]);
  assert.deepEqual(db.stepsOf(next.id).map((s) => s.isDone), [false]);
  assert.equal(db.task(id)!.rule, null);
  assert.equal(queries.open(other, "planned", due)[0].id, next.id);
  db.setDone(id, false);
  db.setDone(id, true, timeOn(due, 12));
  assert.equal(db.tasks.length, 2);
});

test("a due date and a repetition", () => {
  const db = seeded(), id = db.addTask({ title: "Т", rule: every("monthly") }, day(2026, 12, 31))!;
  assert.equal(db.task(id)!.due, day(2026, 12, 31));
  db.setDue(id, day(2027, 1, 15));
  assert.equal(db.task(id)!.rule!.day, 15);
  db.setDue(id, null);
  assert.equal(db.task(id)!.rule, null);
  db.setRule(id, every("daily"), day(2026, 12, 25));
  assert.equal(db.task(id)!.due, day(2026, 12, 25));
});

test("assigned tasks", () => {
  const db = seeded(), list = "0000000a-0000-4000-8000-00000000000a", today = day(2026, 12, 27);
  db.enter(list, "07".repeat(16), { epoch: 1, member: "m1", owner: true });
  const { store } = db.shared.get(list)!;
  store.put("lists", { id: list, updated_at: 1, name: "Поездка" });
  for (const [id, name] of [["m1", "Лев"], ["m2", "Анна Петрова"], ["m3", "Анна"]]) store.put("people", { id: id!, updated_at: 1, name: name! });
  const a = db.addTask({ title: "Билеты", list, assignee: "m2" })!, b = db.addTask({ title: "Отель", list })!;
  const who = (id: string) => queries.assignee(db, db.task(id)!)?.name, mine = () => queries.open(db, "assigned", today).map((t) => t.id);
  assert.deepEqual([who(a), who(b), mine()], ["Анна Петрова", undefined, []]);
  db.assign(b, "m1");
  assert.deepEqual(mine(), [b]);
  db.setDone(b, true);
  assert.deepEqual([queries.completer(db, db.task(b)!)?.name, queries.completer(db, db.task(a)!), mine()], ["Лев", null, []]);
  // Somebody who has gone, and a list with other members
  db.assign(a, "m9");
  assert.equal(who(a), undefined);
  db.assign(a, "m1");
  db.edit("tasks", a, { list_id: db.defaultList!.id });
  assert.deepEqual([who(a), mine()], [undefined, []]);
});

/** The settings are the same on all devices, and they do what those of Microsoft To Do do. */
test("choices", () => {
  const db = seeded(), now = day(2026, 12, 25), add = (title: string): string => db.addTask({ title }, now)!;
  const ids = (view?: View, at = now): string[] => queries.open(db, view ?? `list:${db.defaultList!.id}`, at).map((t) => t.id), due = (): string[] => queries.suggestions(db, now).due.map((t) => t.id);
  const a = add("А"), b = add("Б");
  assert.deepEqual(ids(), [b, a]); // new ones first
  setImportant(db, a, true);
  assert.deepEqual(ids(), [a, b]); // an important one goes to the top
  choose(db, "new_below", true);
  choose(db, "important_first", false);
  const c = add("В");
  setImportant(db, c, true);
  assert.deepEqual(ids(), [a, b, c]);
  assert.deepEqual(Object.keys(CHOICES).map((x) => chosen(db, x as Choice)), [true, false, true, false, false]);

  // Due today: in My Day by itself, unless it is sent away
  db.setDue(b, now);
  assert.deepEqual([ids("myday"), due()], [[], [b]]);
  choose(db, "due_in_my_day", true);
  assert.deepEqual([ids("myday"), due(), ids("myday", now + 1)], [[b], [], []]);
  setMyDay(db, b, false, now);
  assert.deepEqual([ids("myday"), db.task(b)!.myDay], [[], null]);
  db.setDue(b, now + 1);
  assert.deepEqual(ids("myday", now + 1), [b]);
  setMyDay(db, b, true, now + 1);
  choose(db, "due_in_my_day", false);
  assert.deepEqual(ids("myday", now + 1), [b]);

  const all = (): boolean[] => (["myday", "important", "planned", "completed"] as const).map((v) => shows(db, v, now));
  hide(db, "important", true);
  assert.deepEqual(all(), [true, false, true, true]);
  choose(db, "hide_empty", true);
  assert.deepEqual(all(), [true, false, true, false]);
  hide(db, "important", false);
  db.setTheme("important", "ocean");
  assert.ok(shows(db, "important", now) && !hides(db, "important"));

  setCategories(db, a, ["Дом", " дача ", "Дом", " "]);
  setCategories(db, b, ["Работа"]);
  assert.deepEqual([db.task(a)!.categories, categories(db)], [["Дом", "дача"], ["дача", "Дом", "Работа"]]);
  assert.deepEqual(queries.search(db, "РАБО").inside.map(([t]) => t.id), [b]);
  assert.deepEqual(["Дом", "Работа", "Red category"].map(categoryTone), [0, 6, 4]);
});

test("views", () => {
  const db = seeded(), today = day(2026, 12, 25), work = db.addList("Работа"), ids = (xs: { id: string }[]) => xs.map((x) => x.id);
  const a = db.addTask({ title: "Б", important: true, myDay: true }, today)!, b = db.addTask({ title: "А", list: work, due: today - 1 })!, c = db.addTask({ title: "В", list: work, myDay: true }, today - 1)!;
  assert.deepEqual([ids(queries.open(db, "myday", today)), ids(queries.open(db, "important", today)), ids(queries.open(db, "planned", today))], [[a], [a], [b]]);
  assert.deepEqual(ids(queries.open(db, "all", today)), [a, c, b]); // by list, new ones first
  const s = queries.suggestions(db, today);
  assert.deepEqual([ids(s.due), ids(s.earlier), s.recent.length], [[b], [c], 0]);
  db.edit("lists", work, { sort_by: "title" });
  assert.deepEqual(queries.open(db, `list:${work}`, today).map((t) => t.title), ["А", "В"]);
  db.setDone(b, true);
  assert.deepEqual(ids(queries.done(db, `list:${work}`, today)), [b]);
  db.addStep("купить билеты", c);
  db.edit("tasks", a, { note: "первая\nномер Билета 5" });
  assert.deepEqual(new Set(queries.search(db, " билет ").inside.map((x) => x[1])), new Set(["купить билеты", "номер Билета 5"]));
  db.deleteList(work);
  assert.deepEqual(ids(db.tasks), [a]);
});

test("reordering", () => {
  const db = seeded(), made = [0, 1, 2, 3].map((n) => db.addTask({ title: `${n}` })!).reverse(), ids = () => db.tasks.map((t) => t.id);
  assert.deepEqual(ids(), made);
  db.reorder("tasks", db.tasks, 0, 2);
  assert.deepEqual(ids(), [made[1], made[2], made[0], made[3]]);
  for (let i = 0; i < 60; i++) db.reorder("tasks", db.tasks, 3, 1); // the gaps run out
  assert.equal(new Set(db.tasks.map((t) => t.position)).size, 4);
});

test("an edit during a request", () => {
  const db = seeded(), id = db.addTask({ title: "Старое" })!;
  accept(db);
  assert.equal(db.pending, 0);
  db.edit("tasks", id, { title: "Первое", extra: 5 });
  const sent = db.outgoing(null);
  db.edit("tasks", id, { title: "Второе" });
  accept(db, sent);
  assert.deepEqual([db.pending, db.task(id)!.title, db.main.row("tasks", id)!.extra], [1, "Второе", 5]);
  accept(db);
  assert.equal(db.pending, 0);
  assert.equal(utf8("я").length, 2);
});

test("links and envelopes", async () => {
  const c = rules.shared, keys = (secret: string) => Keys.fromSecret(unhex(secret));
  for (const x of c.words) assert.equal((await keys(x.secret)).word, x.word);
  for (const x of c.links) {
    assert.equal(linkText({ list: x.id, secret: x.secret }, x.web), x.link);
    assert.deepEqual(findLink(x.link), { list: x.id, secret: x.secret });
  }
  for (const [text, found] of c.found) assert.equal(findLink(text) !== null, found, text);
  const open = (x: any, envelope = x.envelope) => openKey({ private: x.private, public: x.own }, x.public, x.list, x.check, envelope);
  for (const x of c.envelopes) assert.equal(await open(x), x.secret);
  const [a, b] = c.envelopes, sealed = await sealKey({ private: a.private, public: a.own }, a.public, a.list, a.secret, a.check);
  assert.equal(await open(b, sealed!), a.secret);
  assert.equal(await sealKey(await newPair(), "AAAA", a.list, a.secret, a.check), null);
  assert.equal((await newPair()).public.length, 86);
  const first = await keys(c.words[0].secret);
  await first.learn(c.names.map((x: any) => [x.table, x.id]));
  for (const x of c.names) assert.equal(first.name(x.table, x.id), x.name);
});

test("files of tasks", async () => {
  for (const x of rules.files.imported) assert.deepEqual(await (await Keys.fromSecret(unhex(x.secret))).file(x.source), { id: x.id, key: x.key });
  const c = rules.files, whole = Uint8Array.from({ length: (1 << 20) + 5 }, (_, i) => (i * i) % 251);
  for (const x of c.parts) {
    const f = { id: c.id, size: x.size, key: urlSafe(unhex(c.key)) }, text = whole.slice(x.part << 20, Math.min((x.part + 1) << 20, x.size)), sealed = await sealPart(f, x.part, text, unhex(c.nonce));
    assert.deepEqual([lengthOf(x.size), sealed.length, hex(sha256(sealed))], [x.length, x.sealed, x.sha256]);
    assert.deepEqual(await openPart(f, x.part, sealed), text);
    for (const wrong of [openPart(f, x.part + 1, sealed), openPart(f, x.part, sealed.slice(1)), openPart({ ...f, size: f.size + (1 << 15) }, x.part, sealed), openPart(f, 0, new Uint8Array())]) assert.equal(await wrong, null);
  }
  assert.ok(same(filesOf(c.row) as any, c.files) && same(needed(c.row), c.needed) && same(wire(c.row), c.wire[1]));
  assert.ok(same(needed({ ...c.row, deleted: true }), []) && same(wire({ ...c.row, deleted: true }), c.wire[0]));
  for (const [name, wanted] of c.names) assert.equal(fileName(name), wanted);
  for (const [size, text, unit] of c.sizes) assert.deepEqual(sizeText(size), [text, unit === "MB"]);
});

test("room for files", () => {
  const db = seeded(), id = db.addTask({ title: "Налоги" })!, MB = 1 << 20, file = (name: string, size: number) => ({ id: name.padStart(32, "0"), name, size, key: "A".repeat(43) });
  assert.equal(db.allowsFiles, false);
  db.setRoom({ used: 100, limit: 250 * MB, file: 50 * MB, task: 50 * MB });
  assert.deepEqual([db.allowsFiles, db.checkFile(id, 50 * MB), db.checkFile(id, 50 * MB + 1)], [true, null, "large"]);
  db.addUpload(id, file("1", 30 * MB));
  assert.deepEqual([db.checkFile(id, 20 * MB), db.checkFile(id, 21 * MB)], [null, "task"]);
  db.setRoom({ ...db.room!, used: 215 * MB });
  assert.deepEqual([db.checkFile("another", 5 * MB), db.checkFile("another", 6 * MB)], [null, "full"]);
  // The data file keeps what is waiting, and another account does not get it.
  const again = Database.parse(db.text());
  assert.deepEqual([again.uploads, again.room], [db.uploads, db.room]);
  again.removeFile(id, db.uploads[0].id);
  assert.deepEqual([again.uploadsOf(id).length, again.uploads.length], [0, 1]); // the server has to hear of it
  again.signOut();
  assert.deepEqual([again.uploads, again.room], [[], null]);
});

/** What devices did with shared lists in the tests of server/tests/test_spaces.py: every request, and the rows after it. */
test("shared histories", async () => {
  const all = shared("shared.json"), known = new Map<string, Keys>(), real = globalThis.fetch;
  for (const device of all) for (const secret of [device.secret, ...device.known]) {
    const keys = await Keys.fromSecret(unhex(secret));
    known.set(keys.check, keys).set(keys.word, keys);
  }
  let place = "", requests: any[] = [], time = 0, wrong: unknown = null;
  globalThis.fetch = (async (address: string, about: RequestInit) => {
    const path = address.slice("https://s/api/".length), next = requests.shift(), word = /^Link (.*)/.exec((about.headers as Record<string, string>).Authorization)?.[1];
    try {
      assert.ok(next, `${place}: nobody expects ${path} ${about.body}`);
      const body = about.body ? JSON.parse(about.body as string) : undefined;
      if (body?.items) {
        const keys = known.get(body.key ?? body.word)!, opened = await Promise.all(body.items.map(async (x: any) => [await keys.open(x.id, x.data), x.rev, x.files]));
        body.items = opened.map(([[t, row], rev, files]: any) => [t, rev, row, ...(files ? [files] : [])]).sort((a: any, b: any) => (a[0] + "/" + a[2].id < b[0] + "/" + b[2].id ? -1 : 1));
      }
      if (body?.envelopes) body.envelopes = Object.keys(body.envelopes).sort();
      assert.deepEqual([path, word], [next.path, next.word], place);
      assert.ok(same(body, next.body), `${place}, ${path}:\n${JSON.stringify(body)}\n${JSON.stringify(next.body)}`);
    } catch (e) {
      wrong ??= e;
    }
    if (!next || next.status === 0) throw new TypeError("no connection");
    return new Response(JSON.stringify(next.reply ?? {}), { status: next.status ?? 200 });
  }) as typeof fetch;
  try {
    for (const [n, device] of all.entries()) {
      let kept = "";
      const keys = await Keys.fromSecret(unhex(device.secret)), store = await Store.open({ lock: (body) => body(), read: async () => null, write: async (_, text) => void (kept = text) }, () => time);
      const syncer = new Syncer(store, { token: "t", setToken: () => {}, keys: () => keys.kept, setKeys: () => {}, code: () => null, setCode: () => {} }), { sharing } = syncer;
      store.edit((db) => db.signedIn("https://s", "u"));
      for (const [i, step] of device.steps.entries()) {
        [place, requests, time] = [`${device.name} (device ${n}), step ${i}, ${step.do}`, [...(step.http ?? [])], step.at];
        const { id, table, ...rest } = step.with ?? {}, db = (body: (db: Database) => unknown) => async () => void store.edit(body);
        const { list_id, task_id, next_id, ...fields } = rest, pair = rest.pair && { private: rest.pair[0], public: rest.pair[1] };
        const deeds: Record<string, () => Promise<void>> = {
          add: db((db) => db.add(table, id, rest)),
          new_task: db((db) => db.putTask(id, list_id, fields)),
          new_step: db((db) => db.putStep(id, task_id, fields)),
          change: db((db) => db.apply(table, id, rest)),
          note: db((db) => db.setNote(id, rest.text, rest.start)),
          finish: db((db) => db.finish(id, true, time, next_id ? [next_id, fields] : null)),
          share: () => sharing.share(id, rest.name, rest.secret, rest.member, pair),
          join: async () => { const link = findLink(rest.text); if (link) await sharing.join(link, rest.name, rest.member, pair); },
          remove: () => sharing.remove(id, rest.who, rest.secret),
          leave: () => sharing.leave(id, true),
          sync: () => syncer.sync(rest.check === true),
        };
        const failed = await deeds[step.do]().then(() => false, (e) => e);
        if (wrong) throw wrong;
        assert.equal(!!failed, step.fails === true, `${place}: ${failed?.stack}`);
        assert.equal(requests.length, 0, `${place}: ${requests[0]?.path} was not sent`);
        assert.deepEqual(store.db.sharedIds, [...step.stores].sort(), place);
        for (const [list, tables] of Object.entries<any>(step.rows ?? {})) for (const [t, rows] of Object.entries<any>(tables)) for (const [id, expected] of Object.entries<any>(rows)) {
          const have = store.db.store(list || null)!.row(t as Table, id);
          assert.ok(same(have, expected), `${place}, ${list} ${t} ${id}:\n${JSON.stringify(have)}\n${JSON.stringify(expected)}`);
        }
        const locked = store.db.sharedIds.filter((id) => store.db.shared.get(id)!.locked);
        assert.deepEqual([store.db.pending, locked], [step.pending, step.locked ?? []], place);
      }
      await store.save();
      for (const db of [store.db, Database.parse(kept)]) {
        for (const [name, mine] of [["tasks", db.tasks], ["lists", db.lists], ["todo", db.steps]] as const) assert.ok(same(mine.map((x) => x.row) as any, device[name]), `${device.name}: ${name}`);
      }
    }
  } finally {
    globalThis.fetch = real;
  }
});
