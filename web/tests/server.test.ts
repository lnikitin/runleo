/** Runs against server/tests/chaos.py when ASTERLEO_TEST_SERVER is set. */

import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { test } from "node:test";
import { Api, ApiError } from "../src/core/api.ts";
import { Database } from "../src/core/database.ts";
import { day, isoDay } from "../src/core/day.ts";
import type { Task } from "../src/core/entities.ts";
import { findLink } from "../src/core/links.ts";
import { MicrosoftToDo, convert } from "../src/core/import.ts";
import type { KeptKeys } from "../src/core/keys.ts";
import { Live } from "../src/core/live.ts";
import { every } from "../src/core/recurrence.ts";
import type { Row } from "../src/core/rows.ts";
import { type Safe, type Shelf, Store } from "../src/core/store.ts";
import { CODE_SAVED, Syncer, inMemory, oneByOne } from "../src/core/sync.ts";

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
  chest = inMemory();
  windows: Syncer[] = [];
  readonly skew: number;
  constructor(skew: number) { this.skew = skew; }

  async window(): Promise<Syncer> {
    const store = await Store.open(this.shelf, () => Date.now() + this.skew), syncer = new Syncer(store, this.safe, this.gate, this.chest);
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
  await t.test("a newer app", aNewerApp);
  await t.test("another address", anotherAddress);
  await t.test("files arrive", filesArrive);
  await t.test("files from Microsoft", filesFromMicrosoft);
  await t.test("changes arrive at once", changesArriveAtOnce);
  await t.test("nothing is lost", nothingIsLost);
  await t.test("nothing is lost between people", nothingIsLostBetweenPeople);
});

/** The import brings the files of To Do, but only once, and not those that the user has removed here. */
async function filesFromMicrosoft(): Promise<void> {
  const address = process.env.ASTERLEO_TEST_MICROSOFT;
  if (!address) return;
  const a = await Device.make(), b = await Device.make(), microsoft = new MicrosoftToDo({ client: "client", tenant: "common" }, "http://localhost/", address);
  wipe(a);
  const bring = async (d: Device, goOn = true): Promise<number[]> => {
    const data = convert(await microsoft.read("plain", () => true), d.db.defaultList!.id);
    d.edit((db) => db.bring(data, true));
    assert.equal(data.attachments.length, 1);
    return [await d.syncer.files.bring(microsoft, "plain", data, () => goOn), data.attachments.length];
  };
  const rent = (d: Device) => d.db.tasks.find((t) => t.title === "Оплатить аренду")!;
  assert.deepEqual([await bring(a, false), await bring(a), await bring(a)], [[0, 1], [3, 0], [0, 0]]); // skipped, brought, on their way
  await a.syncer.sync();
  await a.syncer.files.send();
  await a.syncer.sync();
  await b.syncer.sync();
  const files = [...rent(b).files].sort((x, y) => (x.name < y.name ? -1 : 1));
  assert.deepEqual(files.map((f) => [f.name, f.size]), [["Квитанция_ март.jpg", 40_000], ["Пустой.txt", 0], ["Счёт 42.pdf", 2_900_000]]);
  const name = Buffer.from("Счёт 42.pdf"), got = Buffer.from(await (await b.syncer.files.fetch(files[2])).arrayBuffer());
  assert.ok(got.equals(Buffer.alloc(2_900_000, name)));
  const { id } = rent(b);
  b.edit((db) => db.removeFile(id, files[2].id));
  assert.deepEqual([await bring(b), rent(b).files.length], [[0, 0], 2]);
  a.edit((db) => db.delete("tasks", id));
  await a.syncer.sync();
}

