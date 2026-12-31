import type { TodoAccess } from "./import.ts";
import { needed } from "./files.ts";
import { type Keys, isNewer } from "./keys.ts";
import { ACCOUNT, type Json, type Row, SHARED, type Table, revOf, textOf } from "./rows.ts";
import type { Reply } from "./rowstore.ts";

/** - notAsterleo: something else answers at this address
 * - oldServer: the server has to be updated; oldApp is the other way round
 * - needsKey: the data of this account is encrypted with a key that is not on this device: it needs the recovery code
 * - damaged: a file is not what it was when it was added
 * - moved: the server is at another address now, and `detail` is what it says about that
 * - refused: the server let the user sign in with the provider but not into Asterleo, for the reason in `detail` */
export type Problem = "offline" | "notAsterleo" | "oldServer" | "oldApp" | "needsKey" | "wrongPassword" | "unauthorized" | "signInFailed" | "limitReached"
  | "tooManyAttempts" | "tooManyRequests" | "refused" | "damaged" | "moved" | "server";

export class ApiError extends Error {
  readonly problem: Problem;
  readonly detail: string;
  constructor(problem: Problem, detail = "") {
    super(problem);
    this.problem = problem;
    this.detail = detail;
  }
}

export interface SignIn { server: string; username: string; token: string }
export interface AuthOptions {
  providers: string[];
  terms: boolean;
  /** null if the server is not set up for the import from Microsoft To Do. */
  todo: TodoAccess | null;
  /** The address of the web version, for links to shared lists. Empty if there is none. */
  web: string;
}

/** Who asks: a device, or somebody who only has the link to a shared list and knows its word. */
export type Who = { token: string } | { word: string };

export function normalize(address: string): string {
  const s = address.trim().replace(/\/+$/, "");
  return !s || s.includes("://") ? s : `https://${s}`;
}

const text = (r: Row, field: string): string => textOf(r, field);

/** How long a sync waits for an answer. It usually comes at once, so a request that the network has swallowed must not hold up
 * the next one for long. A connection that is only slow gets twice the time after every failure. */
let factor = 1;
const patience = (size: number): number => (6000 + size / 16) * factor;
/** For reading an answer that has begun to come: a page has up to 4 MB. */
const READING = 300_000;

export class Api {
  readonly server: string;
  constructor(server: string) { this.server = normalize(server); }

  /** `patient`: a sync or a part of a file. Resolves to the status and the whole answer. */
  async #send(path: string, about: { method?: string; body?: string | Uint8Array<ArrayBuffer>; kind?: string }, who: Who | undefined, patient: boolean): Promise<[number, Uint8Array<ArrayBuffer>]> {
    if (!/^https?:\/\//.test(this.server)) throw new ApiError("notAsterleo");
    const { method, body, kind } = about, headers: Record<string, string> = who ? { Authorization: "word" in who ? `Link ${who.word}` : `Bearer ${who.token}` } : {}, stop = new AbortController();
    let silent = false, timer = setTimeout(() => { silent = true; stop.abort(); }, patient ? patience(body?.length ?? 0) : 30_000);
    try {
      const response = await fetch(`${this.server}/api/${path}`, {
        ...(body === undefined ? {} : { method: method ?? "POST", body }), headers: kind ? { ...headers, "Content-Type": kind } : headers,
        credentials: "omit", cache: "no-store", redirect: "error", referrerPolicy: "no-referrer", signal: stop.signal,
      });
      clearTimeout(timer);
      timer = setTimeout(() => stop.abort(), READING);
      const raw = new Uint8Array(await response.arrayBuffer());
      if (patient) factor = 1;
      return [response.status, raw];
    } catch {
      if (patient && silent) factor = Math.min(factor * 2, 8);
      throw new ApiError("offline");
    } finally {
      clearTimeout(timer);
    }
  }

  async call(path: string, body?: Json, who?: Who, sync = false): Promise<Row> {
    const [status, raw] = await this.#send(path, body === undefined ? {} : { body: JSON.stringify(body), kind: "application/json" }, who, sync);
    return this.#judge(path, status, raw);
  }

  /** Sends a sealed part of a file, or gets it. */
  async part(id: string, n: number, token: string, data?: Uint8Array<ArrayBuffer>): Promise<Uint8Array<ArrayBuffer>> {
    const path = `files/${id}/${n}`, [status, raw] = await this.#send(path, data ? { method: "PUT", body: data, kind: "application/octet-stream" } : {}, { token }, true);
    if (status !== 200) this.#judge(path, status, raw);
    return raw;
  }

