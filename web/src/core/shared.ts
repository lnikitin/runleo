/** Shared lists. Each one has rows of its own with a secret of its own, and here is how the rows of the account and those of the
 * shared lists make one whole: the screens see one set of lists and tasks and do not have to know where a row is.
 * server/tools/asterleo.py has the same rules and explains them. */

import { type Moment, parseDay } from "./day.ts";
import { type Json, type Row, SHARED, type Table, ACCOUNT, edited, isDeleted, intOf, merge, only, revOf, same, textOf, updated, wire, without } from "./rows.ts";
import { type Person, tones } from "./queries.ts";
import { type Reply, Rows, each } from "./rowstore.ts";

/** Where a list is and how it looks is a matter of taste, so these fields of a shared list are in the account of each member. */
export const PLACE: readonly string[] = ["position", "group_id", "color", "sort_by", "show_completed"];
/** The same with these fields of a task. */
export const PERSONAL: readonly string[] = ["my_day", "is_important", "reminder_at"];
const MOVABLE: readonly Table[] = ["lists", "tasks", "steps"];

export class Shared {
  store: Rows;
  /** From which the keys come, in hex */
  secret: string;
  /** There is another secret, and it could not be opened: the user needs a new link. What has been edited stays here until then. */
  locked = false;

  constructor(secret: string, store: Rows) {
    this.secret = secret;
    this.store = store;
  }

  static parse(o: Record<string, any>, changes: Record<Table, number>): Shared {
    const s = new Shared(o.secret, Rows.parse(o, SHARED, changes));
    s.locked = o.locked === true;
    return s;
  }

  saved(): object { return { ...this.store.saved(), secret: this.secret, locked: this.locked }; }

  /** Everything goes to the server anew, sealed with another secret. */
  renew(secret: string): void {
    [this.secret, this.locked] = [secret, false];
    this.store.startOver();
  }
}

const split = (r: Row, names: readonly string[]): [Row, Row] => {
  const all = Object.entries(r);
  return [Object.fromEntries(all.filter(([f]) => names.includes(f))), Object.fromEntries(all.filter(([f]) => !names.includes(f)))];
};
const isSet = (v: Json | undefined): boolean => v !== undefined && v !== null && v !== false;

/** The rows of the account and of the shared lists */
export class SharedLists {
  protected changes = each(() => 0);
  /** The rows of the account */
  main = new Rows(ACCOUNT, this.changes);
  /** Shared lists by their ids */
  shared = new Map<string, Shared>();
  /** Edits of rows that have moved into a shared list on another device in the meantime, by "table/id". They follow the row. */
  moving = new Map<string, Row>();
  /** How far the clock of the server is ahead of this device, in milliseconds. */
  clock = 0;
  time: () => Moment = Date.now;
  readonly #seen = new WeakMap<Row, { own: Row | undefined; list: string; row: Row }>();

  get stores(): Rows[] { return [this.main, ...Array.from(this.shared.values(), (s) => s.store)]; }
  /** `null` are the rows of the account. */
  store(place: string | null): Rows | undefined { return place === null ? this.main : this.shared.get(place)?.store; }
  /** In an order that does not depend on when they came */
  get sharedIds(): string[] { return [...this.shared.keys()].sort(); }

  write(place: string | null, t: Table, id: string, fields: Row): void { this.store(place)?.write(t, id, fields, this.time() + this.clock); }

  // What the screens show

  /** The shared list where this row is; null if it is a row of the account. */
  place(t: Table, id: string): string | null {
    if (t === "lists") return this.sharedList(id);
    if (this.main.live(t, id)) return null;
    return this.sharedIds.find((list) => this.store(list)!.live(t, id)) ?? null;
  }

  /** The list itself if it is a shared one */
  sharedList(id: string): string | null { return !this.main.live("lists", id) && this.shared.has(id) ? id : null; }