/** Files are sent and opened over a bad connection, and the browser is closed in the middle. */
async function filesArrive(): Promise<void> {
  const a = await Device.make(), b = await Device.make(), GRAIN = 1 << 14, quietly = (p: Promise<unknown>) => p.then(() => true, () => false);
  wipe(a);
  await a.syncer.sync();
  await a.syncer.files.send();
  await a.syncer.files.askRoom();
  const before = a.db.room!.used, tasks = [0, 1, 2].map((n) => a.add(`File ${n}`));
  const content = [0, 5, 2_500_000].map((size, n) => Uint8Array.from({ length: size }, (_, i) => (i * i + n) % 251));
  for (const n of [0, 1, 2]) assert.equal(await a.syncer.files.add(tasks[n], `${n}.bin`, new Blob([content[n]])), null);
  await a.syncer.files.add(tasks[1], "Copy.txt", new Blob(["copy"]));
  assert.equal(a.db.checkFile(tasks[0], (50 << 20) + 1), "large");
  await a.syncer.sync();
  await b.syncer.sync();
  assert.deepEqual(b.db.task(tasks[2])!.files, []); // not before it has arrived
  const keep = async (what: () => Promise<boolean>): Promise<void> => {
    for (let i = 0; i < 500; i++) if (await what()) return; else await sleep(20);
    assert.fail("it does not work");
  };
  await chaos("rate=0.3");
  await quietly(a.syncer.files.send());
  await a.restart();
  const shown: number[] = [];
  await keep(async () => {
    a.syncer.files.moved = () => shown.push(...a.syncer.files.progress.values());
    return (await quietly(a.syncer.files.send())) && (await quietly(a.syncer.sync())) && !a.db.uploads.length;
  });
  assert.ok(shown.every((x) => x >= 0 && x <= 1));
  await keep(async () => (await quietly(b.syncer.sync())) && b.db.task(tasks[1])?.files.length === 2);
  for (const n of [0, 1, 2]) {
    const f = b.db.task(tasks[n])!.files[0];
    let got: Blob | null = null;
    await keep(async () => (got = await b.syncer.files.fetch(f).catch(() => null)) !== null);
    assert.deepEqual([f.name, Buffer.compare(new Uint8Array(await got!.arrayBuffer()), content[n])], [`${n}.bin`, 0]);
  }
  await chaos("rate=0");
  await a.syncer.files.askRoom();
  assert.equal(a.db.room!.used - before, (3 + 153) * GRAIN);
  // One is removed, one goes with its task, and one is cancelled before it is sent.
  const copy = a.db.task(tasks[1])!.files.find((f) => f.name === "Copy.txt")!;
  await a.syncer.files.add(tasks[0], "no", new Blob(["no"]));
  a.edit((db) => {
    db.removeFile(tasks[1], copy.id);
    db.removeFile(tasks[0], db.uploads[0].id);
    db.delete("tasks", tasks[2]);
  });
  await a.syncer.sync();
  await a.syncer.files.send();
  await b.syncer.sync();
  assert.deepEqual([a.db.room!.used - before, a.db.uploads.length, b.db.task(tasks[1])!.files.length], [2 * GRAIN, 0, 1]);
  await fails(b.syncer.files.fetch({ ...copy, id: "0".repeat(32) }), "server");
}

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
/** Another device has a newer app, which seals its rows in a way that this one does not know. */
async function aNewerApp(): Promise<void> {
  const a = await Device.make(), b = await Device.make(), task = a.add("Old");
  await a.syncer.sync();
  await b.syncer.sync();
  const keys = a.syncer.keys()!, api = new Api(server), later = `Ag${"A".repeat(82)}`, strange = Date.now().toString(16).padStart(32, "0");
  await keys.learn([["tasks", task]]);
  const name = keys.name("tasks", task);
  const send = async (items: Row[] = []): Promise<Row[]> => (await api.call("sync", { protocol: 3, key: keys.check, cursor: "", items }, { token: a.safe.token! })).items as Row[];
  const stored = async (id = name): Promise<Row> => (await send()).find((x) => x.id === id)!;
  await send([{ id: name, rev: (await stored()).rev, data: later }, { id: strange, rev: 0, data: later }]);
  b.edit((db) => db.edit("tasks", task, { title: "Mine" }));
  await b.syncer.sync(true);
  const other = b.add("Other");
  await b.syncer.sync(true);
  assert.deepEqual([(await stored()).data, b.db.isBehind, b.db.pending, b.db.task(task)?.title], [later, true, 1, "Mine"]);
  await a.syncer.sync(true);
  assert.deepEqual([a.db.task(other)?.title, a.db.task(task)?.title], ["Other", "Old"]);
  // Even a page that starts again and compares everything leaves it alone.
  await b.restart();
  await b.syncer.sync(true);
  assert.deepEqual([(await stored()).data, b.db.isBehind], [later, true]);
  // The newer app has written the row the old way again: now both changes come together.
  await send([{ id: name, rev: (await stored()).rev, data: await keys.seal("tasks", { ...a.db.main.row("tasks", task)!, note: "from the new app" }) }]);
  await b.syncer.sync(true);
  await a.syncer.sync(true);
  assert.deepEqual([a.db.task(task)?.title, b.db.pending], ["Mine", 0]);
  await send([{ id: strange, rev: (await stored(strange)).rev, data: "AQ==" }]); // the server forgets it for the next tests
  await b.syncer.sync(true);
  assert.equal(b.db.isBehind, false);
}

