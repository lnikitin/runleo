/** Local copy of the data with the rules for editing and merging. The program always works with it; the server is only needed
 * for syncing. */

import { chosen } from "./choices.ts";
import { type Day, type Moment, dayAt, isoDay, later, today } from "./day.ts";
import { Group, List, Step, Task, type View, listOf } from "./entities.ts";
import { type Attachment, type NoRoom, type Room, type Upload, lengthOf } from "./files.ts";
import { named, randomId } from "./hash.ts";
import { type TodoData, imported, marks } from "./import.ts";
import type { Keys } from "./keys.ts";
import { mergeText } from "./notes.ts";
import { type Recurrence, anchored, encodeRule, nextDay } from "./recurrence.ts";
import { ACCOUNT, FILE, type Json, type Row, type Table, continues, intOf, isDeleted, same, shortNote, stamp, textOf, updated, withField } from "./rows.ts";
import { type Reply, Rows, each } from "./rowstore.ts";
import { PERSONAL, Shared, SharedLists } from "./shared.ts";

export interface NewTask {
  title: string;
  /** The default list if there is none. */
  list?: string | null;
  important?: boolean;
  myDay?: boolean;
  due?: Day | null;
  reminder?: Moment | null;
  rule?: Recurrence | null;
  /** A member of the list, if it is shared */
  assignee?: string | null;
}

/** Numbers of tasks. */
export interface Brought { added: number; changed: number; same: number; deleted: number }

/** The latest time that a server may name, the year 2100: the stamps stay numbers that every app can count with. */
const LATEST = 4_102_444_800_000;
const FORMAT = 3;
const KINDS = { groups: Group, lists: List, tasks: Task, steps: Step };
/** Which tables a kind of object is made of */
const PARTS: Record<keyof typeof KINDS, Table[]> = { groups: ["groups"], lists: ["lists", "spaces"], tasks: ["tasks", "own"], steps: ["steps"] };

export class Database extends SharedLists {
  server = "";
  username = "";
  /** Changes with every sign-in, so that a late answer to a previous user is not mixed in. */
  session = "";
  /** Settings of this device only. */
  settings: Record<string, Json> = {};
  /** Files that are not on the server yet */
  uploads: readonly Upload[] = [];
  /** Room for files on the server, as far as it is known */
  room: Room | null = null;
  newId: () => string = randomId;
  #touched = false;
  #sorted: { [t in Table]?: { at: string; all: unknown } } = {};

