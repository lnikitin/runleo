import { type Activity, type Known, activity, isWorthTelling, known, setTold } from "./activity.ts";
import { Api, ApiError, type SignIn } from "./api.ts";
import type { Database } from "./database.ts";
import { type Chest, Files } from "./files.ts";
import { random, unhex } from "./hash.ts";
import { Keys, readCode, recoveryCode } from "./keys.ts";
import { type Table, textOf } from "./rows.ts";
import type { Reply } from "./rowstore.ts";
import { Sharing } from "./sharing.ts";
import type { Safe, Store } from "./store.ts";

/** False until the user has written down the recovery code that this device has made. */
export const CODE_SAVED = "code_saved";

export class Syncer {
  readonly store: Store;
  readonly safe: Safe;
  readonly sharing = new Sharing(this);
  readonly files: Files;
  /** Is told what the other members have done in the shared lists. */
  heard: ((all: Activity[]) => void) | null = null;
  #before: Known | null = null;
  #known: Keys | null = null;
  /** Those of shared lists, by their secrets */
  readonly #ofLists = new Map<string, Promise<Keys>>();
  /** Everything that makes, checks or replaces the key goes one after the other: of two keys made at once, one would be lost. */
  readonly #gate: <T>(body: () => Promise<T>) => Promise<T>;

  constructor(store: Store, safe: Safe, gate = oneByOne(), chest: Chest = inMemory()) {
    this.files = new Files(this, chest);
    this.store = store;
    this.safe = safe;
    this.#gate = gate;
  }

  keys(db: Database = this.store.db): Keys | null {
    const kept = db.hasAccount ? this.safe.keys(db.account) : null;
    if (!kept) return null;
    return this.#known?.check === kept.check ? this.#known : (this.#known = new Keys(kept)); // it remembers names
  }

  api(server = this.store.db.server): Api { return new Api(server); }

  /** The keys of a shared list, from its secret in hex */
  keysOf(secret: string): Promise<Keys> {
    return this.#ofLists.get(secret) ?? this.#ofLists.set(secret, Keys.fromSecret(unhex(secret))).get(secret)!;
  }

  signIn(s: SignIn): void {
    this.safe.setToken(s.token);
    this.store.edit((db) => db.signedIn(s.server, s.username));
  }

  /** `forgetKey`: the account is deleted */
  signOut(forgetKey: boolean): void {
    const account = this.store.db.account;
    this.safe.setToken(null);
    if (forgetKey) {
      this.safe.setKeys(account, null);
      this.safe.setCode(account, null);
    }
    this.store.edit((db) => db.signOut());
    void this.files.tidy();
  }

  /** Sends local changes and takes in those from other devices. Resolves when both sides have the same data. It may be broken
   * off at any point and started again. With `check` the checksums are compared as well, and if they differ, all rows are
   * compared one by one.
   *
   * First the rows of the account, because they tell which shared lists there are, and then those of each shared list. A list
   * that makes trouble does not keep the others from going on. */
  async sync(check = false): Promise<void> {
    if (this.heard) this.#before ??= known(this.store.db);
    try { await this.#syncAll(check); } finally {
      if (this.heard && this.#before) {
        const news = activity(this.store.db, this.#before); // every change is told once
        this.#before = known(this.store.db);
        if (news.length) this.heard(news);
      }
    }
  }

  async #syncAll(check: boolean): Promise<void> {
    for (let again = true; again; check = false) {
      if (!(await this.exchange(null, check))) return;
      this.store.edit((db) => db.openSpaces());
      await this.sharing.passOnLeaving();
      const synced: string[] = [];
      let trouble: unknown = null;
      for (const list of this.store.db.sharedIds) try {
        if (await this.sharing.sync(list, check)) synced.push(list);
      } catch (e) {
        if (!(e instanceof ApiError) || ["offline", "unauthorized", "moved"].includes(e.problem)) throw e;
        trouble = e;
      }
      again = this.store.edit((db) => {
        for (const list of synced) db.follow(list);
        db.joinLate();
        return db.isWaiting(null) || synced.some((list) => db.isWaiting(list));
      });
      if (!again && trouble) throw trouble;
    }
  }