/** The next version of the page belongs to another server. */
async function anotherAddress(): Promise<void> {
  const a = await Device.make(), body = JSON.stringify({ detail: "The server has moved", moved: server });
  const old = createServer((_, r) => void r.writeHead(410, { Connection: "close" }).end(body)).listen(0, "127.0.0.1");
  await new Promise((go) => old.once("listening", go));
  await a.syncer.moveTo(`http://127.0.0.1:${(old.address() as AddressInfo).port}`);
  const task = a.add("On the way"), { session } = a.db;
  await assert.rejects(a.syncer.sync(), (e: ApiError) => e.problem === "moved" && e.detail === server);
  old.close();
  await a.syncer.moveTo(server);
  assert.notEqual(a.db.session, session);
  await a.syncer.sync(true);
  const b = await Device.make();
  assert.deepEqual([b.db.task(task)?.title, a.db.pending], ["On the way", 0]);
}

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
  // The network swallows a request, and nobody notices for some time.
  await chaos("swallow=1");
  const lost = await arrival("lost", a, la, b);
  console.log(`after a lost request it is there after ${lost.toFixed()} ms`);
  assert.ok(lost > 5000 && lost < 9000, `${lost}`);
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

function dice(more: number): (sides: number) => number {
  let state = BigInt(process.env.ASTERLEO_TEST_SEED ?? 7) + BigInt(more);
  const mask = (1n << 64n) - 1n;
  return (sides) => {
    state = (state + 0x9e3779b97f4a7c15n) & mask;
    let z = ((state ^ (state >> 30n)) * 0xbf58476d1ce4e5b9n) & mask;
    z = ((z ^ (z >> 27n)) * 0x94d049bb133111ebn) & mask;
    return Number((z ^ (z >> 31n)) % BigInt(sides));
  };
}

/** Five devices edit the same tasks while requests get lost, programs are closed, clocks are wrong and the server is restored
 * from a copy. At the end everyone must have the same data and every edit. */
