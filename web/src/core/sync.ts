import { Api, ApiError, type SignIn } from "./api.ts";
import type { Database, Reply } from "./database.ts";
import { random } from "./hash.ts";
import { Keys, readCode, recoveryCode } from "./keys.ts";
import { textOf } from "./rows.ts";
import type { Safe, Store } from "./store.ts";

/** False until the user has written down the recovery code that this device has made. */
export const CODE_SAVED = "code_saved";

export class Syncer {
  readonly store: Store;
  readonly safe: Safe;
  #known: Keys | null = null;
  /** Everything that makes, checks or replaces the key goes one after the other: of two keys made at once, one would be lost. */
  readonly #gate: <T>(body: () => Promise<T>) => Promise<T>;

  constructor(store: Store, safe: Safe, gate = oneByOne()) {
    this.store = store;
    this.safe = safe;
    this.#gate = gate;
  }

  keys(db: Database = this.store.db): Keys | null {
    const kept = db.hasAccount ? this.safe.keys(db.account) : null;
    if (!kept) return null;
    return this.#known?.check === kept.check ? this.#known : (this.#known = new Keys(kept)); // it remembers names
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
  }

  /** Sends local changes and takes in those from other devices. Resolves when both sides have the same data. It may be broken
   * off at any point and started again. With `check` the checksums are compared as well, and if they differ, all rows are
   * compared one by one. */
  async sync(check = false): Promise<void> {
    let reading = false; // from the beginning: first find out what the server has, then send only what it lacks
    let checked = !check, refusals = 0;
    for (;;) {
      const { store, safe } = this, token = safe.token, db = store.db;
      if (!token || !db.hasAccount) return;
      const api = new Api(db.server), { account, session, cursor } = db;
      const keys = await this.#gate(async () => this.keys(db) ?? (await this.#makeKey(api, token, account)));
      if (store.db.session !== session || store.db.cursor !== cursor) continue;
      reading ||= cursor === "";
      const sent = reading ? [] : store.db.outgoing(), asked = store.db.time();
      let reply: Reply;
      try {
        reply = await api.sync(keys, cursor, sent, token, !checked && !sent.length);
      } catch (e) {
        const problem = e instanceof ApiError ? e.problem : null;
        if (problem === "unauthorized" && safe.token === token) safe.setToken(null);
        if (problem !== "needsKey") throw e;
        await this.#checkKey(api, token, account, keys);
        if (++refusals > 3) throw e; // it says one thing and then another
        continue;
      }
      if (reply.more && reply.cursor === cursor) throw new ApiError("notAsterleo"); // this would never end
      const rows = reply.digest || reply.damaged.size ? store.db.names() : [];
      await keys.learn([...rows, ...reply.items.map(([t, r]) => [t, textOf(r, "id")] as const)]);
      const done = store.edit((db): "over" | "again" | "check" | "ready" => {
        if (db.session !== session || safe.keys(account)?.check !== keys.check) return "over"; // signed out in the meantime
        // Another window has synced while this request was on its way. Its answer is newer, so ask again.
        if (db.cursor !== cursor) return "again";
        db.mergeAll(reply, sent, keys);
        db.setClock(reply.now, asked);
        reading = reply.more && (reading || reply.reset);
        // An edit in the meantime changes the sum, so only quiet moments count.
        if (reply.more || db.cursor === "" || db.isWaiting) return "again";
        db.settle();
        return db.isWaiting ? "again" : reply.digest ? "check" : "ready";
      });
      if (done === "over") return;
      if (done === "check") {
        checked = true;
        // A row may have been added since the names were made.
        await keys.learn(store.db.names());
        store.edit((db) => {
          if (db.session !== session || db.cursor !== reply.cursor || db.isWaiting) return;
          db.forgetDeletions(keys);
          if (reply.digest !== db.digest(keys)) db.startOver();
        });
      }
      if (done !== "again" && checked && store.db.cursor !== "") return;
    }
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
        db.startOver();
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
      this.store.edit((db) => db.startOver());
      if ((await api.key(token, keys.check, old)) !== keys.check) throw new ApiError("needsKey");
    });
  }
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
