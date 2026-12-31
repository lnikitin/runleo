import { randomBytes, scryptSync, timingSafeEqual } from "node:crypto";
import { limits } from "./attachment";
import { type Phone, wake } from "./push";
import { DAY, Rows } from "./rows";
import { Refusal, json, random, readToken, sha256, text, tokenOf } from "./tools";

const MAX_DEVICES = 100;
const MAX_SPACES = 200; // shared lists of one user

type State = { username: string; email: string | null; password: string | null; disabled: number; storage: number | null };

/** One user: the encrypted rows, the devices, their open connections, and what is new in the shared lists. */
export class Account extends Rows {
  private ringing = false;

  private account(): State {
    return this.one<State>("SELECT * FROM account")!;
  }

  // ---------- Account ----------

  /** Creates the account if it is not there yet. [names] lead to it and are given back when it is deleted. */
  ensure(username: string, email: string | null, names: string[], apple?: { client: string; token: string }): { username: string; disabled: boolean; created: boolean } {
    const created = !this.exists;
    return this.ctx.storage.transactionSync(() => {
      if (created) {
        this.begin();
        this.sql.exec(`
          CREATE TABLE account (username TEXT NOT NULL, email TEXT, password TEXT, disabled INTEGER NOT NULL DEFAULT 0, storage INTEGER);
          CREATE TABLE names (name TEXT PRIMARY KEY) WITHOUT ROWID;
          CREATE TABLE apple (token TEXT PRIMARY KEY, client TEXT NOT NULL) WITHOUT ROWID;
          CREATE TABLE tokens (hash TEXT PRIMARY KEY, device TEXT NOT NULL, created_at INTEGER NOT NULL, used_at INTEGER NOT NULL) WITHOUT ROWID;
          CREATE TABLE spaces (name TEXT PRIMARY KEY, rev INTEGER NOT NULL, used INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
          CREATE TABLE phones (device TEXT PRIMARY KEY, service TEXT NOT NULL, token TEXT NOT NULL, sandbox INTEGER NOT NULL) WITHOUT ROWID;
          CREATE TABLE uploads (file TEXT PRIMARY KEY, size INTEGER NOT NULL, at INTEGER NOT NULL) WITHOUT ROWID;
        `);
        this.sql.exec("INSERT INTO account (username, email) VALUES (?, ?)", username, email);
        this.exists = true;
      }
      for (const n of names) this.sql.exec("INSERT OR IGNORE INTO names VALUES (?)", n);
      if (apple) this.sql.exec("INSERT OR REPLACE INTO apple VALUES (?, ?)", apple.token, apple.client);
      const s = this.account();
      return { username: s.username, disabled: !!s.disabled, created };
    });
  }

  setPassword(password: string): void {
    const salt = randomBytes(16);
    this.sql.exec("UPDATE account SET password = ?", `${salt.toString("base64")}$${scryptSync(password, salt, 32).toString("base64")}`);
  }

  /** Returns a token for the device, or null if the password is wrong. */
  login(password: string, device: string): { token: string; username: string } | null {
    const s = this.exists ? this.account() : null;
    if (!s?.password || s.disabled) return null;
    const [salt, hash] = s.password.split("$").map((x) => Buffer.from(x, "base64"));
    return timingSafeEqual(scryptSync(password, salt, 32), hash) ? this.issueToken(device) : null;
  }