async function nothingIsLost(): Promise<void> {
  const roll = dice(0);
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
    await d.syncer.keys()!.learn(d.db.main.names());
    assert.deepEqual([d.db.pending, d.db.main.digest(d.syncer.keys()!)], [0, db.main.digest(keys)]);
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

/** Three people with two devices each, on a bad connection: they share lists, join them, change the secret and edit the same
 * tasks. The server is restored from a copy in between. */
async function nothingIsLostBetweenPeople(): Promise<void> {
  await chaos("rate=0");
  const roll = dice(1000), devices: Device[] = [];
  for (const [n, skews] of [[0, 40 * 60_000], [-3 * 3_600_000, 700], [0, -86_400_000]].entries()) {
    const name = `p${Date.now() % 1_000_000_000}${n}`;
    await chaos(`user=${name}`);
    const first = await Device.blank(name, skews[0]), second = await Device.blank(name, skews[1]);
    await first.syncer.sync();
    assert.equal(await second.syncer.unlock(first.syncer.code!), true);
    await second.syncer.sync();
    devices.push(first, second);
  }
  await devices[1].window();
  const lists = ["Поездка", "Дом"].map((name) => devices[0].edit((db) => db.addList(name)));
  const add = (d: Device, list: string, title: string): string => d.edit((db) => db.addTask({ title, list }))!;
  lists.forEach((list, n) => [0, 1, 2].forEach((k) => add(devices[0], list, `start ${n}${k}`)));
  const join = async (d: Device, list: string): Promise<void> => d.syncer.sharing.join(findLink(await devices[0].syncer.sharing.link(list, "https://app.example.com/"))!, "Гость");
  await devices[0].syncer.sharing.share(lists[0], "Лев");
  await devices[1].syncer.sync();
  for (const n of [2, 4]) {
    await join(devices[n], lists[0]);
    await devices[n + 1].syncer.sync();
    assert.equal(devices[n + 1].db.tasks.filter((t) => t.list === lists[0]).length, 3);
  }
  const look = await devices[2].syncer.sharing.look(findLink(await devices[0].syncer.sharing.link(lists[0], ""))!);
  assert.deepEqual([look.name, look.people.length, look.tasks.length], ["Поездка", 3, 3]);

  const titles = new Map<string, [number, string][]>(), lines = new Map<string, Set<string>>(), moved = new Set<string>(), syncs: Promise<unknown>[] = [], deeds = { shared: 0, joined: 0, renewed: 0 };
  const began = Date.now(), length = Number(process.env.ASTERLEO_TEST_SECONDS ?? 20) * 1000;
  let [n, copied, restored] = [0, false, false];
  await chaos("rate=0.3");
  while (Date.now() < began + length) {
    n++;
    const k = roll(6), d = devices[k], w = d.windows[roll(d.windows.length)], db = w.store.db, edit = <T>(body: (db: Database) => T): T => w.store.edit(body), at = Date.now();
    const list = db.lists[roll(db.lists.length)].id, t = db.tasks[roll(Math.max(1, db.tasks.length))], what = roll(24), { sharing } = w;
    if (t && what < 3 && db.tasks.length < 20) titles.set(edit((db) => db.addTask({ title: `new ${n}`, list }))!, [[at, `new ${n}`]]);
    else if (t && what >= 3 && what < 8) {
      edit((db) => db.edit("tasks", t.id, { title: `title ${n}` }));
      (titles.get(t.id) ?? titles.set(t.id, []).get(t.id)!).push([at, `title ${n}`]);
    } else if (t && what >= 8 && what < 12) {
      edit((db) => db.setNote(t.id, `${t.note}\nline ${n}`, t.note));
      (lines.get(t.id) ?? lines.set(t.id, new Set()).get(t.id)!).add(`line ${n}`);
    } else if (t && (what === 12 || what === 13)) edit((db) => db.setDone(t.id, !t.isDone));
    else if (t && what === 14) edit((db) => db.edit("tasks", t.id, { is_important: !t.isImportant }));
    else if (t && what === 15 && t.list !== list && !roll(2)) {
      edit((db) => db.edit("tasks", t.id, { list_id: list }));
      moved.add(t.id); // if others edit it in the old place at that moment, it stays there for them, too
    } else if (what === 16) {
      const two = d.windows.length > 1;
      await d.restart();
      if (two) await d.window();
    } else if ((what === 17 || what === 18) && k < 2) await sharing.share(lists[1], "Лев").then(() => deeds.shared++, () => {});
    else if ((what === 19 || what === 20) && k > 1 && devices[0].db.shared.has(lists[1]) && !db.shared.has(lists[1])) await join(d, lists[1]).then(() => deeds.joined++, () => {});
    else if (what === 21 && k < 2) await sharing.remove(lists[0], []).then(() => deeds.renewed++, () => {});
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
  const settle = async (): Promise<void> => { for (let i = 0; i < 4; i++) for (const d of devices) await d.syncer.sync(true); };
  await settle();
  console.log(`${n} actions with shared lists: ${JSON.stringify(deeds)}`);
  // Whoever has missed a new secret on the way gets a new link.
  for (const [n, d] of devices.entries()) for (const list of d.db.sharedIds.filter((id) => d.db.shared.get(id)!.locked)) {
    console.log(`device ${n} needs a new link`);
    await join(d, list);
  }
  await settle();
  for (const n of [0, 2, 4]) {
    assert.deepEqual(rows(devices[n]), rows(devices[n + 1]));
    assert.deepEqual(devices[n].db.lists.map((l) => l.row), devices[n + 1].db.lists.map((l) => l.row));
  }
  const common = (d: Device, list: string) => d.db.tasks.filter((t) => t.list === list && !moved.has(t.id)).map((t) => [t.id, t.title, t.note, t.isDone]);
  for (const list of lists) for (const d of devices) if (d.db.shared.has(list) && devices[0].db.shared.has(list)) assert.deepEqual(common(d, list), common(devices[0], list));
  assert.ok(devices[4].db.shared.has(lists[0]) && devices.every((d) => d.db.pending === 0));
  const found = new Map(devices.flatMap((d) => d.db.tasks.map((t): [string, Task] => [t.id, t])));
  for (const [id, writes] of titles) {
    if (moved.has(id)) continue;
    assert.ok(found.has(id), `${id} is lost`);
    assert.ok(writes.some(([at, x]) => at >= writes.at(-1)![0] - 2500 && x === found.get(id)!.title), `${found.get(id)!.title} instead of ${JSON.stringify(writes)}`);
  }
  for (const [id, expected] of lines) if (!moved.has(id)) assert.deepEqual([...expected].filter((l) => !found.get(id)!.note.split("\n").includes(l)), []);
}