  #listRow(id: string): Row {
    const mine = this.main.row("spaces", id) ?? {};
    // Its deletion by a member does not count: they leave it instead.
    return { id, name: textOf(this.store(id)!.row("lists", id) ?? {}, "name"), ...Object.fromEntries(PLACE.map((f) => [f, mine[f] ?? null])) };
  }

  #taskRow(list: string, row: Row): Row {
    const own = this.main.live("own", textOf(row, "id")), known = this.#seen.get(row);
    if (known && known.own === own && known.list === list) return known.row; // the screen sees at once what has not changed
    const made = { ...row, list_id: list, my_day: own?.my_day ?? null, is_important: own?.is_important === true, reminder_at: own?.reminder_at ?? null };
    this.#seen.set(row, { own, list, row: made });
    return made;
  }

  /** Nobody can put a row in the place of one of the account. */
  protected sharedRows(t: Table): Row[] {
    const lists = this.sharedIds;
    if (t === "lists") return lists.filter((id) => !this.main.live(t, id)).map((id) => this.#listRow(id));
    const seen = new Set<string>(), out: Row[] = [];
    for (const list of lists) for (const row of this.store(list)!.allLive(t)) {
      const id = textOf(row, "id");
      if (seen.has(id) || this.main.live(t, id)) continue;
      seen.add(id);
      out.push(t === "tasks" ? this.#taskRow(list, row) : row);
    }
    return out;
  }

  /** A row as the screens see it */
  protected seen(t: Table, id: string): Row | undefined {
    const own = this.main.live(t, id);
    if (own) return own;
    if (t === "lists") return this.shared.has(id) ? this.#listRow(id) : undefined;
    const list = this.place(t, id), row = list === null ? undefined : this.store(list)!.live(t, id);
    return row && t === "tasks" ? this.#taskRow(list!, row) : row;
  }

  /** The user's own name among the members, as the server knows it */
  member(list: string): string { return textOf(this.main.row("spaces", list) ?? {}, "member"); }
  owns(list: string): boolean { return this.main.row("spaces", list)?.owner === true; }

  /** How the user is called in shared lists */
  get ownName(): string { return [...this.shared].map(([list, s]) => textOf(s.store.row("people", this.member(list)) ?? {}, "name")).find(Boolean) ?? ""; }
  setOwnName(list: string, name: string): void { this.write(list, "people", this.member(list), { name }); }

  /** Members with the names that they have given themselves */
  people(list: string): Person[] {
    const all = this.store(list)?.allLive("people") ?? [], colors = tones(all.map((r) => textOf(r, "id")));
    return all.map((r, i) => ({ id: textOf(r, "id"), name: textOf(r, "name"), tone: colors[i]! })).sort((a, b) => a.name.localeCompare(b.name) || (a.id < b.id ? -1 : 1));
  }

  // Editing

  /** An edit of a list, a task or a step, wherever it is */
  apply(t: Table, id: string, fields: Row): void {
    if (t === "tasks" && typeof fields.list_id === "string" && this.sharedList(fields.list_id) !== this.place(t, id)) {
      this.moveTask(id, fields.list_id);
      const { list_id: _, ...rest } = fields;
      fields = rest;
    }
    const list = this.place(t, id);
    if (list === null) {
      if (Object.keys(fields).length) this.write(null, t, id, fields);
      return;
    }
    const [personal, common] = split(fields, t === "tasks" ? PERSONAL : t === "lists" ? PLACE : []);
    if (Object.keys(personal).length) t === "tasks" ? this.write(null, "own", id, { ...personal, deleted: false }) : this.write(null, "spaces", id, personal);
    if (Object.keys(common).length) this.write(list, t, id, common);
  }

  // Moving between the account and shared lists

  /** A row leaves its old place only after it has arrived at the new one. Otherwise it would be nowhere if this device broke
   * down in between. */
  protected isHeld(place: string | null, t: Table, id: string): boolean {
    const here = this.store(place), row = here?.row(t, id);
    if (!MOVABLE.includes(t) || !row || !isDeleted(row)) return false;
    return this.stores.some((s) => s !== here && s.isDirty(t, id) && s.live(t, id));
  }

  /** Puts a row into another store, with the times of its fields and the history of its note. */
  bringIn(target: string | null, t: Table, row: Row, fields: Row = {}): void {
    const whole: Row = { ...without(row, "moved"), deleted: false }, id = textOf(row, "id"), store = this.store(target), old = store?.row(t, id), now = this.time() + this.clock;
    if (!store) return;
    if (!old) return store.put(t, edited(whole, id, { ...fields, deleted: false }, Math.max(now, updated(whole) + 1)));
    if (!isDeleted(old)) return this.#followRow(target, t, whole); // another device has brought it already
    store.write(t, id, { ...whole, ...fields, ...("moved" in old ? { moved: null } : {}) }, now);
  }

  /** My Day, the star and the reminder of a task that goes into a shared list, with the times when they were set */
  #keepOwn(row: Row): void {
    const id = textOf(row, "id");
    if (this.main.row("own", id)) this.write(null, "own", id, { ...Object.fromEntries(PERSONAL.map((f) => [f, row[f] ?? null])), deleted: false });
    else if (PERSONAL.some((f) => isSet(row[f]))) this.main.put("own", only(row, ...PERSONAL));
  }

  /** Moves a task with its steps into the list of another store. */
  moveTask(id: string, list: string): void {
    const from = this.place("tasks", id), to = this.sharedList(list), source = this.store(from)!;
    let row = source.row("tasks", id);
    if (!row) return;
    const gone: Row = { deleted: true, ...(from === null && to !== null ? { moved: to } : {}) };
    if (from === null) {
      this.#keepOwn(row);
      row = without(row, ...PERSONAL);
    } else if (to === null) {
      row = this.#taskRow(from, row);
      if (this.main.live("own", id)) this.write(null, "own", id, { deleted: true });
    }
    this.bringIn(to, "tasks", row, { list_id: list });
    this.write(from, "tasks", id, gone);
    for (const step of source.allLive("steps")) {
      if (step.task_id !== id) continue;
      this.bringIn(to, "steps", step);
      this.write(from, "steps", textOf(step, "id"), gone);
    }
  }

  /** Edits that lose against the move of their row: those made here, and those that others have sent before this device sent the
   * move. Call it before the answer is taken in, and `followMoves` after that. */
  protected late(reply: Reply): [Table, Row][] {
    const here = MOVABLE.flatMap((t) => this.main.dirty(t).map((id): [Table, Row | undefined] => [t, this.main.live(t, id)])).filter((x): x is [Table, Row] => !!x[1]);
    return [...here, ...reply.items.filter(([t, r]) => MOVABLE.includes(t) && !isDeleted(r) && textOf(this.main.row(t, textOf(r, "id")) ?? {}, "moved"))];
  }

  protected followMoves(late: [Table, Row][]): void {
    // An edit from the server counts instead of the one that was made here.
    for (const [name, [t, row]] of new Map(late.map((x) => [`${x[0]}/${textOf(x[1], "id")}`, x]))) {
      const now = this.main.row(t, textOf(row, "id")), known = this.moving.get(name);
      if (now && isDeleted(now) && textOf(now, "moved")) this.moving.set(name, known ? merge(known, { ...row, rev: 0 }, false, false) : row);
    }
  }

  /** What another device has edited or added here without knowing yet that the list is shared goes there, too. */
  joinLate(): void {
    if (!this.shared.size && !this.moving.size) return;
    const ready = (list: string): boolean => !!this.store(list || null)?.isReady && list !== "";
    for (const t of MOVABLE) for (const row of this.main.allLive(t)) {
      if (!this.shared.has(textOf(row, "moved"))) continue;
      this.moving.set(`${t}/${textOf(row, "id")}`, row); // an edit that is later than the move has brought it back
      this.write(null, t, textOf(row, "id"), { deleted: true });
    }
    for (const row of this.main.allLive("tasks")) {
      const list = this.main.row("lists", textOf(row, "list_id"));
      if (list && isDeleted(list) && ready(textOf(list, "moved"))) this.moveTask(textOf(row, "id"), textOf(list, "moved"));
    }
    for (const row of this.main.allLive("steps")) {
      const task = this.main.row("tasks", textOf(row, "task_id")), to = textOf(task ?? {}, "moved");
      if (!task || !isDeleted(task) || !ready(to)) continue;
      this.bringIn(to, "steps", row);
      this.write(null, "steps", textOf(row, "id"), { deleted: true, moved: to });
    }
    for (const [name, row] of [...this.moving]) {
      const [t, id] = [name.slice(0, name.indexOf("/")) as Table, textOf(row, "id")], to = textOf(this.main.row(t, id) ?? {}, "moved");
      if (ready(to)) this.#followRow(to, t, row);
      if (!ready(to) && this.main.live("spaces", to)) continue;
      this.moving.delete(name);
      this.main.touched = true;
    }
  }

  /** Joins an edit that was made in the old place with the row in the new one. */
  #followRow(target: string | null, t: Table, edit: Row): void {
    const row = t === "lists" ? only(edit, "name") : edit, id = textOf(row, "id"), personal = target === null ? [] : PERSONAL, there = this.store(target)?.row(t, id);
    if (!there) return this.bringIn(target, t, without(row, ...personal), t === "tasks" && target !== null ? { list_id: target } : {});
    if (t === "tasks" && target !== null) {
      const own = this.main.row("own", id);
      if (!own) {
        this.#keepOwn(row);
      } else {
        const mine = merge(only(row, ...PERSONAL), { ...own, rev: revOf(own) }, false, false);
        if (!same(wire(mine), wire(own))) this.main.put("own", mine);
      }
    }
    const local: Row = { ...without(row, "moved", "list_id", "deleted", ...personal), ...("base" in row ? { base: row.base } : {}) };
    const merged: Row = { ...merge(local, { ...there, rev: revOf(there) }, false, false), ...("base" in there ? { base: there.base } : {}) };
    if (!same(wire(merged), wire(there))) this.store(target)!.put(t, merged);
  }

  /** When a repeating task is finished, by whomever, the star and the reminder go on with the next one. */
  follow(list: string): void {
    for (const row of this.store(list)?.allLive("tasks") ?? []) {
      const from = textOf(row, "from"), old = this.store(list)!.row("tasks", from), mine = this.main.live("own", from), id = textOf(row, "id"), at = mine ? intOf(mine, "reminder_at") : null;
      if (!old || !mine || this.main.row("own", id) || old.is_completed !== true || (mine.is_important !== true && !at)) continue;
      const [due, before] = [parseDay(row.due_date), parseDay(old.due_date)], days = due !== null && before !== null ? due - before : 0;
      this.write(null, "own", id, { my_day: null, is_important: mine.is_important === true, reminder_at: at ? at + days * 86_400_000 : null, deleted: false });
    }
  }

  // Sharing

  /** The list is a shared one from now on, or it has got another secret. */
  enter(list: string, secret: string, about: Row): void {
    const isNew = !this.main.row("spaces", list), known = this.shared.get(list);
    this.write(null, "spaces", list, { ...(isNew ? { created_at: this.time() } : {}), ...about, deleted: false, done: false, secret });
    if (known) known.renew(secret); // with a new link: what has not been sent yet goes with the new secret
    else this.#begin(list, secret);
  }

  #begin(list: string, secret: string): void {
    this.shared.set(list, new Shared(secret, new Rows(SHARED, this.changes)));
    this.#other();
  }

  /** There are other shared lists now. */
  #other(): void {
    for (const t of MOVABLE) this.changes[t]++;
    this.main.touched = true;
  }

  newSecret(list: string, secret: string, epoch: number): void {
    const mine = this.main.row("spaces", list);
    if (mine && mine.secret !== secret) this.write(null, "spaces", list, { secret, epoch });
    this.shared.get(list)?.renew(secret);
  }

  /** Other devices of the user may have joined, left or got a new secret. */
  openSpaces(): void {
    for (const row of this.main.all("spaces").sort((a, b) => (textOf(a, "id") < textOf(b, "id") ? -1 : 1))) {
      const id = textOf(row, "id"), s = this.shared.get(id), secret = textOf(row, "secret");
      if (isDeleted(row)) {
        if (!s) continue;
        for (const t of ["tasks", "steps"] as const) for (const i of s.store.dirty(t)) {
          const r = s.store.live(t, i);
          if (r && this.main.live(t, i)) this.#followRow(null, t, r); // sharing was stopped: the list is in the account again
        }
        this.shared.delete(id);
        this.#other();
      } else if (!s) {
        this.#begin(id, secret);
      } else if (s.secret !== secret) {
        s.renew(secret);
      }
    }
  }

  /** The list is not here any more. `done`: the server knows it. */
  forget(list: string, done: boolean): void {
    const s = this.shared.get(list);
    if (!s) return;
    for (const own of this.main.allLive("own")) if (s.store.row("tasks", textOf(own, "id"))) this.write(null, "own", textOf(own, "id"), { deleted: true });
    this.write(null, "spaces", list, { deleted: true, done });
    this.shared.delete(list);
    this.#other();
  }

  /** Whether the message of the server says that there is something to fetch: `rev` is the last change of the account, and
   * `spaces` has those of the shared lists, 0 for one that is not there any more. */
  isNews(message: { rev?: number; spaces?: Record<string, number> }): boolean {
    return (message.rev ?? 0) > this.main.revision || Object.entries(message.spaces ?? {}).some(([id, rev]) => this.shared.has(id) && (rev === 0 || rev > this.store(id)!.revision));
  }
}