  /** The same for the rows of the account, or those of the shared list `place`. False if they are not here any more. */
  async exchange(place: string | null, check: boolean): Promise<boolean> {
    let checked = !check, refusals = 0;
    for (;;) {
      const { store, safe } = this, token = safe.token, db = store.db, rows = db.store(place);
      if (!token || !db.hasAccount || !rows) return false;
      const api = this.api(), { account, session } = db, { cursor } = rows, secret = place === null ? null : db.shared.get(place)!.secret;
      const keys = secret === null ? await this.#gate(async () => this.keys(db) ?? (await this.#makeKey(api, token, account))) : await this.keysOf(secret);
      const same = (db: Database): boolean => db.session === session && db.store(place)?.cursor === cursor && (secret === null || db.shared.get(place!)?.secret === secret);
      if (!same(store.db)) continue;
      const sent = store.db.outgoing(place), asked = store.db.time(), { clock } = store.db;
      const tell = place !== null && isWorthTelling(store.db, place, sent);
      let reply: Reply;
      try {
        reply = await api.sync(place, keys, cursor, sent, { token }, !checked && !sent.length, tell);
      } catch (e) {
        const problem = e instanceof ApiError ? e.problem : null;
        if (problem === "unauthorized" && safe.token === token) safe.setToken(null);
        if (problem !== "needsKey" || place !== null) throw e;
        await this.#checkKey(api, token, account, keys);
        if (++refusals > 3) throw e; // it says one thing and then another
        continue;
      }
      if (reply.more && reply.cursor === cursor) throw new ApiError("notAsterleo"); // this would never end
      const names = (): [Table, string][] => store.db.store(place)?.names() ?? [];
      await keys.learn([...(reply.digest || reply.damaged.size || reply.newer.size ? names() : []), ...reply.items.map(([t, r]) => [t, textOf(r, "id")] as const)]);
      const done = store.edit((db): "over" | "again" | "check" | "ready" => {
        if (db.session !== session || (secret === null && safe.keys(account)?.check !== keys.check)) return "over"; // signed out in the meantime
        // Another window has synced while this request was on its way. Its answer is newer, so ask again.
        if (!same(db)) return "again";
        db.merge(place, reply, sent, keys);
        db.setClock(reply.now, asked);
        if (tell && sent.every(([t, row]) => reply.accepted.has(`${t}/${textOf(row, "id")}`))) setTold(db, place, asked + clock);
        // An edit in the meantime changes the sum, so only quiet moments count.
        if (reply.more || db.isWaiting(place)) return "again";
        if (place === null) db.settle();
        return db.isWaiting(place) ? "again" : reply.digest ? "check" : "ready";
      });
      if (done === "over") return false;
      if (done === "check") {
        checked = true;
        // A row may have been added since the names were made.
        await keys.learn(names());
        store.edit((db) => {
          const rows = db.store(place);
          if (db.session !== session || !rows || rows.cursor !== reply.cursor || db.isWaiting(place)) return;
          rows.forgetDeletions(keys, db.time());
          if (reply.digest !== rows.digest(keys)) rows.startOver();
        });
      }
      if (done !== "again" && checked && store.db.store(place)?.cursor !== "") return true;
    }
  }

