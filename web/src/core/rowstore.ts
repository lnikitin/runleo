/** The rows that are encrypted with one key, and what a device has to know about them for the sync. */

import type { Moment } from "./day.ts";
import { hex, sha256 } from "./hash.ts";
import type { Keys } from "./keys.ts";
import { type Row, type Table, TABLES, edited, isDeleted, merge, noteBase, revOf, same, textOf, updated, version, wire } from "./rows.ts";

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
  /** The same for rows that only a newer app can read. */
  newer: Map<string, number>;
  digest: string | null;
}

const KEEP_DELETED = 60 * 24 * 3_600_000;
export const each = <T>(make: () => T): Record<Table, T> => Object.fromEntries(TABLES.map((t) => [t, make()])) as Record<Table, T>;

/** The rows of the account or those of a shared list */
export class Rows {
  readonly tables: readonly Table[];
  /** Goes up with every change of a table; all stores of a database count together. */
  readonly changes: Record<Table, number>;
  #rows = each(() => new Map<string, Row>());
  #dirty = each(() => new Set<string>());
  /** How far this device has read the changes on the server. */
  cursor = "";
  /** It reads from the beginning: first it finds out what the server has, then it sends only what the server lacks. */
  reading = true;
  /** Rows that the server does not accept, with the time of their last edit. They are tried again after the next edit or
   * start. */
  #refused = new Map<string, number>();
  /** Rows on the server that are not kept here, by their names there: forgotten deletions and what cannot be read. */
  #others = new Map<string, number>();
  /** Names of rows that a newer app has written, and which of the rows here they are, by "table/id". Nothing is sent over them:
   * what is here is older, and nobody knows what would be lost. */
  #newer = new Map<string, string | null>();
  /** There is something to save. */
  touched = false;

  constructor(tables: readonly Table[], changes: Record<Table, number>) {
    this.tables = tables;
    this.changes = changes;
  }

