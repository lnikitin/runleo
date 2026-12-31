import { DurableObject } from "cloudflare:workers";
import { randomBytes } from "node:crypto";
import { MANY, keep, limits } from "./attachment";
import type { Env } from "./index";
import { checkSize, endOf, json, protocols, Refusal, sha256, text } from "./tools";

const MAX_DATA = 700_000; // one row; a note of 100 000 characters fits in any language
const PAGE = 1000, PAGE_BYTES = 4_000_000;
const MAX_BODY = 8 * 1024 * 1024, LARGE = 64 * 1024, MAX_LARGE = 3; // large requests at the same moment
const MAX_HEADS = 50_000; // a device that has missed more changes than this reads everything again
export const LONG_AGO = 180 * 24 * 3600_000;
export const DAY = 24 * 3600_000;
const MAX_OPEN = 100;

export type Item = { id: string; rev: number; data: string };
/** A row as a device sends it: with the files that it needs, see attachment.ts */
export type Sent = Item & { files?: string[] };
type State = {
  key_check: string | null; rev: number; copy: number | null; count: number; size: number; digest: string; cleaned_at: number;
  /** Rows written on this day, counted from 1970 */
  day: number; written: number;
};

/** The rows that come with a request. */
export function items(body: Record<string, unknown>, most: number): Sent[] {
  const all = (body.items ?? []) as Sent[];
  if (!Array.isArray(all) || all.length > most || !all.every((x) => typeof x?.id === "string" && /^[0-9a-f]{32}$/.test(x.id) && Number.isSafeInteger(x.rev) && x.rev >= 0 && typeof x.data === "string" && /^[A-Za-z0-9+/=]*$/.test(x.data)
    && (x.files === undefined || (Array.isArray(x.files) && x.files.length <= MANY && x.files.every((f) => typeof f === "string" && /^[0-9a-f]{32}$/.test(f))))))
    throw new Refusal(422, "items are wrong");
  return all;
}

/**
 * Encrypted rows with a history: those of a user or of a shared list. The rules of the sync are described in
 * rust/server/src/sync.rs, and both servers pass the same tests.
 *
 * Cloudflare charges for written rows, so everything that changes with every request is in the single row `store`.
 */