  /** The account is at another address from now on, because this version of the program was made for that one. The key stays the same,
   * and so does everything that is here: if the new server lacks something, the next sync brings it there. */
  moveTo(server: string): Promise<void> {
    return this.#gate(async () => {
      const before = this.store.db.account, keys = this.safe.keys(before), code = this.safe.code(before);
      if (!this.store.db.hasAccount || this.store.db.server === server) return;
      const after = `${this.store.db.username} ${server}`;
      if (keys) this.safe.setKeys(after, keys);
      if (code) this.safe.setCode(after, code);
      this.store.edit((db) => db.moved(server));
    });
  }

  /** The server does not accept the key. Resolves if it is right after all. */
  #checkKey(api: Api, token: string, account: string, keys: Keys): Promise<void> {
    return this.#gate(async () => {
      const known = await api.key(token);
      if (known === keys.check) return;
      // The server was restored from a copy that is older than the key: the key stays.
      if (known === null && (await api.key(token, keys.check)) === keys.check) return;
      // It may have been replaced here while the request was on its way.
      if (this.safe.keys(account)?.check !== keys.check) return;
      this.safe.setKeys(account, null);
      throw new ApiError("needsKey");
    });
  }

  /** The first device of an account makes the key, any other one needs the recovery code. */
  async #makeKey(api: Api, token: string, account: string): Promise<Keys> {
    if ((await api.key(token)) !== null) throw new ApiError("needsKey");
    const keys = await this.#newKeys(account); // before the request: its answer may get lost
    if ((await api.key(token, keys.check)) === keys.check) return keys;
    this.safe.setKeys(account, null);
    this.safe.setCode(account, null);
    this.store.edit((db) => db.set(CODE_SAVED, null));
    throw new ApiError("needsKey");
  }

  /** The browser cannot give the secret out again, so its code stays here until the user has written it down. */
  async #newKeys(account: string): Promise<Keys> {
    const secret = random(16), keys = await Keys.fromSecret(secret);
    this.safe.setCode(account, recoveryCode(secret));
    this.safe.setKeys(account, keys.kept);
    this.store.edit((db) => db.set(CODE_SAVED, false));
    return keys;
  }

  /** The code of the key that was made here. null after the user has written it down. */
  get code(): string | null { return this.store.db.hasAccount ? this.safe.code(this.store.db.account) : null; }

  codeSaved(): void {
    this.safe.setCode(this.store.db.account, null);
    this.store.edit((db) => db.set(CODE_SAVED, true));
  }

  /** The user has entered the recovery code. Resolves to false if there is a mistake in it, and to null if it is the code of
   * another account. */
  async unlock(code: string): Promise<boolean | null> {
    const secret = readCode(code);
    if (!secret) return false;
    const keys = await Keys.fromSecret(secret);
    return this.#gate(async () => {
      const { token } = this.safe, db = this.store.db;
      if (!token) throw new ApiError("unauthorized");
      const api = new Api(db.server), known = (await api.key(token)) ?? (await api.key(token, keys.check));
      if (known !== keys.check) return null;
      this.safe.setKeys(db.account, keys.kept);
      this.store.edit((db) => {
        db.main.startOver();
        db.set(CODE_SAVED, true);
      });
      return true;
    });
  }

  /** The code is lost and with it everything on the server. What is on this device stays. */
  replaceKey(): Promise<void> {
    return this.#gate(async () => {
      const { token } = this.safe, db = this.store.db;
      if (!token) throw new ApiError("unauthorized");
      const api = new Api(db.server), old = await api.key(token), keys = await this.#newKeys(db.account);
      this.store.edit((db) => db.main.startOver());
      if ((await api.key(token, keys.check, old)) !== keys.check) throw new ApiError("needsKey");
    });
  }
}

/** For the tests, and for a program without files */
export function inMemory(): Chest {
  const all = new Map<string, Map<number, Uint8Array<ArrayBuffer>>>();
  return {
    put: async (id, n, part) => void (all.get(id) ?? all.set(id, new Map()).get(id)!).set(n, part), get: async (id, n) => all.get(id)?.get(n) ?? null,
    drop: async (id) => void all.delete(id), ids: async () => [...all.keys()],
  };
}

/** Runs bodies one after another. */
export function oneByOne(): <T>(body: () => Promise<T>) => Promise<T> {
  let last: Promise<unknown> = Promise.resolve();
  return (body) => {
    const next = last.then(body, body);
    last = next.catch(() => {});
    return next;
  };
}
