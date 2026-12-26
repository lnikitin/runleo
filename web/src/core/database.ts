/** Local copy of the data with the rules for editing and merging. The program always works with it; the server is only needed
 * for syncing. */

import { type Day, type Moment, dayAt, isoDay, later, today } from "./day.ts";
import { Group, List, Step, Task, type View, listOf } from "./entities.ts";
import { hex, named, randomId, sha256 } from "./hash.ts";
import { type TodoData, imported, marks } from "./import.ts";
import type { Keys } from "./keys.ts";
import { mergeText } from "./notes.ts";
import { type Recurrence, anchored, encodeRule, nextDay } from "./recurrence.ts";
import { type Json, type Row, type Table, TABLES, continues, edited, intOf, isDeleted, merge, noteBase, revOf, same, shortNote, stamp, textOf, updated, version, wire, withField } from "./rows.ts";

/** An answer of the server, see rust/server/src/sync.rs. */
export interface Reply {
  cursor: string;
  more: boolean;
  reset: boolean;
  now: Moment;
  /** The last revision that the device may have seen before the server was restored from a copy. */
  copy: number;
  /** Revisions of the rows that are stored now, by "table/id". */
  accepted: Map<string, number>;
  /** Rows with their revision in `rev`. */
  items: [Table, Row][];
  rejected: Set<string>;
  /** Names and revisions of rows that cannot be read. */
  damaged: Map<string, number>;
  digest: string | null;
}

export interface NewTask {
  title: string;
  /** The default list if there is none. */
  list?: string | null;
  important?: boolean;
  myDay?: boolean;
  due?: Day | null;
  reminder?: Moment | null;
  rule?: Recurrence | null;
}

/** Numbers of tasks. */
export interface Brought { added: number; changed: number; same: number; deleted: number }

/** The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with. */
const LATEST = 4_102_444_800_000;
const KEEP_DELETED = 60 * 24 * 3_600_000, FORMAT = 3;
const each = <T>(make: () => T): Record<Table, T> => Object.fromEntries(TABLES.map((t) => [t, make()])) as Record<Table, T>;
const KINDS = { groups: Group, lists: List, tasks: Task, steps: Step };

export class Database {
  #rows = each(() => new Map<string, Row>());
  #dirty = each(() => new Set<string>());
  /** How far this device has read the changes on the server. */
  cursor = "";
  /** How far the clock of the server is ahead of this device, in milliseconds. */
  clock = 0;
  /** Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or
   * start. */
  #refused = new Map<string, number>();
  /** Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read. */
  #others = new Map<string, number>();
  server = "";
  username = "";
  /** Changes with every sign-in, so that a late answer to a previous user is not mixed in. */
  session = "";
  /** Settings of this device only. */
  settings: Record<string, Json> = {};
  time: () => Moment = Date.now;
  newId: () => string = randomId;
  /** There is something to save. */
  touched = false;
  #sorted: { [t in Table]?: unknown } = {};

