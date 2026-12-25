import { Database } from "./database.ts";
import { randomId } from "./hash.ts";
import type { KeptKeys } from "./keys.ts";

/** Where the data file lies. Several windows of the browser may use it at the same time. */
export interface Shelf {
  /** Runs one body after another, in all windows. */
  lock<T>(body: () => Promise<T>): Promise<T>;
  /** `stamp` grows with every version. */
  read(): Promise<{ stamp: number; text: string } | null>;
  write(stamp: number, text: string): Promise<void>;
}

/** Where the token of this device and the keys of the accounts are kept. */
export interface Safe {
  token: string | null;
  setToken(token: string | null): void;
  /** They outlive a sign-out: the user does not have to enter the code again in the same browser. */
  keys(account: string): KeptKeys | null;
  setKeys(account: string, keys: KeptKeys | null): void;
  /** The recovery code of a key that was made here, until the user has written it down. */
  code(account: string): string | null;
  setCode(account: string, code: string | null): void;
}

interface Edit { body: (db: Database) => unknown; ids: string[] }

/** The data in this window. An edit is visible at once and saved a moment later. If another window has saved something in the
 * meantime, the edit is made again on its version, so nothing gets lost. */
export class Store {
  db = new Database();
  /** Something has changed, here or in another window. */
  changed: () => void = () => {};
  /** Something has been saved here: the other windows want to know. */
  saved: () => void = () => {};
  /** The browser has no room for the data. */
  full: (error: unknown) => void = () => {};
  readonly #shelf: Shelf;
  readonly #time: () => number;
  #stamp = 0;
  #edits: Edit[] = [];
  #saving: Promise<void> | null = null;

  private constructor(shelf: Shelf, time: () => number) {
    this.#shelf = shelf;
    this.#time = time;
    this.db.time = time;
  }

  static async open(shelf: Shelf, time: () => number = Date.now): Promise<Store> {
    const store = new Store(shelf, time);
    await store.refresh();
    return store;
  }

  #apply<T>(db: Database, body: (db: Database) => T, ids: string[]): T {
    let next = 0;
    db.newId = () => (ids[next] ??= randomId(), ids[next++]);
    return body(db);
  }

  edit<T>(body: (db: Database) => T): T {
    const ids: string[] = [];
    this.db.touched = false;
    const result = this.#apply(this.db, body, ids);
    if (this.db.touched) {
      this.#edits.push({ body, ids });
      void this.save();
      this.changed();
    }
    return result;
  }

  /** Resolves when everything up to now has been saved. */
  async save(): Promise<void> {
    while (this.#edits.length) await (this.#saving ??= this.#write().finally(() => (this.#saving = null)));
  }

  async #write(): Promise<void> {
    await this.#shelf.lock(async () => {
      await this.#catchUp();
      const count = this.#edits.length;
      try {
        await this.#shelf.write(this.#stamp + 1, this.db.text());
        this.#stamp++;
        // Edits that were made while it was being saved wait for the next turn.
        this.#edits.splice(0, count);
      } catch (e) {
        this.#edits = [];
        this.full(e);
      }
    });
    this.saved();
  }

  /** Takes over what another window has saved, with the edits from here that it does not know. */
  async #catchUp(): Promise<boolean> {
    const found = await this.#shelf.read();
    if (!found || found.stamp === this.#stamp) return false;
    this.db = Database.parse(found.text);
    this.db.time = this.#time;
    this.#stamp = found.stamp;
    for (const e of this.#edits) this.#apply(this.db, e.body, e.ids);
    return true;
  }

  async refresh(): Promise<void> {
    if (this.#edits.length) return this.save();
    if (await this.#shelf.lock(() => this.#catchUp())) this.changed();
  }
}