export abstract class Rows extends DurableObject<Env> {
  protected readonly sql: SqlStorage;
  protected exists: boolean;
  private window = { minute: 0, requests: new Map<string, number>() };
  private large = 0;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.exists = this.one("SELECT 1 FROM sqlite_master WHERE name = 'store'") !== null;
    // Answered without waking this object up.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  protected one<T = Record<string, SqlStorageValue>>(query: string, ...values: SqlStorageValue[]): T | null {
    for (const row of this.sql.exec(query, ...values)) return row as T;
    return null;
  }

  protected state(): State {
    return this.one<State>("SELECT * FROM store")!;
  }

  /** The tables. Set `exists` as soon as the transaction is over. */
  protected begin(): void {
    this.sql.exec(`
      CREATE TABLE store (key_check TEXT, rev INTEGER NOT NULL DEFAULT 0, copy INTEGER, count INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0,
        digest TEXT NOT NULL DEFAULT '0', cleaned_at INTEGER NOT NULL DEFAULT 0, day INTEGER NOT NULL DEFAULT 0, written INTEGER NOT NULL DEFAULT 0);
      CREATE TABLE items (id TEXT PRIMARY KEY, rev INTEGER NOT NULL, data TEXT NOT NULL) WITHOUT ROWID;
      CREATE INDEX items_rev ON items(rev);
      CREATE TABLE heads (rev INTEGER PRIMARY KEY, tag TEXT NOT NULL, at INTEGER NOT NULL);
      -- Which entries need a file, and whose room it takes up. gone: since when the entry does not need it any more; told: the file knows it
      CREATE TABLE needs (item TEXT NOT NULL, file TEXT NOT NULL, payer TEXT NOT NULL, size INTEGER, gone INTEGER, told INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (item, file)) WITHOUT ROWID;
      CREATE INDEX needs_file ON needs(file);
    `);
    this.sql.exec("INSERT INTO store (cleaned_at) VALUES (?)", Date.now());
  }

  protected async end(): Promise<void> {
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    this.exists = false;
  }

  protected allow(who: string, most = 600): void {
    const minute = Math.floor(Date.now() / 60_000);
    if (this.window.minute !== minute) this.window = { minute, requests: new Map() };
    const n = (this.window.requests.get(who) ?? 0) + 1;
    this.window.requests.set(who, n);
    if (n > most) throw new Refusal(429, "Too many requests", { "Retry-After": "20" });
  }

  protected checkKey(check: string): void {
    if (this.state().key_check !== check) throw new Refusal(409, "The data is encrypted with another key");
  }

  // ---------- Live ----------

  /** The object sleeps while the connection is open. */
  protected accept(request: Request, tag: string, news: object): Response {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") throw new Refusal(426, "WebSocket expected");
    if (this.ctx.getWebSockets().length >= MAX_OPEN) throw new Refusal(429, "Too many open connections", { "Retry-After": "60" });
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server, [tag]);
    server.send(JSON.stringify(news));
    const browser = request.headers.get("Sec-WebSocket-Protocol")?.startsWith("asterleo");
    return new Response(null, { status: 101, webSocket: client, headers: browser ? { "Sec-WebSocket-Protocol": "asterleo" } : {} });
  }

  webSocketMessage(): void {}
  webSocketClose(ws: WebSocket): void { try { ws.close(); } catch { /* closed already */ } }

  protected tell(news: object): void {
    for (const ws of this.ctx.getWebSockets()) try { ws.send(JSON.stringify(news)); } catch { /* it is being closed */ }
  }

  /** Tells devices that have lost their access that there is news: they ask for it and find out what has happened. Closing alone
   *  may take Cloudflare some seconds. */
  protected hangUp(devices = this.ctx.getWebSockets()): void {
    for (const ws of devices) try {
      ws.send(JSON.stringify({ rev: Number.MAX_SAFE_INTEGER }));
      ws.close(4401);
    } catch { /* it is closed already */ }
  }

  // ---------- Sync ----------

  /** All rows go, and the next ones are encrypted with another key. Returns the new revision. */
  protected empty(check: string | null): number {
    const rev = this.state().rev + 1;
    this.sql.exec("DELETE FROM items");
    if (this.sql.exec("UPDATE needs SET gone = ?, told = 0 WHERE gone IS NULL", Date.now()).rowsWritten) this.later();
    this.sql.exec("UPDATE store SET key_check = ?, rev = ?, count = 0, size = 0, digest = '0'", check, rev);
    this.mark(rev);
    return rev;
  }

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

  /** [enter] says who asks, for the limit of requests, for which account, and whether they may write; it is asked again when the whole request is here. Returns the answer and,
   *  if there is something new for the others, the revision. */
  protected async answerSync(request: Request, enter: () => { who: string; account: string; writes: boolean }): Promise<{ response: Response; written: number; tell: boolean }> {
    this.allow(enter().who);
    const large = checkSize(request, enter().writes ? MAX_BODY : LARGE) > LARGE;
    if (large && this.large >= MAX_LARGE) throw new Refusal(429, "Too many requests", { "Retry-After": "5" });
    if (large) this.large++;
    const body = await json(request, MAX_BODY).finally(() => { if (large) this.large--; });
    const protocol = Number(body.protocol), spoken = protocols(this.env), ends = endOf(this.env, protocol);
    if (!spoken.includes(protocol)) throw new Refusal(426, "Update the app", {}, { protocols: spoken });
    const rows = items(body, 1000);
    // Nothing is awaited from here on, so no other request comes in between.
    const { account, writes } = enter();
    if (rows.length && !writes) throw new Refusal(401, "Sign-in required");
    const { reply, written } = this.sync(account, text(body, "key", 100, ""), text(body, "cursor", 100, ""), rows, body.check === true);
    return { response: Response.json(ends ? { ...reply, ends } : reply), written, tell: body.tell === true };
  }

  protected sync(account: string, key: string, cursor: string, items: Sent[], check = false, page = PAGE): { reply: { rejected: Record<string, string> } & Record<string, unknown>; written: number } {
    this.checkKey(key);
    const { since, away } = this.position(cursor), reset = since === null;
    const accepted: Record<string, number> = {}, rejected: Record<string, string> = {}, outdated = new Map<string, Item>();
    const before = this.state(), day = Math.floor(Date.now() / DAY), maxItems = Number(this.env.ASTERLEO_MAX_ITEMS || 100_000);
    const today = before.day === day ? before.written : 0;
    // Everybody may send all that they have once a day. Whoever writes more only runs up costs.
    if (items.length && today >= Number(this.env.ASTERLEO_MAX_DAILY || Math.max(maxItems, 10_000))) throw new Refusal(429, "Too many changes today", { "Retry-After": "3600" });
    let changed = false; // which files are needed
    let { rev, count, size, copy } = before, digest = BigInt("0x" + before.digest);
    this.ctx.storage.transactionSync(() => {
      // Restored by other means than our own: nobody knows which rows are old.
      if (reset && !away && copy === null) this.sql.exec("UPDATE store SET copy = 0");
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
          changed = this.need(x.id, x.files ?? [], account) || changed;
          count += old ? 0 : 1;
          size += growth;
          digest += part(x.id, rev) - (old ? part(old.id, old.rev) : 0n);
        }
      }
      if (rev > before.rev) {
        this.sql.exec("UPDATE store SET rev = ?, count = ?, size = ?, digest = ?, day = ?, written = ?", rev, count, size, BigInt.asUintN(64, digest).toString(16), day, today + rev - before.rev);
        this.mark(rev);
        this.clean(before.cleaned_at);
      }
      if (changed) this.later();
    });
    const found: Item[] = [];
    let more = false, bytes = 0;
    for (const row of this.sql.exec<Item>("SELECT id, rev, data FROM items WHERE rev > ? ORDER BY rev", since ?? 0)) {
      if (row.id in accepted) continue;
      if (found.length >= page || bytes > PAGE_BYTES) { more = true; break; }
      found.push({ id: row.id, rev: row.rev, data: row.data });
      bytes += row.data.length;
    }
    const end = more ? found[found.length - 1]?.rev ?? rev : rev;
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

  // ---------- Files ----------

  /** "a:" and the name of the account, or "s:" and that of the shared list */
  protected abstract readonly store: string;
  private settling: Promise<unknown> = Promise.resolve();

  /** Sees to it that settle() is called, whatever happens to this object. */
  protected abstract later(): void;
  /** Somebody has more or less room now. */
  protected abstract roomChanged(): void;

  /** An entry that is stored now needs these files and no others. True if that is something new. */
  private need(item: string, files: string[], account: string): boolean {
    const old = new Map(this.sql.exec<{ file: string; gone: number | null }>("SELECT file, gone FROM needs WHERE item = ?", item).toArray().map((r) => [r.file, r.gone]));
    let changed = false;
    for (const [file, gone] of old) if (gone === null && !files.includes(file)) {
      this.sql.exec("UPDATE needs SET gone = ?, told = 0 WHERE item = ? AND file = ?", Date.now(), item, file);
      changed = true;
    }
    for (const file of files) if (old.get(file) !== null) {
      // Whoever added the file pays for it, even if the entry gets another name with the next key.
      const known = this.one<{ payer: string; size: number | null }>("SELECT payer, size FROM needs WHERE file = ? ORDER BY size IS NULL LIMIT 1", file);
      this.sql.exec("INSERT INTO needs (item, file, payer, size) VALUES (?, ?, ?, ?) ON CONFLICT DO UPDATE SET gone = NULL, told = 0", item, file, known?.payer ?? account, known?.size ?? null);
      changed = true;
    }
    return changed;
  }

  /** Bytes of the files that [payer] pays for here */
  protected used(payer: string): number {
    return Number(this.one("SELECT coalesce(sum(size), 0) AS n FROM (SELECT DISTINCT file, size FROM needs WHERE payer = ? AND gone IS NULL)", payer)!.n);
  }

  /** What is deleted may take up as much room once more. Beyond that, the oldest goes earlier. */
  private trim(): void {
    for (const { payer } of this.sql.exec<{ payer: string }>("SELECT DISTINCT payer FROM needs WHERE gone > 1").toArray()) {
      let room = limits(this.env).user;
      for (const f of this.sql.exec<{ file: string; size: number }>("SELECT file, coalesce(max(size), 0) AS size FROM needs WHERE payer = ? AND file NOT IN (SELECT file FROM needs WHERE gone IS NULL) GROUP BY file HAVING max(gone) > 1 ORDER BY max(gone) DESC", payer).toArray())
        if ((room -= f.size) < 0) this.sql.exec("UPDATE needs SET gone = 1, told = 0 WHERE file = ?", f.file);
    }
  }

  /** Tells the files whether they are needed here. False if some could not be reached: then it has to be done again. */
  protected settle(): Promise<boolean> {
    const next = this.settling.then(() => this.tellFiles()).catch((e) => { console.error(String(e)); return false; });
    this.settling = next;
    return next;
  }

  private async tellFiles(): Promise<boolean> {
    if (!this.exists) return true;
    this.trim();
    const failed = new Set<string>();
    for (;;) {
      if (!this.exists) return true;
      const all = this.sql.exec<{ file: string }>("SELECT DISTINCT file FROM needs WHERE told = 0").toArray().map((r) => r.file).filter((f) => !failed.has(f)).slice(0, 20);
      if (!all.length) break;
      await Promise.all(all.map(async (file) => {
        const look = () => this.one<{ gone: number | null; payer: string }>("SELECT payer, iif(count(*) = count(gone), max(gone), NULL) AS gone FROM needs WHERE file = ?", file)!;
        const { gone, payer } = look();
        try {
          const found = await this.env.ATTACHMENT.get(this.env.ATTACHMENT.idFromName(file)).needed(this.store, payer, gone);
          if (!this.exists) return;
          if (!found) this.sql.exec("DELETE FROM needs WHERE file = ?", file);
          else if (look().gone === gone) this.sql.exec("UPDATE needs SET told = 1, size = ? WHERE file = ?", found.size, file);
        } catch {
          failed.add(file);
        }
      }));
    }
    this.roomChanged();
    return !failed.size;
  }

  /** Before everything here is deleted */
  protected async release(): Promise<void> {
    const all = this.sql.exec<{ file: string }>("SELECT DISTINCT file FROM needs").toArray().map((r) => r.file);
    while (all.length) await Promise.all(all.splice(0, 50).map((file) => this.env.ATTACHMENT.get(this.env.ATTACHMENT.idFromName(file)).needed(this.store, "", 1)));
  }

  /** Once a day forgets what only devices would need that have not been seen for half a year. */
  /** What else goes when it is older than this. */
  protected abstract forget(before: number): void;

  private clean(last: number): void {
    const now = Date.now();
    if (last > now - DAY) return;
    this.forget(now - LONG_AGO);
    this.sql.exec("DELETE FROM needs WHERE gone < ? AND told = 1", now - keep(this.env) - DAY);
    this.sql.exec("DELETE FROM heads WHERE at < ? AND rev < (SELECT rev FROM store)", now - LONG_AGO);
    this.sql.exec("DELETE FROM heads WHERE rev <= (SELECT rev FROM heads ORDER BY rev DESC LIMIT 1 OFFSET ?)", MAX_HEADS);
    this.sql.exec("UPDATE store SET cleaned_at = ?", now);
  }

  // ---------- Restoring ----------

  /** Goes back to how everything was at [time], up to 30 days ago. The devices bring back what is newer. */
  async rewind(time: number): Promise<void> {
    const bookmark = await this.ctx.storage.getBookmarkForTime(time);
    this.ctx.storage.onNextSessionRestoreBookmark(bookmark);
    this.ctx.abort("restored");
  }
}

/** One term of the checksum over names and revisions. The apps compute the same sum over their rows and compare. */
const part = (id: string, rev: number): bigint => sha256(`${id}/${rev}`).readBigUInt64BE(0);