  get pending(): number { return this.tables.reduce((n, t) => n + this.#dirty[t].size, 0); }
  get revision(): number { return parseInt(this.cursor) || 0; }
  /** Another device has a newer app. */
  get isBehind(): boolean { return this.#newer.size > 0; }
  /** Everything has been read at least once. */
  get isReady(): boolean { return this.cursor !== "" && !this.reading; }
  row(t: Table, id: string): Row | undefined { return this.#rows[t].get(id); }
  live(t: Table, id: string): Row | undefined {
    const row = this.row(t, id);
    return row && !isDeleted(row) ? row : undefined;
  }
  all(t: Table): Row[] { return [...this.#rows[t].values()]; }
  allLive(t: Table): Row[] { return this.all(t).filter((r) => !isDeleted(r)); }
  isDirty(t: Table, id: string): boolean { return this.#dirty[t].has(id); }
  dirty(t: Table): string[] { return [...this.#dirty[t]]; }

  /** As it is, without sending it */
  keep(t: Table, id: string, row: Row): void {
    this.#rows[t].set(id, row);
    this.changes[t]++;
    this.touched = true;
  }

  /** As it is, to be sent */
  put(t: Table, row: Row): void {
    this.keep(t, textOf(row, "id"), row);
    this.#dirty[t].add(textOf(row, "id"));
  }

  /** `now` by the clock of the server */
  write(t: Table, id: string, fields: Row, now: Moment): void {
    const old = this.row(t, id) ?? {};
    // A new edit is always later than the previous one, even if the device clock is behind.
    this.put(t, edited(old, id, fields, Math.max(now, updated(old) + 1)));
  }

  // File

  static parse(o: Record<string, any>, tables: readonly Table[], changes: Record<Table, number>): Rows {
    const s = new Rows(tables, changes);
    for (const t of tables) {
      for (const row of o.rows[t] ?? []) s.#rows[t].set(row.id, row);
      s.#dirty[t] = new Set(o.dirty[t] ?? []);
    }
    s.#others = new Map(Object.entries(o.others));
    s.#newer = new Map(Object.entries(o.newer ?? {}));
    s.cursor = o.cursor;
    s.reading = o.reading ?? s.cursor === "";
    return s;
  }

  saved(): object {
    return {
      rows: Object.fromEntries(this.tables.map((t) => [t, this.all(t)])), dirty: Object.fromEntries(this.tables.map((t) => [t, this.dirty(t)])), others: Object.fromEntries(this.#others), newer: Object.fromEntries(this.#newer), cursor: this.cursor, reading: this.reading,
    };
  }

  // Sync

  /** `held` are rows that have to wait. */
  #waiting(held: (t: Table, id: string) => boolean): [Table, Row][] {
    const out: [Table, Row][] = [], newer = new Set(this.#newer.values());
    for (const t of this.tables) for (const id of this.#dirty[t]) {
      const row = this.row(t, id);
      if (row && !newer.has(`${t}/${id}`) && this.#refused.get(`${t}/${id}`) !== updated(row) && !held(t, id)) out.push([t, row]);
    }
    return out;
  }

  /** Whether there is something to send or to read. */
  isWaiting(held: (t: Table, id: string) => boolean): boolean { return this.cursor === "" || this.#waiting(held).length > 0; }

  /** Rows to send. A list goes after its tasks: otherwise the other devices would think that they are to be kept. */
  outgoing(held: (t: Table, id: string) => boolean, limit = 300, size = 1_000_000): [Table, Row][] {
    if (this.reading || this.cursor === "") return [];
    const goes = ([t, row]: [Table, Row]): number => Number(t === "lists" && isDeleted(row));
    const out: [Table, Row][] = [];
    for (const x of this.#waiting(held).sort((a, b) => goes(a) - goes(b)).slice(0, limit)) {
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
        this.keep(t, id, { ...wire(row), rev });
      } else if ("note" in row && version(row) !== version(before)) {
        this.keep(t, id, { ...rest, base: noteBase(before), rev }); // The note that has just been accepted is what the next edit started from.
      } else {
        this.keep(t, id, { ...rest, rev });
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
          this.keep(t, id, merged);
          continue;
        }
      }
      this.#dirty[t].delete(id);
      this.keep(t, id, remote);
    }
    this.cursor = reply.cursor;
    this.reading = reply.more && (this.reading || reply.reset);
  }

  /** Every row here as "table" and "id". */
  names(): [Table, string][] {
    return this.tables.flatMap((t) => Array.from(this.#rows[t].keys(), (id): [Table, string] => [t, id]));
  }

  /** Takes notice of the names in the answer that say nothing about the row. If a damaged row is here, it is sent again. The
   * names of all rows have to be known if there are damaged or newer ones. */
  mergeAll(reply: Reply, sent: [Table, Row][], keys: Keys): void {
    this.merge(reply, sent);
    if (this.#others.size) for (const name of [...reply.items.map(([t, row]) => keys.name(t, textOf(row, "id"))), ...reply.damaged.keys()]) {
      this.#others.delete(name);
      this.#newer.delete(name);
    }
    if (!reply.damaged.size && !reply.newer.size) return;
    const here = new Map(this.names().map((x) => [keys.name(...x), x]));
    for (const [name, rev] of reply.newer) {
      this.#others.set(name, rev);
      this.#newer.set(name, here.get(name)?.join("/") ?? null);
    }
    for (const [name, rev] of reply.damaged) {
      const found = here.get(name);
      if (found) {
        this.keep(...found, { ...this.row(...found)!, rev });
        this.#dirty[found[0]].add(found[1]);
      } else {
        this.#others.set(name, rev);
      }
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
    for (const t of this.tables) this.#rows[t].forEach((r, id) => revOf(r) > 0 && !this.#newer.has(keys.name(t, id)) && add(keys.name(t, id), revOf(r)));
    const out = new DataView(new ArrayBuffer(8));
    out.setUint32(0, high);
    out.setUint32(4, low);
    return hex(new Uint8Array(out.buffer));
  }

  /** Compares every row with the server anew. */
  startOver(): void {
    for (const t of this.tables) {
      for (const [id, row] of [...this.#rows[t]]) {
        this.#dirty[t].add(id);
        this.keep(t, id, { ...row, rev: revOf(row) === 0 ? 0 : -1 });
      }
    }
    this.#others.clear();
    this.#newer.clear();
    [this.cursor, this.reading, this.touched] = ["", true, true];
  }

  /** Old deletions do not have to take up space on every device. */
  forgetDeletions(keys: Keys, now: Moment): void {
    const oldest = now - KEEP_DELETED, newer = new Set(this.#newer.values());
    for (const t of this.tables) {
      for (const [id, r] of [...this.#rows[t]]) {
        if (!isDeleted(r) || updated(r) >= oldest || this.#dirty[t].has(id) || newer.has(`${t}/${id}`)) continue;
        this.#rows[t].delete(id);
        this.#others.set(keys.name(t, id), revOf(r));
        this.touched = true;
      }
    }
  }
}