  get hasAccount(): boolean { return this.username !== ""; }
  /** The keys of different accounts are kept under these names. */
  get account(): string { return `${this.username} ${this.server}`; }
  get pending(): number { return TABLES.reduce((n, t) => n + this.#dirty[t].size, 0); }
  get revision(): number { return parseInt(this.cursor) || 0; }
  row(t: Table, id: string): Row | undefined { return this.#rows[t].get(id); }

  #put(t: Table, id: string, row: Row): void {
    this.#rows[t].set(id, row);
    delete this.#sorted[t];
    this.touched = true;
  }

  // File

  static parse(text: string): Database {
    const o = JSON.parse(text) as Record<string, any>, db = new Database();
    if (o.format !== FORMAT) throw new Error("unknown format");
    for (const t of TABLES) {
      for (const row of o.rows[t]) db.#rows[t].set(row.id, row);
      db.#dirty[t] = new Set(o.dirty[t]);
    }
    db.#others = new Map(Object.entries(o.others));
    for (const f of ["cursor", "clock", "server", "username", "session", "settings"] as const) (db as any)[f] = o[f];
    return db;
  }

  text(): string {
    return JSON.stringify({
      rows: Object.fromEntries(TABLES.map((t) => [t, [...this.#rows[t].values()]])), dirty: Object.fromEntries(TABLES.map((t) => [t, [...this.#dirty[t]]])), format: FORMAT,
      others: Object.fromEntries(this.#others), cursor: this.cursor, clock: this.clock, server: this.server, username: this.username, session: this.session, settings: this.settings,
    });
  }

  // Account

  signedIn(server: string, username: string): void {
    if (this.hasAccount && (server !== this.server || username !== this.username)) this.signOut();
    [this.server, this.username, this.session, this.touched] = [server, username, randomId(), true];
  }

  /** Forgets the user but keeps the server address and the settings of the device. */
  signOut(): void {
    [this.#rows, this.#dirty, this.#refused, this.#others, this.#sorted] = [each(() => new Map()), each(() => new Set()), new Map(), new Map(), {}];
    [this.cursor, this.username, this.session, this.touched] = ["", "", "", true];
  }

  set(key: string, value: Json): void {
    if (same(this.settings[key] ?? null, value)) return;
    const { [key]: _, ...rest } = this.settings;
    this.settings = value === null ? rest : { ...rest, [key]: value };
    this.touched = true;
  }

  // Sync

  #mayGo(t: Table, id: string): Row | undefined {
    const row = this.row(t, id);
    return row && this.#refused.get(`${t}/${id}`) !== updated(row) ? row : undefined;
  }

  /** Whether there is something to send. */
  get isWaiting(): boolean {
    return TABLES.some((t) => [...this.#dirty[t]].some((id) => this.#mayGo(t, id)));
  }

  /** Rows to send. A list goes after its tasks: otherwise the other devices would think that they are to be kept. */
  outgoing(limit = 300, size = 1_000_000): [Table, Row][] {
    const waiting = TABLES.flatMap((t) => [...this.#dirty[t]].map((id): [Table, Row | undefined] => [t, this.#mayGo(t, id)])).filter((x): x is [Table, Row] => !!x[1]);
    const goes = ([t, row]: [Table, Row]): number => Number(t === "lists" && isDeleted(row));
    const out: [Table, Row][] = [];
    for (const x of waiting.sort((a, b) => goes(a) - goes(b)).slice(0, limit)) {
      if (size <= 0) break;
      size -= 300 + textOf(x[1], "note").length * 3;
      out.push(x);
    }
    return out;
  }

  /** Takes in the answer of the server to `sent`. */
  merge(reply: Reply, sent: [Table, Row][]): void {
    this.touched = true;
    // The server was restored from a copy: every row is compared anew, and what it lacks is sent again.
    if (reply.reset) this.startOver();
    for (const [t, before] of sent) {
      const id = textOf(before, "id"), name = `${t}/${id}`, rev = reply.accepted.get(name), row = this.row(t, id);
      if (reply.rejected.has(name)) this.#refused.set(name, updated(before));
      if (rev === undefined || !row) continue;
      this.#refused.delete(name);
      const { base: _, ...rest } = row;
      if (updated(row) === updated(before)) {
        this.#dirty[t].delete(id);
        this.#put(t, id, { ...wire(row), rev });
      } else if ("note" in row && version(row) !== version(before)) {
        this.#put(t, id, { ...rest, base: noteBase(before), rev }); // The note that has just been accepted is what the next edit started from.
      } else {
        this.#put(t, id, { ...rest, rev });
      }
    }
    for (const [t, remote] of reply.items) {
      const id = textOf(remote, "id"), local = this.row(t, id);
      if (local && revOf(local) >= revOf(remote)) continue;
      this.#refused.delete(`${t}/${id}`);
      const edited = this.#dirty[t].has(id); // here and not sent yet, or not compared yet
      // Later versions never have earlier stamps. If this one has, the server has given out an old version as a new one.
      const old = !edited && local !== undefined && updated(remote) < updated(local);
      if (local && (edited || old)) {
        const merged = merge(local, remote, !old && revOf(local) > 0, old || (revOf(local) < 0 && revOf(remote) <= reply.copy));
        if (!same(wire(merged), wire(remote))) {
          this.#dirty[t].add(id);
          this.#put(t, id, merged);
          continue;
        }
      }
      this.#dirty[t].delete(id);
      this.#put(t, id, remote);
    }
    this.cursor = reply.cursor;
  }

  /** Every row here as "table" and "id". */
  names(): [Table, string][] {
    return TABLES.flatMap((t) => Array.from(this.#rows[t].keys(), (id): [Table, string] => [t, id]));
  }

  /** Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again. The
   * names of all rows have to be known if there are damaged ones. */
  mergeAll(reply: Reply, sent: [Table, Row][], keys: Keys): void {
    this.merge(reply, sent);
    if (this.#others.size) for (const [t, row] of reply.items) this.#others.delete(keys.name(t, textOf(row, "id")));
    if (!reply.damaged.size) return;
    const here = new Map(this.names().map((x) => [keys.name(...x), x]));
    for (const [name, rev] of reply.damaged) {
      const found = here.get(name);
      if (found) {
        this.#put(...found, { ...this.row(...found)!, rev });
        this.#dirty[found[0]].add(found[1]);
      } else {
        this.#others.set(name, rev);
      }
    }
  }

  /** Sets the clock by the server, which looked at its own at some moment between `asked` and now. Nobody knows when, so a
   * slow answer changes nothing as long as the difference known so far is possible. */
  setClock(server: Moment, asked: Moment): void {
    const now = this.time(), there = Math.min(server, LATEST), ahead = Math.max(Math.min(there - Math.min(asked, now), this.clock), there - now);
    if (ahead !== this.clock) [this.clock, this.touched] = [ahead, true];
  }

  /** After everything has been read. Gives the same result on every device that does it. */
  settle(): void {
    let home = this.defaultList?.id;
    if (!home) {
      home = named("default list");
      this.#write("lists", home, { name: "Tasks", is_default: true, deleted: false, position: 0, show_completed: true, created_at: 0 });
    }
    for (const task of this.tasks) {
      const old = this.row("lists", task.list);
      if (old && !isDeleted(old)) continue;
      // The list was deleted on one device while another one added or edited a task in it.
      const at = Math.max(stamp(task.row, "list_id"), old ? updated(old) : 0) + 1;
      this.#put("tasks", task.id, withField(task.row, "list_id", home, at));
      this.#dirty.tasks.add(task.id);
    }
  }

  /** Checksum of the names and revisions, the same as on the server when both have the same data. */
  digest(keys: Keys): string {
    let [high, low] = [0, 0];
    const add = (name: string, rev: number): void => {
      const h = new DataView(sha256(`${name}/${rev}`).buffer);
      low += h.getUint32(4);
      high = (high + h.getUint32(0) + Math.floor(low / 0x100000000)) % 0x100000000;
      low %= 0x100000000;
    };
    this.#others.forEach((rev, name) => add(name, rev));
    for (const t of TABLES) this.#rows[t].forEach((r, id) => revOf(r) > 0 && add(keys.name(t, id), revOf(r)));
    const out = new DataView(new ArrayBuffer(8));
    out.setUint32(0, high);
    out.setUint32(4, low);
    return hex(new Uint8Array(out.buffer));
  }

  /** Compares every row with the server anew. */
  startOver(): void {
    for (const t of TABLES) {
      for (const [id, row] of [...this.#rows[t]]) {
        this.#dirty[t].add(id);
        this.#put(t, id, { ...row, rev: revOf(row) === 0 ? 0 : -1 });
      }
    }
    this.#others.clear();
    [this.cursor, this.touched] = ["", true];
  }

  /** Old deletions do not have to take up space on every device. */
  forgetDeletions(keys: Keys): void {
    const oldest = this.time() - KEEP_DELETED;
    for (const t of TABLES) {
      for (const [id, r] of [...this.#rows[t]]) {
        if (!isDeleted(r) || updated(r) >= oldest || this.#dirty[t].has(id)) continue;
        this.#rows[t].delete(id);
        this.#others.set(keys.name(t, id), revOf(r));
        this.touched = true;
      }
    }
  }

  // Reading

  #live(t: Table, id: string): Row | undefined {
    const row = this.row(t, id);
    return row && !isDeleted(row) ? row : undefined;
  }

  /** In the order of their positions. As long as nothing changes, it is the same array with the same objects. */
  #all<T extends keyof typeof KINDS>(t: T): InstanceType<(typeof KINDS)[T]>[] {
    return (this.#sorted[t] ??= [...this.#rows[t].values()].filter((r) => !isDeleted(r)).map((r) => entity(t, r))
      .sort((a, b) => a.position - b.position || (a.id < b.id ? -1 : 1))) as InstanceType<(typeof KINDS)[T]>[];
  }

  get groups(): Group[] { return this.#all("groups"); }
  get lists(): List[] { return this.#all("lists"); }
  get tasks(): Task[] { return this.#all("tasks"); }
  get steps(): Step[] { return this.#all("steps"); }
  stepsOf(task: string): Step[] { return this.steps.filter((s) => s.task === task); }
  task(id: string): Task | null { const r = this.#live("tasks", id); return r ? (entity("tasks", r) as Task) : null; }
  list(id: string): List | null { const r = this.#live("lists", id); return r ? (entity("lists", r) as List) : null; }
  get defaultList(): List | null { return this.lists.find((l) => l.isDefault) ?? null; }

  /** Built-in views get the same id on every device. */
  #viewId(kind: string): string { return named(`${this.defaultList?.id ?? "null"}/${kind}`); }

  /** Key of the theme, the same as in the other apps. */
  theme(view: View): string | null {
    const id = listOf(view);
    if (id !== null) return this.list(id)?.color ?? null;
    const color = this.#live("views", this.#viewId(view))?.color;
    return typeof color === "string" ? color : null;
  }

  // Editing

  #write(t: Table, id: string, fields: Row): void {
    const old = this.row(t, id) ?? {};
    // A new edit is always later than the previous one, even if the device clock is behind.
    this.#put(t, id, edited(old, id, fields, Math.max(this.time() + this.clock, updated(old) + 1)));
    this.#dirty[t].add(id);
  }

  add(t: Table, id: string, fields: Row): string {
    this.#write(t, id, { created_at: this.time(), deleted: false, ...fields });
    return id;
  }

  /** Fields that belong together are given together, even if some of them stay the same. */
  edit(t: Table, id: string, fields: Row): void {
    const old = this.#live(t, id);
    if (old && Object.entries(fields).some(([f, v]) => !same(old[f] ?? null, v))) this.#write(t, id, fields);
  }

  setTheme(view: View, key: string | null): void {
    const id = listOf(view);
    if (id !== null) return this.edit("lists", id, { color: key });
    this.#write("views", this.#viewId(view), { kind: view, color: key, deleted: false });
  }

  addGroup(name: string): string { return this.add("groups", this.newId(), { name, position: bottom(this.groups) }); }
  addList(name: string, group: string | null = null): string {
    return this.add("lists", this.newId(), { name, group_id: group, position: bottom(this.lists), show_completed: true });
  }

  /** null until the first sync has brought the default list. */
  addTask(n: NewTask, now: Day = today()): string | null {
    const list = n.list ?? this.defaultList?.id;
    if (!list) return null;
    const due = n.due ?? (n.rule ? now : null);
    return this.add("tasks", this.newId(), {
      list_id: list, title: n.title, note: "", is_completed: false, is_important: !!n.important, my_day: n.myDay ? isoDay(now) : null, due_date: due === null ? null : isoDay(due),
      reminder_at: n.reminder ?? null, recurrence: n.rule ? encodeRule(anchored(n.rule, due!)) : null, position: this.tasks.reduce((m, t) => Math.min(m, t.position), 1) - 1,
    });
  }

  addStep(title: string, task: string): string {
    return this.add("steps", this.newId(), { task_id: task, title, is_completed: false, position: bottom(this.stepsOf(task)) });
  }

  /** `from` is the text that the user started from. Another one may have come since then. */
  setNote(id: string, text: string, from: string): void {
    const old = this.task(id)?.note;
    if (old === undefined) return;
    const note = shortNote(mergeText(from, old, text));
    if (note !== old) this.#write("tasks", id, { note });
  }

  setMyDay(id: string, on: boolean): void { this.edit("tasks", id, { my_day: on ? isoDay(today()) : null }); }
  setReminder(id: string, at: Moment | null): void { this.edit("tasks", id, { reminder_at: at }); }

  setRule(id: string, rule: Recurrence | null, now: Day = today()): void {
    const task = this.task(id);
    if (!task) return;
    const due = task.due ?? now;
    this.edit("tasks", id, rule ? { recurrence: encodeRule(anchored(rule, due)), due_date: isoDay(due) } : { recurrence: null });
  }

  setDue(id: string, due: Day | null): void {
    // No recurrence without a due date; a new due date supplies the day of the month.
    const rule = due === null ? null : this.task(id)?.rule;
    this.edit("tasks", id, { due_date: due === null ? null : isoDay(due), recurrence: rule ? encodeRule(anchored({ ...rule, day: null }, due!)) : null });
  }

  setDone(id: string, done: boolean, now: Moment = this.time()): void {
    const task = this.task(id), rule = done ? task?.rule : null;
    if (!task || task.isDone === done) return;
    this.#write("tasks", id, { is_completed: done, completed_at: done ? now : null, ...(rule ? { recurrence: null } : {}) });
    if (!rule) return;
    const day = dayAt(now), due = task.due ?? day, next = nextDay(rule, due, day);
    // Same id on every device: completing the task twice offline creates no duplicate.
    const nextId = named(`${id}/${isoDay(next)}`);
    if (this.row("tasks", nextId)) return;
    this.#write("tasks", nextId, {
      ...task.row, is_completed: false, completed_at: null, my_day: null, due_date: isoDay(next), created_at: now, recurrence: encodeRule(anchored(rule, due)),
      reminder_at: task.reminder === null ? null : later(task.reminder, next - due),
    });
    // The note goes on from here: if another device has made the same task, the two notes have a common past.
    this.#put("tasks", nextId, continues(this.row("tasks", nextId)!, task.row));
    for (const step of this.stepsOf(id)) this.#write("steps", named(`${nextId}/${step.id}`), { ...step.row, task_id: nextId, is_completed: false });
  }

  delete(t: Table, id: string): void { this.edit(t, id, { deleted: true }); }
  restore(task: Task): void { this.#write("tasks", task.id, { ...task.row, deleted: false }); }

  deleteList(id: string): void {
    for (const task of this.tasks) if (task.list === id) this.delete("tasks", task.id);
    this.delete("lists", id);
  }

  /** The lists of the group stay. */
  deleteGroup(id: string): void {
    for (const list of this.lists) if (list.group === id) this.edit("lists", list.id, { group_id: null });
    this.delete("groups", id);
  }

  /** Adds what another app had. The rows have the same id at every import and the time of their last change there. What has
   * been deleted here stays deleted, unless the user asks to `restore` it. */
  bring(data: TodoData, restore: boolean): Brought {
    const result: Brought = { added: 0, changed: 0, same: 0, deleted: 0 };
    for (const [t, row] of data.rows) {
      const id = textOf(row, "id"), old = this.row(t, id), whole: Row = { deleted: false, todo: marks(row, t), ...row }, count = Number(t === "tasks");
      if (!old) {
        this.#put(t, id, whole);
        this.#dirty[t].add(id);
        result.added += count;
      } else if (isDeleted(old)) {
        if (restore) this.#write(t, id, whole);
        result[restore ? "added" : "deleted"] += count;
      } else {
        const fields = imported(old, row, t);
        if (Object.keys(fields).length) this.#write(t, id, fields);
        result[Object.keys(fields).some((f) => f !== "todo") ? "changed" : "same"] += count;
      }
    }
    return result;
  }

  /** Moves an item to position `to` in the displayed order, counted without the item itself. */
  reorder(t: Table, shown: readonly { id: string; position: number }[], from: number, to: number): void {
    const items = [...shown];
    items.splice(to, 0, ...items.splice(from, 1));
    const a = items[to - 1]?.position, b = items[to + 1]?.position;
    if (a !== undefined && b !== undefined && b - a < 1e-6) return items.forEach((x, position) => this.#write(t, x.id, { position }));
    this.#write(t, items[to].id, { position: a === undefined ? (b ?? 0) - 1 : b === undefined ? a + 1 : (a + b) / 2 });
  }

  /** For the tests */
  fieldInt(t: Table, id: string, field: string): number | null { return intOf(this.row(t, id) ?? {}, field); }
}

/** The object of a row, always the same one: so the screen sees at once what has not changed. */
const made = new WeakMap<Row, Group | List | Task | Step>();
function entity(t: keyof typeof KINDS, row: Row): Group | List | Task | Step {
  return made.get(row) ?? made.set(row, new KINDS[t](row)).get(row)!;
}

const bottom = (items: readonly { position: number }[]): number => items.reduce((m, x) => Math.max(m, x.position), 0) + 1;