  issueToken(device: string): { token: string; username: string } | null {
    const s = this.exists ? this.account() : null;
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

  private signOutEverywhere(): void {
    this.sql.exec("DELETE FROM tokens");
    this.hangUp();
  }

  /** Deletes everything. Returns the names and the access to Apple accounts, which have to be given back, and the shared lists. */
  async erase(): Promise<{ names: string[]; apple: { client: string; token: string }[]; spaces: string[] }> {
    if (!this.exists) return { names: [], apple: [], spaces: [] };
    const names = this.sql.exec<{ name: string }>("SELECT name FROM names").toArray().map((r) => r.name);
    const apple = this.sql.exec<{ client: string; token: string }>("SELECT client, token FROM apple").toArray().map((r) => ({ ...r }));
    this.signOutEverywhere();
    const spaces = this.sql.exec<{ name: string }>("SELECT name FROM spaces").toArray().map((r) => r.name);
    await this.release();
    for (const { file } of this.sql.exec<{ file: string }>("SELECT file FROM uploads").toArray()) await this.attachment(file).giveUp(this.ctx.id.name!);
    await this.end();
    return { names, apple, spaces };
  }

  // ---------- Requests of the devices ----------

  async fetch(request: Request): Promise<Response> {
    try {
      const { pathname, searchParams } = new URL(request.url);
      const device = this.device(tokenOf(request));
      switch (`${request.method} ${pathname}`) {
        case "POST /api/sync": {
          const { response, written } = await this.answerSync(request, () => ({ who: this.device(tokenOf(request)), account: this.ctx.id.name!, writes: true }));
          if (written) this.tell({ rev: written });
          return response;
        }
        case "POST /api/key": return Response.json({ check: this.key(await json(request)) });
        case "GET /api/live": {
          this.checkKey(searchParams.get("key") ?? "");
          const spaces = Object.fromEntries(this.sql.exec<{ name: string; rev: number }>("SELECT name, rev FROM spaces").toArray().map((r) => [r.name, r.rev]));
          return this.accept(request, device, { rev: this.state().rev, ...(Object.keys(spaces).length ? { spaces } : {}) });
        }
        case "POST /api/logout":
          this.sql.exec("DELETE FROM tokens WHERE hash = ?", device);
          this.hangUp(this.ctx.getWebSockets(device));
          return Response.json({ ok: true });
        case "POST /api/logout/all":
          this.signOutEverywhere();
          return Response.json({ ok: true });
        case "POST /api/push": this.allow(device); return Response.json(this.phone(device, await json(request)));
        case "GET /api/files": this.allow(device); return Response.json(this.room());
      }
      const file = /^\/api\/files\/([^/]*)(\/delete)?$/.exec(pathname);
      if (file && request.method === "POST") {
        this.allow("files", 1200);
        if (!/^[0-9a-f]{32}$/.test(file[1])) throw new Refusal(422, "id is wrong");
        const body = await json(request);
        if (!file[2]) return Response.json({ have: await this.addFile(file[1], body.size) });
        await this.attachment(file[1]).giveUp(this.ctx.id.name!);
        this.arrived(file[1]);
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

  // ---------- Files ----------

  protected get store(): string {
    return `a:${this.ctx.id.name}`;
  }

  private attachment(id: string) {
    return this.env.ATTACHMENT.get(this.env.ATTACHMENT.idFromName(id));
  }

  /** What the user may store, and what is taken: by files that the entries need, here and in the shared lists, and by those that are on
   *  their way. */
  private room(): { used: number; limit: number; file: number; task: number } {
    const { user, file } = limits(this.env), sum = (query: string) => Number(this.one(query)!.n);
    const used = this.used(this.ctx.id.name!) + sum("SELECT coalesce(sum(used), 0) AS n FROM spaces") + sum("SELECT coalesce(sum(size), 0) AS n FROM uploads");
    return { used, limit: user && (this.account().storage ?? user), file, task: file };
  }

  private async addFile(id: string, size: unknown): Promise<string> {
    if (typeof size !== "number" || !Number.isSafeInteger(size) || size < 1) throw new Refusal(422, "size is wrong");
    const known = this.one<{ size: number }>("SELECT size FROM uploads WHERE file = ?", id);
    if (!known) {
      const { used, limit, file } = this.room();
      if (size > file) throw new Refusal(413, "The file is too large");
      if (used + size > limit) throw new Refusal(507, "There is no room for more files");
    }
    if (!known) this.sql.exec("INSERT INTO uploads VALUES (?, ?, ?)", id, size, Date.now());
    const have = await this.attachment(id).create(this.ctx.id.name!, size);
    if (have !== "taken" && have !== "busy") return have;
    if (!known) this.arrived(id);
    throw have === "busy" ? new Refusal(429, "Too many requests", { "Retry-After": "5" }) : new Refusal(409, "Another file has this name");
  }

  /** An entry needs the file, so it is counted there, or it is not on its way any more. */
  arrived(id: string): void {
    if (this.exists) this.sql.exec("DELETE FROM uploads WHERE file = ?", id);
  }

  /** Whether the device may send or get a part of a file now */
  mover(token: string): "in" | "stranger" | "busy" {
    if (!this.check(token)) return "stranger";
    try { this.allow("files", 1200); } catch { return "busy"; }
    return "in";
  }

  setStorage(bytes: number | null): boolean {
    if (this.exists) this.sql.exec("UPDATE account SET storage = ?", bytes);
    return this.exists;
  }

  protected later(): void {
    void this.ctx.storage.setAlarm(Date.now() + 30_000);
    this.ctx.waitUntil(this.settle());
  }

  protected roomChanged(): void {}

  async alarm(): Promise<void> {
    if (!(await this.settle())) await this.ctx.storage.setAlarm(Date.now() + 5 * 60_000);
  }

  // ---------- Shared lists ----------

  /** Before the token is used for the shared list [space], see space.ts. "full": there is no room for one more. */
  enter(token: string, space?: string): "in" | "stranger" | "full" {
    if (!this.check(token)) return "stranger";
    const more = space && !this.one("SELECT 1 FROM spaces WHERE name = ?", space) && Number(this.one("SELECT count(*) AS n FROM spaces")!.n) >= MAX_SPACES;
    return more ? "full" : "in";
  }

  /** What the shared list says after a change: the devices fetch it there. 0: it is not there for this user any more. [used]: bytes of
   *  the files there that count against this user. False if there is no such account. */
  told(space: string, rev: number, used: number, ring = false): boolean {
    if (!this.exists) return false;
    if (ring && rev) this.ring();
    const known = this.one<{ rev: number; used: number }>("SELECT rev, used FROM spaces WHERE name = ?", space);
    if (rev && known && known.used !== used) this.sql.exec("UPDATE spaces SET used = ? WHERE name = ?", used, space);
    if ((known?.rev ?? 0) === rev) return true;
    if (rev) this.sql.exec("INSERT OR REPLACE INTO spaces VALUES (?, ?, ?)", space, rev, used);
    else this.sql.exec("DELETE FROM spaces WHERE name = ?", space);
    this.tell({ rev: this.state().rev, spaces: { [space]: rev } });
    return true;
  }

  // ---------- Phones ----------

  /** The device wants to be woken up when others change something in a shared list, or not any more: see push.ts. */
  private phone(device: string, body: Record<string, unknown>): object {
    const { service } = body;
    if (service !== null && service !== "apple" && service !== "google") throw new Refusal(422, "service is wrong");
    const token = service && text(body, "token", 4096);
    if (service && !/^[\w:-]{16,}$/.test(token!)) throw new Refusal(422, "token is wrong");
    const sandbox = body.sandbox === true ? 1 : 0;
    // The apps say it at every start, and written rows cost money.
    if (service && this.one("SELECT 1 FROM phones WHERE device = ? AND service = ? AND token = ? AND sandbox = ?", device, service, token, sandbox)) return { ok: true };
    // The same phone may have been signed in before.
    this.sql.exec("DELETE FROM phones WHERE device = ? OR token = ? OR device NOT IN (SELECT hash FROM tokens)", device, token);
    if (service) this.sql.exec("INSERT INTO phones VALUES (?, ?, ?, ?)", device, service, token, sandbox);
    return { ok: true };
  }

  /** Several changes at once wake up the phones only once. */
  private ring(): void {
    if (this.ringing) return;
    this.ringing = true;
    this.ctx.waitUntil((async () => {
      await new Promise((done) => setTimeout(done, 1500));
      this.ringing = false;
      if (!this.exists) return;
      const phones = this.sql.exec<Phone & { device: string }>("SELECT * FROM phones WHERE device IN (SELECT hash FROM tokens)").toArray();
      await Promise.all(phones.map(async (p) => {
        const there = await wake(this.env, p).catch((e) => { console.warn(`A phone was not woken up: ${e}`); return true; });
        if (!there && this.exists) this.sql.exec("DELETE FROM phones WHERE token = ?", p.token);
      }));
    })());
  }

  // ---------- Key ----------

  /** Which key the rows are encrypted with. The first device sets it. With `replaces` the user starts over because the key is
   *  lost: all rows are deleted, nobody can read them any more. */
  private key(body: Record<string, unknown>): string | null {
    const check = body.check ?? null, replaces = body.replaces ?? null;
    if (check !== null && (typeof check !== "string" || !/^[0-9a-f]{32}$/.test(check))) throw new Refusal(422, "check is wrong");
    const now = this.state().key_check;
    if (check === null || !(now === null || (now === replaces && now !== check))) return now;
    const rev = this.ctx.storage.transactionSync(() => this.empty(check));
    if (now !== null) this.tell({ rev });
    return check;
  }

  protected forget(before: number): void {
    this.sql.exec("DELETE FROM tokens WHERE used_at < ?", before);
    this.sql.exec("DELETE FROM uploads WHERE at < ?", Date.now() - 30 * DAY); // erased by now, see attachment.ts
  }

  stats(): { devices: number; items: number; bytes: number; rev: number; files: { used: number; limit: number } } | null {
    if (!this.exists) return null;
    const s = this.state(), { used, limit } = this.room();
    return { devices: Number(this.one("SELECT count(*) AS n FROM tokens")!.n), items: s.count, bytes: s.size, rev: s.rev, files: { used, limit } };
  }
}