  #judge(path: string, status: number, raw: Uint8Array): Row {
    let reply: unknown;
    try { reply = JSON.parse(new TextDecoder().decode(raw)); } catch { reply = null; }
    // A proxy answers instead of a server that is being restarted.
    if (typeof reply !== "object" || reply === null || Array.isArray(reply)) throw new ApiError(status >= 502 && status <= 504 ? "offline" : "notAsterleo");
    if (status === 200) return reply as Row;
    const moved = text(reply as Row, "moved");
    if (status === 410 && moved) throw new ApiError("moved", moved);
    const own: Record<number, Problem> = {
      401: path === "login" ? "wrongPassword" : path === "oauth/token" ? "signInFailed" : "unauthorized", 409: path.startsWith("files") ? "server" : "needsKey", 426: "oldApp", 413: "limitReached",
      429: path === "login" ? "tooManyAttempts" : "tooManyRequests",
    };
    throw new ApiError(own[status] ?? "server", `${status}`);
  }

  async authOptions(): Promise<AuthOptions> {
    const r = await this.call("auth"), todo = r.todo as Row | null;
    if (!Array.isArray(r.providers)) throw new ApiError("notAsterleo");
    return { providers: r.providers.filter((p) => typeof p === "string"), terms: r.terms === true, todo: todo ? { client: text(todo, "client"), tenant: text(todo, "tenant") } : null, web: text(r, "web") };
  }

  async #signIn(path: string, body: Json): Promise<SignIn> {
    const r = await this.call(path, body), token = text(r, "token"), username = text(r, "username");
    if (!token || !username) throw new ApiError("notAsterleo");
    return { server: this.server, username, token };
  }

  login(username: string, password: string, device: string): Promise<SignIn> { return this.#signIn("login", { username, password, device_name: device }); }
  /** Finishes a sign-in with a provider with the one-time code. */
  exchange(code: string, verifier: string, device: string): Promise<SignIn> { return this.#signIn("oauth/token", { code, verifier, device_name: device }); }
  async signOut(token: string, everywhere: boolean): Promise<void> { await this.call(everywhere ? "logout/all" : "logout", {}, { token }); }
  async deleteAccount(token: string): Promise<void> { await this.call("account/delete", {}, { token }); }

  /** Address that opens the sign-in page of `provider`. */
  startUrl(provider: string, redirect: string, state: string, challenge: string, language: string): string {
    return `${this.server}/api/oauth/start/${provider}?${new URLSearchParams({ redirect, state, challenge, lang: language })}`;
  }

  /** Tells the server which key this device has made, if it is the first one of the account, and returns the mark of the key
   * in use. With `replaces` the user starts over because that key is lost: the server deletes all rows. */
  async key(token: string, check: string | null = null, replaces: string | null = null): Promise<string | null> {
    const r = await this.call("key", { check, replaces }, { token }, true).catch((e) => {
      throw e instanceof ApiError && e.detail === "404" ? new ApiError("oldServer") : e;
    });
    return typeof r.check === "string" ? r.check : null;
  }

  /** The rows of the account, or with `list` those of a shared list */
  async sync(list: string | null, keys: Keys, cursor: string, changes: [Table, Row][], who: Who, check: boolean, tell = false): Promise<Reply> {
    await keys.learn(changes.map(([t, row]) => [t, textOf(row, "id")]));
    const own = new Map(changes.map(([t, row]) => [keys.name(t, textOf(row, "id")), `${t}/${textOf(row, "id")}`]));
    const items = await Promise.all(changes.map(async ([t, row]) => {
      const files = t === "tasks" ? needed(row) : [];
      return { id: keys.name(t, textOf(row, "id")), rev: Math.max(0, revOf(row)), data: await keys.seal(t, row), ...(files.length ? { files } : {}) };
    }));
    const r = await this.call(list === null ? "sync" : `spaces/${list}/sync`, { protocol: 3, key: keys.check, cursor, items, check, ...(tell ? { tell } : {}) }, who, true);
    if (typeof r.cursor !== "string") throw new ApiError("notAsterleo");
    const part = (name: string): [string, Json][] => Object.entries((r[name] ?? {}) as Row).flatMap(([k, v]) => (own.has(k) ? [[own.get(k)!, v]] : []));
    const number = (x: Json | undefined): number => (typeof x === "number" ? Math.trunc(x) : 0);
    const reply: Reply = {
      cursor: r.cursor, more: r.more === true, reset: r.reset === true, now: number(r.now), copy: number(r.copy), items: [], damaged: new Map(), newer: new Map(),
      accepted: new Map(part("accepted").map(([row, rev]) => [row, number(rev)])), rejected: new Set(part("rejected").map(([row]) => row)), digest: typeof r.digest === "string" ? r.digest : null,
    };
    const got = (Array.isArray(r.items) ? r.items : []) as Row[], opened = await Promise.all(got.map((x) => keys.open(text(x, "id"), text(x, "data"))));
    opened.forEach((found, i) => {
      const rev = number(got[i].rev);
      // Rows of other tables have no business there.
      if (found && (list === null ? ACCOUNT : SHARED).includes(found[0])) reply.items.push([found[0], { ...found[1], rev }]);
      else (isNewer(text(got[i], "data")) ? reply.newer : reply.damaged).set(text(got[i], "id"), rev);
    });
    return reply;
  }
}
