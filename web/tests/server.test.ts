/** Runs against server/tests/chaos.py when ASTERLEO_TEST_SERVER is set. */

import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { test } from "node:test";
import { Api, ApiError } from "../src/core/api.ts";
import { Database } from "../src/core/database.ts";
import { day, isoDay } from "../src/core/day.ts";
import type { Task } from "../src/core/entities.ts";
import type { KeptKeys } from "../src/core/keys.ts";
import { Live } from "../src/core/live.ts";
import { every } from "../src/core/recurrence.ts";
import { type Safe, type Shelf, Store } from "../src/core/store.ts";
import { CODE_SAVED, Syncer, oneByOne } from "../src/core/sync.ts";

const server = process.env.ASTERLEO_TEST_SERVER ?? "", CODE = "/tmp/asterleo-code";
const sleep = (ms: number): Promise<void> => new Promise((go) => setTimeout(go, ms));
const chaos = async (query: string): Promise<void> => void (await (await fetch(`${server}/chaos?${query}`)).text());

class MemorySafe implements Safe {
  token: string | null = null;
  #keys = new Map<string, KeptKeys | null>();
  #codes = new Map<string, string | null>();
  setToken(token: string | null): void { this.token = token; }
  keys(account: string): KeptKeys | null { return this.#keys.get(account) ?? null; }
  setKeys(account: string, keys: KeptKeys | null): void { this.#keys.set(account, keys); }
  code(account: string): string | null { return this.#codes.get(account) ?? null; }
  setCode(account: string, code: string | null): void { this.#codes.set(account, code); }
}

/** The data file of a browser. Writing takes a moment, and sometimes the browser is closed before that. */
class MemoryShelf implements Shelf {
  file: { stamp: number; text: string } | null = null;
  readonly #gate = oneByOne();
  lock<T>(body: () => Promise<T>): Promise<T> { return this.#gate(body); }
  async read(): Promise<{ stamp: number; text: string } | null> { await sleep(0); return this.file; }
  async write(stamp: number, text: string): Promise<void> {
    await sleep(Math.random() * 3);
    this.file = { stamp, text };
  }
}

/** A browser. Its clock may be wrong, and it may have several windows. */
class Device {
  shelf = new MemoryShelf();
  safe = new MemorySafe();
  gate = oneByOne();
  windows: Syncer[] = [];
  readonly skew: number;
  constructor(skew: number) { this.skew = skew; }

  async window(): Promise<Syncer> {
    const store = await Store.open(this.shelf, () => Date.now() + this.skew), syncer = new Syncer(store, this.safe, this.gate);
    store.saved = () => this.windows.forEach((w) => w !== syncer && void w.store.refresh());
    this.windows.push(syncer);
    return syncer;
  }
  static async blank(name: string, skew = 0): Promise<Device> {
    const d = new Device(skew), w = await d.window();
    w.signIn(await new Api(server).login(name, "test-password", "web"));
    return d;
  }
  static async make(skew = 0): Promise<Device> {
    const d = await Device.blank("test", skew);
    try {
      await d.syncer.sync();
      writeFileSync(CODE, d.syncer.code!); // the first device has made the key
      d.syncer.codeSaved();
      assert.equal(d.syncer.code, null);
    } catch (e) {
      assert.equal((e as ApiError).problem, "needsKey");
      assert.equal(await d.syncer.unlock(readFileSync(CODE, "utf8")), true, "wrong code");
      await d.syncer.sync();
    }
    return d;
  }
  get syncer(): Syncer { return this.windows[0]; }
  get db(): Database { return this.syncer.store.db; }
  edit<T>(body: (db: Database) => T): T { return this.syncer.store.edit(body); }
  add(title: string): string { return this.edit((db) => db.addTask({ title }))!; }
  /** All windows are closed after what they have saved, and one is opened again. */
  async restart(): Promise<void> {
    await Promise.all(this.windows.map((w) => w.store.save()));
    this.windows = [];
    await this.window();
  }
}

const wipe = (d: Device): void => d.edit((db) => db.tasks.forEach((t) => db.delete("tasks", t.id)));
const rows = (d: Device) => d.db.tasks.map((t) => ({ ...t.row, base: null }));
const fails = (p: Promise<unknown>, problem: string) => assert.rejects(p, (e) => e instanceof ApiError && e.problem === problem);

/** One after the other: they share the server and its trouble. */
test("against a server", { skip: !server, timeout: 280_000 }, async (t) => {
  await chaos("rate=0");
  await t.test("errors", errors);
  await t.test("two devices", twoDevices);
  await t.test("two windows", twoWindows);
  await t.test("a lost code", lostCode);
  await t.test("one key", oneKey);
  await t.test("changes arrive at once", changesArriveAtOnce);
  await t.test("nothing is lost", nothingIsLost);
});

async function errors(): Promise<void> {
  const d = await Device.make(), api = new Api(server);
  await fails(api.login("test", "no", ""), "wrongPassword");
  await fails(api.exchange("x", "y", ""), "signInFailed");
  await fails(new Api("http://127.0.0.1:1").authOptions(), "offline");
  assert.ok(await api.authOptions());
  d.safe.setToken("expired");
  await fails(d.syncer.sync(), "unauthorized");
  assert.ok(d.safe.token === null && d.db.hasAccount); // the data stays, the program asks to sign in again
}

async function twoDevices(): Promise<void> {
  const a = await Device.make(), b = await Device.make();
  const id = a.edit((db) => {
    const list = db.addList("Поездка");
    db.setTheme("myday", "space");
    const id = db.addTask({ title: "Билеты", list, due: day(2026, 12, 31), rule: every("yearly") })!;
    db.addStep("Паспорт", id);
    return id;
  });
  await a.syncer.sync();
  await b.syncer.sync();
  assert.deepEqual([b.db.task(id)!.rule!.day, b.db.stepsOf(id)[0].title, b.db.theme("myday")], [31, "Паспорт", "space"]);
  // Both finish the task offline: one next occurrence appears.
  const before = b.db.tasks.length;
  for (const d of [a, b]) d.edit((db) => db.setDone(id, true));
  for (const d of [a, b, a]) await d.syncer.sync();
  assert.equal(a.db.tasks.length, before + 1);
  assert.deepEqual(rows(a), rows(b));
  wipe(a);
  await a.syncer.sync();
}

/** Two windows of one browser edit and sync at the same time. */
async function twoWindows(): Promise<void> {
  const a = await Device.make(), b = await Device.make(), other = await a.window(), ids: string[] = [];
  for (let n = 0; n < 30; n++) {
    const store = (n % 2 ? other : a.syncer).store;
    ids.push(store.edit((db) => db.addTask({ title: `${n}` }))!);
    if (n % 5 === 0) void (n % 2 ? other : a.syncer).sync();
    if (n % 3 === 0) await sleep(Math.random() * 6);
  }
  await Promise.all([a.syncer.sync(), other.sync()]);
  await Promise.all(a.windows.map((w) => w.store.save()));
  await Promise.all(a.windows.map((w) => w.store.refresh()));
  for (const w of a.windows) assert.deepEqual(ids.filter((id) => !w.store.db.task(id)), []);
  assert.equal(a.db.text().length, other.store.db.text().length);
  await b.syncer.sync();
  assert.deepEqual(ids.filter((id) => !b.db.task(id)), []);
  wipe(a);
  await a.syncer.sync();
}

async function lostCode(): Promise<void> {
  const a = await Device.make(), b = await Device.make();
  a.add("Паспорт");
  await a.syncer.sync();
  assert.equal(await b.syncer.unlock("0000-0000"), false);
  // The user starts over on one device; the other one needs the new code and keeps its tasks.
  await b.syncer.sync();
  const offline = a.add("Без сети");
  await b.syncer.replaceKey();
  await b.syncer.sync();
  assert.equal(b.db.settings[CODE_SAVED], false);
  for (let i = 0; i < 2; i++) await fails(a.syncer.sync(), "needsKey");
  assert.equal(a.syncer.keys(), null);
  assert.equal(await a.syncer.unlock(readFileSync(CODE, "utf8")), null); // the old code
  writeFileSync(CODE, b.syncer.code!);
  b.syncer.codeSaved();
  assert.equal(await a.syncer.unlock(readFileSync(CODE, "utf8")), true);
  for (const d of [a, b]) await d.syncer.sync(true);
  assert.ok(b.db.task(offline));
  wipe(a);
  await a.syncer.sync();
}

/** Right after the first sign-in several syncs start at once. All of them must use the same key. */
async function oneKey(): Promise<void> {
  for (let n = 0; n < 3; n++) {
    const name = `t${Date.now() % 1e9}${n}`;
    await chaos(`user=${name}`);
    const d = await Device.blank(name), other = await d.window();
    await Promise.all([0, 1, 2, 3].map((i) => (i % 2 ? other : d.syncer).sync()));
    const first = d.syncer.keys()!.check;
    // The user starts over while syncs are running.
    await Promise.all([0, 1, 2, 3].map((i) => (i === 1 ? d.syncer.replaceKey() : d.syncer.sync())));
    const second = await Device.blank(name);
    await fails(second.syncer.sync(), "needsKey");
    assert.notEqual(d.syncer.keys()!.check, first);
    assert.equal(await second.syncer.unlock(d.syncer.code!), true);
  }
}

async function arrival(title: string, from: Device, live: Live, to: Device): Promise<number> {
  const start = performance.now(), id = from.add(title);
  live.nudge();
  while (!to.db.task(id)) {
    await sleep(2);
    assert.ok(performance.now() - start < 30_000, `${title} has not arrived`);
  }
  return performance.now() - start;
}

async function changesArriveAtOnce(): Promise<void> {
  const a = await Device.make(), b = await Device.make(), la = new Live(a.syncer, () => {}), lb = new Live(b.syncer, () => {}), times: number[] = [], bad: number[] = [];
  await sleep(1500);
  for (let n = 0; n < 20; n++) {
    await sleep(Math.random() * 300);
    times.push(n % 2 ? await arrival("a", a, la, b) : await arrival("b", b, lb, a));
  }
  times.sort((x, y) => x - y);
  console.log(`another device has an edit after ${times[10].toFixed()} ms, at most ${times[19].toFixed()} ms`);
  assert.ok(times[10] < 500 && times[19] < 1500, `${times}`);
  // A third of the requests fail: it takes longer, but it never stops.
  await chaos("rate=0.35");
  for (let n = 0; n < 12; n++) bad.push(await arrival("bad", a, la, b));
  bad.sort((x, y) => x - y);
  console.log(`on a bad connection after ${bad[6].toFixed()} ms, at most ${bad[11].toFixed()} ms`);
  // The server is away for a while and comes back.
  await chaos("copy&restore&rate=0");
  await arrival("after a restart", b, lb, a);
  la.reconnect();
  lb.reconnect();
  assert.ok((await arrival("after a change of the network", a, la, b)) < 5000);
  la.stop();
  lb.stop();
  wipe(a);
  await a.syncer.sync();
}

/** Five devices edit the same tasks while requests get lost, programs are closed, clocks are wrong and the server is restored
 * from a copy. At the end everyone must have the same data and every edit. */
async function nothingIsLost(): Promise<void> {
  let state = BigInt(process.env.ASTERLEO_TEST_SEED ?? 7);
  const mask = (1n << 64n) - 1n;
  const roll = (sides: number): number => {
    state = (state + 0x9e3779b97f4a7c15n) & mask;
    let z = ((state ^ (state >> 30n)) * 0xbf58476d1ce4e5b9n) & mask;
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & mask;
    return Number((z ^ (z >> 31n)) % BigInt(sides));
  };
  const devices: Device[] = [];
  for (const skew of [0, 40 * 60_000, -3 * 3_600_000, 700, -86_400_000]) devices.push(await Device.make(skew));
  await devices[1].window(); // two windows
  wipe(devices[0]);
  for (let n = 0; n < 8; n++) devices[0].add(`start ${n}`); // few tasks: the devices often change the same one
  for (const d of devices) await d.syncer.sync();

  const written = new Map<string, [number, string][]>(), deleted = new Map<string, number>(), edits = new Map<string, number>(), lines = new Map<string, Set<string>>();
  const removed: [number, Task][] = [], syncs: Promise<unknown>[] = [], began = Date.now(), length = Number(process.env.ASTERLEO_TEST_SECONDS ?? 20) * 1000;
  let [n, copied, restored] = [0, false, false];
  await chaos("rate=0.45");
  while (Date.now() < began + length) {
    n++;
    const k = roll(5), d = devices[k], w = d.windows[roll(d.windows.length)], edit = <T>(body: (db: Database) => T): T => w.store.edit(body), at = Date.now(), tasks = [...w.store.db.tasks];
    const wrote = (id: string, field: string, value: string): void => {
      const key = `${id} ${field}`;
      (written.get(key) ?? written.set(key, []).get(key)!).push([at, value]);
      edits.set(id, at);
    };
    if (tasks.length) {
      const i = roll(tasks.length), t = tasks[i], { id } = t, what = roll(12);
      if (what < 2 && tasks.length < 12) wrote(edit((db) => db.addTask({ title: `new ${n}` }))!, "title", `new ${n}`);
      else if (what === 2 || what === 3) {
        edit((db) => db.edit("tasks", id, { title: `title ${n}` }));
        wrote(id, "title", `title ${n}`);
      } else if (what === 4) {
        edit((db) => db.edit("tasks", id, { is_important: !t.isImportant }));
        wrote(id, "important", `${!t.isImportant}`);
      } else if (what === 5) {
        const due = day(2027, 1, 1) + n;
        edit((db) => db.setDue(id, due));
        wrote(id, "due", isoDay(due));
      } else if (what === 6 || what === 7) {
        const line = `line ${n}`;
        edit((db) => db.setNote(id, t.note ? `${t.note}\n${line}` : line, t.note));
        edits.set(id, at);
        (lines.get(id) ?? lines.set(id, new Set()).get(id)!).add(line);
      } else if (what === 8) {
        edit((db) => db.setDone(id, !t.isDone));
        wrote(id, "done", `${!t.isDone}`);
      } else if (what === 9 && !roll(4)) {
        // Moving a task is not an edit that brings it back, but undoing the deletion is.
        edit((db) => db.reorder("tasks", tasks, i, 0));
        removed.push([k, w.store.db.task(id) ?? t]);
        edit((db) => db.delete("tasks", id));
        deleted.set(id, at);
      } else if (what === 10 && !roll(3)) {
        const two = d.windows.length > 1;
        await d.restart();
        if (two) await d.window();
      } else if (what === 11 && removed.length && !roll(2)) {
        const [where, before] = removed.pop()!;
        if (!devices[where].db.task(before.id)) {
          devices[where].edit((db) => db.restore(before));
          edits.set(before.id, at);
        }
      }
    }
    // Often the next edit comes before the sync has finished.
    if (roll(3)) syncs.push(d.windows[roll(d.windows.length)].sync(!roll(10)).catch(() => {}));
    await sleep(roll(60));
    const part = (Date.now() - began) / length;
    if (!copied && part > 0.35) {
      copied = true;
      await chaos("copy");
    }
    if (!restored && part > 0.7) {
      restored = true;
      await chaos("restore");
    }
  }
  await Promise.all(syncs);
  await chaos("rate=0");
  for (let i = 0; i < 3; i++) for (const d of devices) await d.syncer.sync(true);
  const db = devices[0].db, keys = devices[0].syncer.keys()!;
  console.log(`${n} actions, ${db.tasks.length} tasks`);
  for (const d of devices) {
    await d.syncer.keys()!.learn(d.db.names());
    assert.deepEqual([d.db.pending, d.db.digest(d.syncer.keys()!)], [0, db.digest(keys)]);
    assert.deepEqual(rows(d), rows(devices[0]));
  }
  // Two devices may set the same field almost at once; which of them is later is known only up to the clocks.
  const close = 2500;
  for (const [key, writes] of written) {
    const [id, field] = key.split(" ");
    if (deleted.has(id)) continue;
    const t = db.task(id);
    assert.ok(t, `task ${id} is lost`);
    const value = field === "title" ? t.title : field === "important" ? `${t.isImportant}` : field === "due" ? (t.due === null ? "" : isoDay(t.due)) : `${t.isDone}`, last = writes.at(-1)![0];
    assert.ok(writes.some(([at, v]) => at >= last - close && v === value), `${field} of ${id} is ${value}, not ${JSON.stringify(writes)}`);
  }
  for (const [id, expected] of lines) if (!deleted.has(id)) assert.deepEqual([...expected].filter((l) => !db.task(id)!.note.split("\n").includes(l)), []);
  for (const [id, at] of deleted) {
    const later = edits.get(id) ?? 0;
    assert.ok(later <= at + close || db.task(id), `${id} was edited after it had been deleted`);
    assert.ok(later >= at - close || !db.task(id), `${id} was deleted`);
  }
}
