/** Rules that the server and all apps share: tests/rules.json and tests/histories.json. */

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { Database, type Reply } from "../src/core/database.ts";
import { day, dayAt, isoDay, later, nextMonday, parseDay, timeOn, weekday } from "../src/core/day.ts";
import { hex, named, sha1, sha256, utf8 } from "../src/core/hash.ts";
import { convert, imported, marks } from "../src/core/import.ts";
import { Keys, qrText, readCode, recoveryCode } from "../src/core/keys.ts";
import { joinText, mergeText } from "../src/core/notes.ts";
import * as queries from "../src/core/queries.ts";
import { encodeRule, every, nextDay, parseRule } from "../src/core/recurrence.ts";
import { type Row, type Table, merge, revOf, same, textOf, version, wire } from "../src/core/rows.ts";

const shared = (name: string): any => JSON.parse(readFileSync(new URL(`../../tests/${name}`, import.meta.url), "utf8"));
const rules = shared("rules.json");
const reply = (r: Partial<Reply>): Reply => ({ cursor: "", more: false, reset: false, now: 0, copy: 0, accepted: new Map(), items: [], rejected: new Set(), damaged: new Map(), digest: null, ...r });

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
  db.merge(given(known, 5), []);
  const before = db.pending;
  db.merge(given(older, 6), []);
  const now = db.row("tasks", "r1")!;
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

test("digest", async () => {
  const db = new Database(), keys = await Keys.fromSecret(crypto.getRandomValues(new Uint8Array(16)));
  db.mergeAll(reply({ cursor: "1.1.x", damaged: new Map(rules.digest.items.map((x: any) => [x.id, x.rev])) }), [], keys);
  assert.equal(db.digest(keys), rules.digest.sum);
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
    let db = new Database(), reading = false;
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
        assert.equal(step.send.cursor, db.cursor, place);
        reading ||= db.cursor === "";
        const mine = reading ? [] : db.outgoing(), expected = new Map<string, Row>(step.send.items.map(([t, rev, r]: any) => [`${t}/${r.id}`, { ...r, rev }]));
        assert.equal(mine.length, expected.size, place);
        for (const [t, r] of mine) assert.ok(same({ ...wire(r), rev: Math.max(0, revOf(r)) }, expected.get(`${t}/${r.id}`)!), place);
        sent.set(i, mine);
      }
      if (step.take !== undefined && step.reply) {
        const r = step.reply;
        const got = reply({ ...r, accepted: new Map(r.accepted.map(([t, id, rev]: any) => [`${t}/${id}`, rev])), items: r.items.map(([t, rev, x]: any) => [t, { ...x, rev }]), rejected: new Set(), damaged: new Map(), digest: null });
        db.merge(got, sent.get(step.take)!);
        db.setClock(got.now, history.steps[step.take].at);
        reading = got.more && (reading || got.reset);
      }
      if (step.settle) db.settle();
      for (const [t, rows] of Object.entries<any>(step.rows ?? {})) {
        for (const [id, expected] of Object.entries<any>(rows)) assert.ok(same(db.row(t as Table, id), expected), `${place}, ${t} ${id}: ${JSON.stringify(db.row(t as Table, id))}\n${JSON.stringify(expected)}`);
      }
      if (step.pending !== undefined) assert.equal(db.pending, step.pending, place);
    });
  }
});

/** A database that has already received the default list. */
function seeded(): Database {
  const db = new Database();
  db.signedIn("https://s", "lev");
  db.merge(reply({ cursor: "1.1.x", items: [["lists", { id: "home", name: "Задачи", is_default: true, position: 0, updated_at: 1, deleted: false, rev: 1 }]] }), []);
  return db;
}

/** The server has taken everything in. */
function accept(db: Database, sent = db.outgoing()): void {
  const start = db.revision, rev = start + sent.length;
  db.merge(reply({ cursor: `${rev}.${rev}.x`, accepted: new Map(sent.map(([t, r], i) => [`${t}/${textOf(r, "id")}`, start + 1 + i])) }), sent);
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
  const sent = db.outgoing();
  db.edit("tasks", id, { title: "Второе" });
  accept(db, sent);
  assert.deepEqual([db.pending, db.task(id)!.title, db.row("tasks", id)!.extra], [1, "Второе", 5]);
  accept(db);
  assert.equal(db.pending, 0);
  assert.equal(utf8("я").length, 2);
});
