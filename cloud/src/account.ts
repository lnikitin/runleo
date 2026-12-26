import { DurableObject } from "cloudflare:workers";
import { randomBytes, scryptSync, timingSafeEqual } from "node:crypto";
import type { Env } from "./index";
import { Refusal, checkSize, json, random, readToken, sha256, text, tokenOf } from "./tools";

const MAX_DATA = 700_000; // one row; a note of 100 000 characters fits in any language
const PAGE = 1000, PAGE_BYTES = 4_000_000;
const MAX_BODY = 8 * 1024 * 1024, LARGE = 64 * 1024, MAX_LARGE = 3; // large requests at the same moment
const MAX_DEVICES = 100;
const MAX_HEADS = 50_000; // a device that has missed more changes than this reads everything again
const DEVICE_TTL = 180 * 24 * 3600_000;
const DAY = 24 * 3600_000;
const MAX_OPEN = 100;

type Item = { id: string; rev: number; data: string };
type State = {
  username: string; email: string | null; password: string | null; disabled: number; key_check: string | null;
  rev: number; copy: number | null; count: number; size: number; digest: string; cleaned_at: number;
  /** Rows written on this day, counted from 1970 */
  day: number; written: number;
};

/**
 * One user: the encrypted rows, the devices and their open connections. The rules of the sync are described in
 * rust/server/src/sync.rs, and both servers pass the same tests.
 *
 * Cloudflare charges for written rows, so everything that changes with every request is in the single row `account`.
 */