  get hasAccount(): boolean { return this.username !== ""; }
  /** The keys of different accounts are kept under these names. */
  get account(): string { return `${this.username} ${this.server}`; }
  /** Edits that the server does not have yet */
  get pending(): number { return this.stores.reduce((n, s) => n + s.pending, this.uploads.filter((u) => u.state === "waiting" && !u.problem).length); }
  /** Another device has a newer app. */
  get isBehind(): boolean { return this.stores.some((s) => s.isBehind); }
  /** There is something to save. */
  get touched(): boolean { return this.#touched || this.stores.some((s) => s.touched); }
  set touched(on: boolean) {
    this.#touched = on;
    if (!on) for (const s of this.stores) s.touched = false;
  }

  // File

  static parse(text: string): Database {
    const o = JSON.parse(text) as Record<string, any>, db = new Database();
    if (o.format !== FORMAT) throw new Error("unknown format");
    db.main = Rows.parse(o, ACCOUNT, db.changes);
    for (const [id, x] of Object.entries(o.shared ?? {})) db.shared.set(id, Shared.parse(x as Record<string, any>, db.changes));
    db.moving = new Map(Object.entries(o.moving ?? {}));
    [db.uploads, db.room] = [o.uploads ?? [], o.room ?? null];
    for (const f of ["clock", "server", "username", "session", "settings"] as const) (db as any)[f] = o[f];
    return db;
  }

  text(): string {
    return JSON.stringify({
      ...this.main.saved(), shared: Object.fromEntries(Array.from(this.shared, ([id, s]) => [id, s.saved()])), moving: Object.fromEntries(this.moving), format: FORMAT,
      clock: this.clock, server: this.server, username: this.username, session: this.session, settings: this.settings,
      uploads: this.uploads, room: this.room,
    });
  }

  // Account

  signedIn(server: string, username: string): void {
    if (this.hasAccount && (server !== this.server || username !== this.username)) this.signOut();
    [this.server, this.username, this.session, this.touched] = [server, username, randomId(), true];
  }

  /** The account is at another address. What the old server still answers does not count. */
  moved(server: string): void { [this.server, this.session, this.touched] = [server, randomId(), true]; }

  /** Forgets the user but keeps the server address and the settings of the device. */
  signOut(): void {
    this.changes = each(() => 0);
    [this.main, this.shared, this.moving, this.#sorted] = [new Rows(ACCOUNT, this.changes), new Map(), new Map(), {}];
    [this.uploads, this.room] = [[], null];
    [this.username, this.session, this.touched] = ["", "", true];
  }

  set(key: string, value: Json): void {
    if (same(this.settings[key] ?? null, value)) return;
    const { [key]: _, ...rest } = this.settings;
    this.settings = value === null ? rest : { ...rest, [key]: value };
    this.touched = true;
  }

  // Sync

  /** Whether there is something to send or to read. `null` are the rows of the account. */
  isWaiting(place: string | null): boolean { return !!this.store(place)?.isWaiting((t, id) => this.isHeld(place, t, id)); }
  outgoing(place: string | null): [Table, Row][] { return this.store(place)?.outgoing((t, id) => this.isHeld(place, t, id)) ?? []; }

  /** Takes in the answer of the server to `sent`. */
  merge(place: string | null, reply: Reply, sent: [Table, Row][], keys: Keys): void {
    const late = place === null ? this.late(reply) : [];
    this.store(place)?.mergeAll(reply, sent, keys);
    this.followMoves(late);
  }

  /** Sets the clock by the server, which looked at its own at some moment between `asked` and now. Nobody knows when, so a
   * slow answer changes nothing as long as the difference known so far is possible. */
  setClock(server: Moment, asked: Moment): void {
    const now = this.time(), there = Math.min(server, LATEST), ahead = Math.max(Math.min(there - Math.min(asked, now), this.clock), there - now);
    if (ahead !== this.clock) [this.clock, this.touched] = [ahead, true];
  }

  /** After everything has been read. Gives the same result on every device that does it. */
  settle(): void {
    this.joinLate();
    let home = this.defaultList?.id;
    if (!home) {
      home = named("default list");
      this.write(null, "lists", home, { name: "Tasks", is_default: true, deleted: false, position: 0, show_completed: true, created_at: 0 });
    }
    for (const task of this.main.allLive("tasks")) {
      const old = this.main.row("lists", textOf(task, "list_id"));
      // Or the list is shared, and the task follows it as soon as it is here.
      if (old && (!isDeleted(old) || this.main.live("spaces", textOf(old, "moved")))) continue;
      // The list was deleted on one device while another one added or edited a task in it.
      const at = Math.max(stamp(task, "list_id"), old ? updated(old) : 0) + 1;
      this.main.put("tasks", withField(task, "list_id", home, at));
    }
  }

  // Reading

  /** In the order of their positions. As long as nothing changes, it is the same array with the same objects. */
  #all<T extends keyof typeof KINDS>(t: T): InstanceType<(typeof KINDS)[T]>[] {
    const at = PARTS[t].map((x) => this.changes[x]).join();
    if (this.#sorted[t]?.at !== at) {
      const all = [...this.main.allLive(t), ...this.sharedRows(t)].map((r) => entity(t, r)).sort((a, b) => a.position - b.position || (a.id < b.id ? -1 : 1));
      this.#sorted[t] = { at, all };
    }
    return this.#sorted[t]!.all as InstanceType<(typeof KINDS)[T]>[];
  }

  get groups(): Group[] { return this.#all("groups"); }
  get lists(): List[] { return this.#all("lists"); }
  get tasks(): Task[] { return this.#all("tasks"); }
  get steps(): Step[] { return this.#all("steps"); }
  stepsOf(task: string): Step[] { return this.steps.filter((s) => s.task === task); }
  task(id: string): Task | null { const r = this.seen("tasks", id); return r ? (entity("tasks", r) as Task) : null; }
  list(id: string): List | null { const r = this.seen("lists", id); return r ? (entity("lists", r) as List) : null; }
  get defaultList(): List | null { return this.lists.find((l) => l.isDefault && this.main.live("lists", l.id)) ?? null; }

  /** Built-in views get the same id on every device. */
  viewId(kind: string): string { return named(`${this.defaultList?.id ?? "null"}/${kind}`); }

  /** Key of the theme, the same as in the other apps. */
  theme(view: View): string | null {
    const id = listOf(view);
    if (id !== null) return this.list(id)?.color ?? null;
    const color = this.main.live("views", this.viewId(view))?.color;
    return typeof color === "string" ? color : null;
  }

  // Editing

  #add(place: string | null, t: Table, id: string, fields: Row): string {
    this.write(place, t, id, { created_at: this.time(), deleted: false, ...fields });
    return id;
  }

  /** A row of the account */
  add(t: Table, id: string, fields: Row): string { return this.#add(null, t, id, fields); }

  /** Fields that belong together are given together, even if some of them stay the same. */
  edit(t: Table, id: string, fields: Row): void {
    const old = this.seen(t, id);
    if (old && Object.entries(fields).some(([f, v]) => !same(old[f] ?? null, v))) this.apply(t, id, fields);
  }

  /** A new task in the list `list`, which may be a shared one */
  putTask(id: string, list: string, fields: Row): string {
    const place = this.sharedList(list), all = { title: "", note: "", position: 0, is_completed: false, ...fields };
    const personal = Object.entries(all).filter(([f]) => place !== null && PERSONAL.includes(f));
    this.#add(place, "tasks", id, { list_id: list, ...Object.fromEntries(Object.entries(all).filter(([f]) => place === null || !PERSONAL.includes(f))) });
    if (personal.some(([, v]) => v !== null && v !== false)) this.write(null, "own", id, { ...Object.fromEntries(personal), deleted: false });
    return id;
  }

  putStep(id: string, task: string, fields: Row): string { return this.#add(this.place("tasks", task), "steps", id, { ...fields, task_id: task }); }

  setTheme(view: View, key: string | null): void {
    const id = listOf(view);
    if (id !== null) return this.edit("lists", id, { color: key });
    this.write(null, "views", this.viewId(view), { kind: view, color: key, deleted: false });
  }

  addGroup(name: string): string { return this.add("groups", this.newId(), { name, position: bottom(this.groups) }); }
  addList(name: string, group: string | null = null): string {
    return this.add("lists", this.newId(), { name, group_id: group, position: bottom(this.lists), show_completed: true });
  }

  /** The place above all tasks */
  get top(): number { return this.tasks.reduce((m, t) => Math.min(m, t.position), 1) - 1; }

  /** null until the first sync has brought the default list. */
  addTask(n: NewTask, now: Day = today()): string | null {
    const list = n.list ?? this.defaultList?.id;
    if (!list) return null;
    const due = n.due ?? (n.rule ? now : null), place = this.sharedList(list), me = place === null ? "" : this.member(place);
    return this.putTask(this.newId(), list, {
      title: n.title, note: "", is_completed: false, is_important: !!n.important, my_day: n.myDay ? isoDay(now) : null, due_date: due === null ? null : isoDay(due),
      reminder_at: n.reminder ?? null, recurrence: n.rule ? encodeRule(anchored(n.rule, due!)) : null, position: chosen(this, "new_below") ? bottom(this.tasks) : this.top,
      ...(n.assignee ? { assigned_to: n.assignee, assigned_by: me } : {}), ...(me ? { created_by: me } : {}),
    });
  }

  /** Only for a task in a shared list */
  assign(id: string, member: string | null): void {
    const place = this.place("tasks", id);
    this.edit("tasks", id, { assigned_to: member, assigned_by: place === null ? null : this.member(place) });
  }

  addStep(title: string, task: string): string {
    return this.putStep(this.newId(), task, { title, is_completed: false, position: bottom(this.stepsOf(task)) });
  }

  /** `from` is the text that the user started from. Another one may have come since then. */
  setNote(id: string, text: string, from: string): void {
    const old = this.task(id)?.note;
    if (old === undefined) return;
    const note = shortNote(mergeText(from, old, text));
    if (note !== old) this.write(this.place("tasks", id), "tasks", id, { note });
  }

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
    if (!rule) return this.finish(id, done, now, null);
    const day = dayAt(now), due = task.due ?? day, next = nextDay(rule, due, day);
    // Same id on every device: completing the task twice offline creates no duplicate.
    this.finish(id, done, now, [named(`${id}/${isoDay(next)}`), {
      is_completed: false, completed_at: null, my_day: null, due_date: isoDay(next), created_at: now, recurrence: encodeRule(anchored(rule, due)),
      reminder_at: task.reminder === null ? null : later(task.reminder, next - due),
    }]);
  }

  /** Ticks a task off. If it repeats, `next` are the id of the next one and the fields that are different there. */
  finish(id: string, done: boolean, now: Moment, next: [string, Row] | null): void {
    const place = this.place("tasks", id), store = this.store(place), old = store?.live("tasks", id);
    if (!store || !old) return;
    this.write(place, "tasks", id, {
      is_completed: done, completed_at: done ? now : null, ...(next ? { recurrence: null } : {}), ...(place === null ? {} : { completed_by: done ? this.member(place) : null }),
    });
    if (!next) return;
    const [nextId, fields] = next;
    if (!store.row("tasks", nextId)) {
      // The reminder and the star of a shared task are a matter of each member, see `follow`.
      const own: Row = place === null ? fields : { ...Object.fromEntries(Object.entries(fields).filter(([f]) => !PERSONAL.includes(f))), from: id, completed_by: null };
      this.write(place, "tasks", nextId, { ...old, ...own });
      // The note goes on from here: if another device has made the same task, the two notes have a common past.
      store.put("tasks", continues(store.row("tasks", nextId)!, old));
      for (const step of store.allLive("steps")) {
        if (step.task_id === id) this.write(place, "steps", named(`${nextId}/${textOf(step, "id")}`), { ...step, task_id: nextId, is_completed: false });
      }
    }
    if (place !== null) this.follow(place);
  }

  // Files. See files.ts for what happens to their content.

  /** Whether the server keeps files. Until it has said so, nobody knows. */
  get allowsFiles(): boolean { return (this.room?.limit ?? 0) > 0; }

  setRoom(room: Room): void {
    if (this.room && (["used", "limit", "file", "task"] as const).every((f) => this.room![f] === room[f])) return;
    if (this.room && (room.used < this.room.used || room.limit > this.room.limit)) this.uploads = this.uploads.map((u) => (u.problem === "full" ? { ...u, problem: undefined } : u));
    [this.room, this.touched] = [room, true];
  }

  /** Files of this task that are still on their way */
  uploadsOf(task: string): Upload[] { return this.uploads.filter((u) => u.task === task && u.state === "waiting"); }

  /** Why a file of this size may not be added to the task, or null */
  checkFile(task: string, size: number): NoRoom | null {
    if (!this.room) return null;
    const own = [...(this.task(task)?.files ?? []), ...this.uploadsOf(task)], sum = (all: readonly { size: number }[]) => all.reduce((n, f) => n + f.size, 0);
    if (size > this.room.file) return "large";
    if (sum(own) + size > this.room.task || own.length >= 100) return "task";
    return this.room.used + this.uploads.reduce((n, u) => n + (u.state === "waiting" ? lengthOf(u.size) : 0), 0) + size > this.room.limit ? "full" : null;
  }

  /** The task has this file, or has had it, or it is on its way. */
  knowsFile(task: string, id: string): boolean {
    return this.uploads.some((u) => u.id === id) || (this.main.row("tasks", task) ?? {})[FILE + id] !== undefined;
  }

  addUpload(task: string, f: Omit<Attachment, "at">): void {
    const last = [...(this.task(task)?.files ?? []), ...this.uploadsOf(task)].reduce((n, x) => Math.max(n, x.at), 0);
    this.uploads = [...this.uploads, { ...f, at: Math.max(this.time(), last + 1), task, state: "waiting" }];
    this.touched = true;
  }

  #setUpload(id: string, change: Partial<Upload>): void {
    this.uploads = this.uploads.map((u) => (u.id === id ? { ...u, ...change } : u));
    this.touched = true;
  }

  /** Everything of the file is on the server. */
  fileArrived(id: string): void {
    const u = this.uploads.find((u) => u.id === id && u.state === "waiting");
    if (!u) return;
    const there = this.task(u.task) !== null;
    this.#setUpload(id, { state: there ? "sent" : "cancelled" });
    if (there) this.apply("tasks", u.task, { [FILE + id]: { name: u.name, size: u.size, key: u.key, at: u.at } });
  }

  fileProblem(id: string, problem: NoRoom): void { this.#setUpload(id, { problem }); }
  /** The user wants to try again to send it. */
  retryFile(id: string): void { this.#setUpload(id, { problem: undefined }); }

  removeFile(task: string, id: string): void {
    if (this.uploads.some((u) => u.id === id && u.state === "waiting")) this.#setUpload(id, { state: "cancelled" });
    else if (this.task(task)?.files.some((f) => f.id === id)) this.apply("tasks", task, { [FILE + id]: null });
  }

  /** The next one that something can be done about */
  nextUpload(): Upload | null {
    return this.uploads.find((u) => {
      if (u.state === "sent") return !this.store(this.place("tasks", u.task))?.isDirty("tasks", u.task);
      return u.state === "cancelled" || !u.problem || !this.task(u.task);
    }) ?? null;
  }

  dropUpload(id: string): void { [this.uploads, this.touched] = [this.uploads.filter((u) => u.id !== id), true]; }

  delete(t: Table, id: string): void { this.edit(t, id, { deleted: true }); }
  restore(task: Task): void {
    const place = this.sharedList(task.list);
    this.write(place, "tasks", task.id, { ...Object.fromEntries(Object.entries(task.row).filter(([f]) => place === null || !PERSONAL.includes(f))), deleted: false });
  }

  /** A list of the account. A shared one is left instead, see sharing.ts. */
  deleteList(id: string): void {
    if (this.sharedList(id) !== null) return;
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
      const id = textOf(row, "id"), old = this.main.row(t, id), whole: Row = { deleted: false, todo: marks(row, t), ...row }, count = Number(t === "tasks");
      if (this.place(t, id) !== null) {
        result.same += count; // it is in a shared list now, and what happens to it there is up to the members
      } else if (!old) {
        this.main.put(t, whole);
        result.added += count;
      } else if (isDeleted(old)) {
        if (restore) this.write(null, t, id, whole);
        result[restore ? "added" : "deleted"] += count;
      } else {
        const fields = imported(old, row, t);
        if (Object.keys(fields).length) this.write(null, t, id, fields);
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
    if (a !== undefined && b !== undefined && b - a < 1e-6) return items.forEach((x, position) => this.apply(t, x.id, { position }));
    this.apply(t, items[to].id, { position: a === undefined ? (b ?? 0) - 1 : b === undefined ? a + 1 : (a + b) / 2 });
  }

  /** For the tests */
  fieldInt(t: Table, id: string, field: string): number | null { return intOf(this.seen(t, id) ?? {}, field); }
}

/** The object of a row, always the same one: so the screen sees at once what has not changed. */
const made = new WeakMap<Row, Group | List | Task | Step>();
function entity(t: keyof typeof KINDS, row: Row): Group | List | Task | Step {
  return made.get(row) ?? made.set(row, new KINDS[t](row)).get(row)!;
}

const bottom = (items: readonly { position: number }[]): number => items.reduce((m, x) => Math.max(m, x.position), 0) + 1;