export class Account extends DurableObject<Env> {
  private readonly sql: SqlStorage;
  private exists: boolean;
  private window = { minute: 0, requests: 0 };
  private large = 0;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.exists = this.one("SELECT 1 FROM sqlite_master WHERE name = 'account'") !== null;
    // Answered without waking this object up.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  private one<T = Record<string, SqlStorageValue>>(query: string, ...values: SqlStorageValue[]): T | null {
    for (const row of this.sql.exec(query, ...values)) return row as T;
    return null;
  }

  private state(): State {
    return this.one<State>("SELECT * FROM account")!;
  }

  // ---------- Account ----------

  /** Creates the account if it is not there yet. [names] lead to it and are given back when it is deleted. */
  ensure(username: string, email: string | null, names: string[], apple?: { client: string; token: string }): { username: string; disabled: boolean; created: boolean } {
    const created = !this.exists;
    return this.ctx.storage.transactionSync(() => {
      if (created) {
        this.sql.exec(`
          CREATE TABLE account (username TEXT NOT NULL, email TEXT, password TEXT, disabled INTEGER NOT NULL DEFAULT 0, key_check TEXT,
            rev INTEGER NOT NULL DEFAULT 0, copy INTEGER, count INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0,
            digest TEXT NOT NULL DEFAULT '0', cleaned_at INTEGER NOT NULL DEFAULT 0, day INTEGER NOT NULL DEFAULT 0, written INTEGER NOT NULL DEFAULT 0);
          CREATE TABLE names (name TEXT PRIMARY KEY) WITHOUT ROWID;
          CREATE TABLE apple (token TEXT PRIMARY KEY, client TEXT NOT NULL) WITHOUT ROWID;
          CREATE TABLE tokens (hash TEXT PRIMARY KEY, device TEXT NOT NULL, created_at INTEGER NOT NULL, used_at INTEGER NOT NULL) WITHOUT ROWID;
          CREATE TABLE items (id TEXT PRIMARY KEY, rev INTEGER NOT NULL, data TEXT NOT NULL) WITHOUT ROWID;
          CREATE INDEX items_rev ON items(rev);
          CREATE TABLE heads (rev INTEGER PRIMARY KEY, tag TEXT NOT NULL, at INTEGER NOT NULL);
        `);
        this.sql.exec("INSERT INTO account (username, email, cleaned_at) VALUES (?, ?, ?)", username, email, Date.now());
        this.exists = true;
      }
      for (const n of names) this.sql.exec("INSERT OR IGNORE INTO names VALUES (?)", n);
      if (apple) this.sql.exec("INSERT OR REPLACE INTO apple VALUES (?, ?)", apple.token, apple.client);
      const s = this.state();
      return { username: s.username, disabled: !!s.disabled, created };
    });
  }

  setPassword(password: string): void {
    const salt = randomBytes(16);
    this.sql.exec("UPDATE account SET password = ?", `${salt.toString("base64")}$${scryptSync(password, salt, 32).toString("base64")}`);
  }

  /** Returns a token for the device, or null if the password is wrong. */
  login(password: string, device: string): { token: string; username: string } | null {
    const s = this.exists ? this.state() : null;
    if (!s?.password || s.disabled) return null;
    const [salt, hash] = s.password.split("$").map((x) => Buffer.from(x, "base64"));
    return timingSafeEqual(scryptSync(password, salt, 32), hash) ? this.issueToken(device) : null;
  }

  issueToken(device: string): { token: string; username: string } | null {
    const s = this.exists ? this.state() : null;
    if (!s || s.disabled) return null;
    const secret = random(32), now = Date.now();
    this.sql.exec("INSERT INTO tokens VALUES (?, ?, ?, ?)", sha256(secret).toString("hex"), device.slice(0, 100), now, now);
    // The devices that have been silent for longest are signed out.
    this.sql.exec("DELETE FROM tokens WHERE hash IN (SELECT hash FROM tokens ORDER BY used_at DESC, created_at DESC LIMIT -1 OFFSET ?)", MAX_DEVICES);
    return { token: `${this.ctx.id.name}.${secret}`, username: s.username };
  }

  setDisabled(disabled: boolean): boolean {
    if (!this.exists) return false;
    this.sql.exec("UPDATE account SET disabled = ?", disabled ? 1 : 0);
    if (disabled) this.signOutEverywhere();
    return true;
  }

  /** Tells signed-out devices that there is news: they ask for it and find out what has happened. Closing alone may take
   *  Cloudflare some seconds. */
  private hangUp(devices: WebSocket[]): void {
    for (const ws of devices) try {
      ws.send(JSON.stringify({ rev: Number.MAX_SAFE_INTEGER }));
      ws.close(4401);
    } catch { /* it is closed already */ }
  }

  private signOutEverywhere(): void {
    this.sql.exec("DELETE FROM tokens");
    this.hangUp(this.ctx.getWebSockets());
  }

  /** Deletes everything. Returns the names and the access to Apple accounts, which have to be given back. */
  async erase(): Promise<{ names: string[]; apple: { client: string; token: string }[] }> {
    if (!this.exists) return { names: [], apple: [] };
    const names = this.sql.exec<{ name: string }>("SELECT name FROM names").toArray().map((r) => r.name);
    const apple = this.sql.exec<{ client: string; token: string }>("SELECT client, token FROM apple").toArray().map((r) => ({ ...r }));
    this.signOutEverywhere();
    await this.ctx.storage.deleteAll();
    this.exists = false;
    return { names, apple };
  }

  // ---------- Requests of the devices ----------

  async fetch(request: Request): Promise<Response> {
    try {
      const { pathname, searchParams } = new URL(request.url);
      const device = this.device(tokenOf(request));
      switch (`${request.method} ${pathname}`) {
        case "POST /api/sync": return await this.answerSync(request);
        case "POST /api/key": return Response.json({ check: this.key(await json(request)) });
        case "GET /api/live": return this.live(request, searchParams.get("key") ?? "", device);
        case "POST /api/logout":
          this.sql.exec("DELETE FROM tokens WHERE hash = ?", device);
          this.hangUp(this.ctx.getWebSockets(device));
          return Response.json({ ok: true });
        case "POST /api/logout/all":
          this.signOutEverywhere();
          return Response.json({ ok: true });
      }
      throw new Refusal(404, "Not Found");
    } catch (e) {
      if (e instanceof Refusal) return e.response;
      throw e;
    }
  }

  /** Whether the token is one of ours; the hash is its name here. */
  check(token: string): boolean {
    try { return !!this.device(token); } catch { return false; }
  }

  private device(token: string): string {
    const secret = readToken(token)?.secret;
    const hash = secret && sha256(secret).toString("hex");
    const known = this.exists && hash ? this.one<{ used_at: number }>("SELECT used_at FROM tokens WHERE hash = ?", hash) : null;
    if (!known || !hash) throw new Refusal(401, "Sign-in required");
    const now = Date.now();
    if (known.used_at < now - DAY) this.sql.exec("UPDATE tokens SET used_at = ? WHERE hash = ?", now, hash);
    return hash;
  }

  private checkKey(check: string): void {
    if (this.state().key_check !== check) throw new Refusal(409, "The data is encrypted with another key");
  }

  // ---------- Live ----------

  /** Sends {"rev": N}, the revision of the last change, at once and after every change. The object sleeps in between. */
  private live(request: Request, key: string, device: string): Response {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") throw new Refusal(426, "WebSocket expected");
    this.checkKey(key);
    if (this.ctx.getWebSockets().length >= MAX_OPEN) throw new Refusal(429, "Too many open connections", { "Retry-After": "60" });
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server, [device]);
    server.send(JSON.stringify({ rev: this.state().rev }));
    const browser = request.headers.get("Sec-WebSocket-Protocol")?.startsWith("asterleo");
    return new Response(null, { status: 101, webSocket: client, headers: browser ? { "Sec-WebSocket-Protocol": "asterleo" } : {} });
  }

  webSocketMessage(): void {}
  webSocketClose(ws: WebSocket): void { try { ws.close(); } catch { /* closed already */ } }

  private tell(rev: number): void {
    for (const ws of this.ctx.getWebSockets()) try { ws.send(JSON.stringify({ rev })); } catch { /* it is being closed */ }
  }

  // ---------- Key ----------

  /** Which key the rows are encrypted with. The first device sets it. With `replaces` the user starts over because the key is
   *  lost: all rows are deleted, nobody can read them any more. */
  private key(body: Record<string, unknown>): string | null {
    const check = body.check ?? null, replaces = body.replaces ?? null;
    if (check !== null && (typeof check !== "string" || !/^[0-9a-f]{32}$/.test(check))) throw new Refusal(422, "check is wrong");
    const s = this.state(), now = s.key_check;
    if (check === null || !(now === null || (now === replaces && now !== check))) return now;
    this.ctx.storage.transactionSync(() => {
      this.sql.exec("DELETE FROM items");
      this.sql.exec("UPDATE account SET key_check = ?, rev = ?, count = 0, size = 0, digest = '0'", check, s.rev + 1);
      this.mark(s.rev + 1);
    });
    if (now !== null) this.tell(s.rev + 1);
    return check;
  }

  // ---------- Sync ----------

  /** A random mark for a revision. After a restore the same numbers get other marks. */
  private mark(rev: number): void {
    this.sql.exec("INSERT INTO heads VALUES (?, ?, ?)", rev, randomBytes(4).toString("hex"), Date.now());
  }

  /** Revision up to which the device has read, or null if the cursor is not from this history. [away]: the device has just
   *  been away for so long that its place in the history is gone. */
  private position(cursor: string): { since: number | null; away: boolean } {
    if (!cursor) return { since: 0, away: false };
    const m = /^(\d{1,15})\.(\d{1,15})\.(.+)$/.exec(cursor);
    if (!m) return { since: null, away: false };
    if (this.one("SELECT 1 FROM heads WHERE rev = ? AND tag = ?", Number(m[2]), m[3])) return { since: Number(m[1]), away: false };
    return { since: null, away: Number(m[2]) < Number(this.one("SELECT min(rev) AS n FROM heads")!.n) };
  }

  private async answerSync(request: Request): Promise<Response> {
    const minute = Math.floor(Date.now() / 60_000);
    if (this.window.minute !== minute) this.window = { minute, requests: 0 };
    if (++this.window.requests > 600) throw new Refusal(429, "Too many requests", { "Retry-After": "20" });
    const large = checkSize(request, MAX_BODY) > LARGE;
    if (large && this.large >= MAX_LARGE) throw new Refusal(429, "Too many requests", { "Retry-After": "5" });
    if (large) this.large++;
    const body = await json(request, MAX_BODY).finally(() => { if (large) this.large--; });
    if (body.protocol !== 3) throw new Refusal(426, "Update the app");
    const items = (body.items ?? []) as Item[];
    if (!Array.isArray(items) || items.length > 1000 || !items.every((x) => typeof x?.id === "string" && /^[0-9a-f]{32}$/.test(x.id) && Number.isSafeInteger(x.rev) && x.rev >= 0 && typeof x.data === "string" && /^[A-Za-z0-9+/=]*$/.test(x.data)))
      throw new Refusal(422, "items are wrong");
    // Nothing is awaited from here on, so no other request comes in between.
    const { reply, written } = this.sync(text(body, "key", 100, ""), text(body, "cursor", 100, ""), items, body.check === true);
    if (written) this.tell(written);
    return Response.json(reply);
  }

  private sync(key: string, cursor: string, items: Item[], check: boolean): { reply: Record<string, unknown>; written: number } {
    this.checkKey(key);
    const { since, away } = this.position(cursor), reset = since === null;
    const accepted: Record<string, number> = {}, rejected: Record<string, string> = {}, outdated = new Map<string, Item>();
    const before = this.state(), day = Math.floor(Date.now() / DAY), maxItems = Number(this.env.ASTERLEO_MAX_ITEMS || 100_000);
    const today = before.day === day ? before.written : 0;
    // Everybody may send all that they have once a day. Whoever writes more only runs up costs.
    if (items.length && today >= Number(this.env.ASTERLEO_MAX_DAILY || Math.max(maxItems, 10_000))) throw new Refusal(429, "Too many changes today", { "Retry-After": "3600" });
    let { rev, count, size, copy } = before, digest = BigInt("0x" + before.digest);
    this.ctx.storage.transactionSync(() => {
      // Restored by other means than our own: nobody knows which rows are old.
      if (reset && !away && copy === null) this.sql.exec("UPDATE account SET copy = 0");
      if (reset) return;
      const maxBytes = Number(this.env.ASTERLEO_MAX_MB || 100) * 1_000_000;
      for (const x of items) {
        const old = this.one<Item>("SELECT id, rev, data FROM items WHERE id = ?", x.id);
        if (old && old.data === x.data) { accepted[x.id] = old.rev; continue; } // the same request again
        if (old && old.rev !== x.rev) { outdated.set(x.id, old); continue; }
        const growth = x.data.length - (old?.data.length ?? 0);
        if (x.data.length > MAX_DATA) rejected[x.id] = "too large";
        else if (growth > 0 && (size + growth > maxBytes || (!old && count >= maxItems))) rejected[x.id] = "limit";
        else {
          accepted[x.id] = ++rev;
          this.sql.exec("INSERT INTO items VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET rev = excluded.rev, data = excluded.data", x.id, rev, x.data);
          count += old ? 0 : 1;
          size += growth;
          digest += part(x.id, rev) - (old ? part(old.id, old.rev) : 0n);
        }
      }
      if (rev > before.rev) {
        this.sql.exec("UPDATE account SET rev = ?, count = ?, size = ?, digest = ?, day = ?, written = ?", rev, count, size, BigInt.asUintN(64, digest).toString(16), day, today + rev - before.rev);
        this.mark(rev);
        this.clean(before.cleaned_at);
      }
    });
    const found: Item[] = [];
    let more = false, bytes = 0;
    for (const row of this.sql.exec<Item>("SELECT id, rev, data FROM items WHERE rev > ? ORDER BY rev", since ?? 0)) {
      if (row.id in accepted) continue;
      if (found.length >= PAGE || bytes > PAGE_BYTES) { more = true; break; }
      found.push({ id: row.id, rev: row.rev, data: row.data });
      bytes += row.data.length;
    }
    const end = more ? found[found.length - 1].rev : rev;
    const known = new Set(found.map((x) => x.id));
    for (const [id, row] of outdated) if (!known.has(id)) found.push({ id, rev: row.rev, data: row.data });
    const head = this.one<{ rev: number; tag: string }>("SELECT rev, tag FROM heads ORDER BY rev DESC LIMIT 1")!;
    copy = this.state().copy;
    return {
      reply: {
        cursor: `${end}.${head.rev}.${head.tag}`, more, reset, now: Date.now(), copy: away ? rev : copy ?? 0, accepted, rejected, items: found,
        ...(check ? { digest: BigInt.asUintN(64, digest).toString(16).padStart(16, "0") } : {}),
      },
      written: rev > before.rev ? rev : 0,
    };
  }

  /** Once a day forgets devices that have not been seen for half a year and the history that only they would need. */
  private clean(last: number): void {
    const now = Date.now();
    if (last > now - DAY) return;
    this.sql.exec("DELETE FROM tokens WHERE used_at < ?", now - DEVICE_TTL);
    this.sql.exec("DELETE FROM heads WHERE at < ? AND rev < (SELECT rev FROM account)", now - DEVICE_TTL);
    this.sql.exec("DELETE FROM heads WHERE rev <= (SELECT rev FROM heads ORDER BY rev DESC LIMIT 1 OFFSET ?)", MAX_HEADS);
    this.sql.exec("UPDATE account SET cleaned_at = ?", now);
  }

  // ---------- Restoring ----------

  /** Goes back to how everything was at [time], up to 30 days ago. The devices bring back what is newer. */
  async rewind(time: number): Promise<void> {
    const bookmark = await this.ctx.storage.getBookmarkForTime(time);
    this.ctx.storage.onNextSessionRestoreBookmark(bookmark);
    this.ctx.abort("restored");
  }

  stats(): { devices: number; items: number; bytes: number; rev: number } | null {
    if (!this.exists) return null;
    const s = this.state();
    return { devices: Number(this.one("SELECT count(*) AS n FROM tokens")!.n), items: s.count, bytes: s.size, rev: s.rev };
  }
}

/** One term of the checksum over names and revisions. The apps compute the same sum over their rows and compare. */
const part = (id: string, rev: number): bigint => sha256(`${id}/${rev}`).readBigUInt64BE(0);
