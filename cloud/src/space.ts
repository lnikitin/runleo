import { DAY, LONG_AGO, Rows, type Sent, items } from "./rows";
import type { Account } from "./account";
import { Refusal, json, sha256, text } from "./tools";

const MEMBERS = 50;

type About = { epoch: number; invite: string; open: number; closed: number | null; first: number };
type Member = { account: string; member: string; owner: number; joined_at: number; envelope: string | null; sealer: string | null; gone: number | null };

/**
 * A shared list: the encrypted rows, and which accounts are its members. The rules are described in rust/server/src/spaces.rs.
 *
 * The Worker says who asks: an account whose token has been checked, or somebody who has only the word of the link. Devices
 * keep one connection open, that to their account, so every change is told to the accounts of all members.
 */
export class Space extends Rows {
  private readonly accounts = new Map<string, DurableObjectStub<Account>>();
  private readonly heard = new Map<string, string>(); // what each account has been told
  private alarmed = false;

  async fetch(request: Request): Promise<Response> {
    const who = request.headers.get("Asterleo-Account") ?? "", word = request.headers.get("Asterleo-Word") ?? "";
    try {
      const { pathname } = new URL(request.url), action = pathname.split("/")[4] ?? "";
      if (who) switch (`${request.method} ${action}`) {
        case "GET ": this.allow(who); return Response.json(this.info(who));
        case "POST ": return await this.change(request, who, (body) => this.create(who, body));
        case "POST join": return await this.change(request, who, (body) => this.join(who, body));
        case "POST key": return await this.change(request, who, (body) => this.rekey(who, body));
        case "POST open": return await this.change(request, who, (body) => this.open(who, body.open));
        case "POST leave": this.leave(who); return Response.json({ ok: true });
      }
      if (request.method === "POST" && action === "sync") {
        const { response, written, tell } = await this.answerSync(request, () => (who ? (this.member(who), { who, account: who, writes: true }) : (this.visit(word), { who: "", account: "", writes: false })));
        if (written) this.spread(tell ? who : ""); // the device says that the phones of the others should hear of it
        return response;
      }
      if (request.method === "GET" && action === "live") {
        this.visit(word);
        return this.accept(request, "visitor", { rev: this.state().rev });
      }
      throw new Refusal(404, "Not Found");
    } catch (e) {
      if (e instanceof Refusal) return e.response;
      throw e;
    }
  }

  // ---------- Who may do what ----------

  private about(): About {
    return this.one<About>("SELECT * FROM space")!;
  }

  private all(): Member[] {
    return this.exists ? this.sql.exec<Member>("SELECT * FROM members WHERE gone IS NULL ORDER BY owner DESC, joined_at, rowid").toArray() : [];
  }

  /** 404: nobody has heard of the list or of the user in it. 410: the owner has stopped sharing it, or has removed the user. */
  private member(account: string): Member {
    const m = this.exists ? this.one<Member>("SELECT * FROM members WHERE account = ?", account) : null;
    if (!m) throw new Refusal(404, "There is no such list");
    if (m.gone || this.about().closed) throw new Refusal(410, "The list is not shared any more");
    return m;
  }

  private owned(account: string): void {
    if (!this.member(account).owner) throw new Refusal(403, "Only the owner may do this");
  }

  private visit(word: string): void {
    if (!this.exists) throw new Refusal(404, "There is no such list");
    const { closed, open, invite } = this.about();
    if (closed) throw new Refusal(410, "The list is not shared any more");
    if (!open || sha256(word).toString("hex") !== invite) throw new Refusal(403, "The link is off");
  }

  private info(account: string): object {
    const { envelope, sealer, member } = this.member(account), all = this.all(), { epoch, open } = this.about();
    return { key: this.state().key_check, epoch, open: !!open, member, owner: all.find((m) => m.owner)?.member ?? "", members: all.map((m) => m.member), envelope, sealer };
  }

  // ---------- Changes ----------

  /** Does all or nothing, tells everybody, and answers with what the user may know of the list. */
  private async change(request: Request, who: string, act: (body: Record<string, unknown>) => void): Promise<Response> {
    this.allow(who);
    const body = await json(request);
    this.ctx.storage.transactionSync(() => act(body));
    this.exists = true;
    this.spread();
    return Response.json(this.info(who));
  }

  private create(account: string, body: Record<string, unknown>): void {
    const { check, epoch, invite } = key(body), me = mark(body, "member"), rows = first(body);
    if (this.exists) {
      const { key_check, rev } = this.state(), { closed, first } = this.about();
      const mine = this.one("SELECT 1 FROM members WHERE account = ? AND owner", account) !== null;
      if (mine && key_check === check) return;
      // If only the answer to an earlier request was lost, the device does not know that list, and nobody has used it.
      if (!mine || (!closed && (rev > first || this.all().length > 1))) throw new Refusal(409, "There is such a list already");
      this.sql.exec("UPDATE space SET epoch = ?, invite = ?, open = 1, closed = NULL", epoch, invite);
    } else {
      this.begin();
      this.sql.exec(`
        CREATE TABLE space (epoch INTEGER NOT NULL, invite TEXT NOT NULL, open INTEGER NOT NULL DEFAULT 1, closed INTEGER, first INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE members (account TEXT PRIMARY KEY, member TEXT NOT NULL, owner INTEGER NOT NULL, joined_at INTEGER NOT NULL, envelope TEXT, sealer TEXT, gone INTEGER);
      `);
      this.sql.exec("INSERT INTO space (epoch, invite) VALUES (?, ?)", epoch, invite);
    }
    this.empty(check);
    this.sql.exec("INSERT OR REPLACE INTO members (account, member, owner, joined_at) VALUES (?, ?, 1, ?)", account, me, Date.now());
    this.put(account, rows);
    this.sql.exec("UPDATE space SET first = ?", this.state().rev);
  }

  private join(account: string, body: Record<string, unknown>): void {
    const me = mark(body, "member"), rows = first(body);
    this.visit(text(body, "word", 100));
    const known = this.one<Member>("SELECT * FROM members WHERE account = ?", account), now = Date.now();
    if ((!known || known.gone) && this.all().length >= MEMBERS) throw new Refusal(507, "There is no room for more");
    this.sql.exec("INSERT OR REPLACE INTO members (account, member, owner, joined_at) VALUES (?, ?, ?, ?)", account, me, known?.owner ?? 0, known && !known.gone ? known.joined_at : now);
    this.put(account, rows);
  }

  private rekey(account: string, body: Record<string, unknown>): void {
    const { check, epoch, invite } = key(body), rows = first(body), replaces = text(body, "replaces", 100, ""), remove = body.remove ?? [], envelopes = body.envelopes ?? {};
    if (!Array.isArray(remove) || !remove.every((m) => typeof m === "string")) throw new Refusal(422, "remove is wrong");
    if (typeof envelopes !== "object" || !Object.values(envelopes!).every((x) => typeof x === "string" && x.length <= 200)) throw new Refusal(422, "envelopes are wrong");
    this.owned(account);
    const now = this.state().key_check;
    if (now === check) return; // the same request again
    if (now !== replaces) throw new Refusal(409, "The list has another key");
    for (const m of remove as string[]) this.sql.exec("UPDATE members SET gone = ?, envelope = NULL, sealer = NULL WHERE member = ? AND NOT owner AND gone IS NULL", Date.now(), m);
    this.handOver();
    this.sql.exec("UPDATE members SET envelope = NULL, sealer = (SELECT member FROM members WHERE owner) WHERE gone IS NULL");
    for (const [m, envelope] of Object.entries(envelopes as Record<string, string>)) this.sql.exec("UPDATE members SET envelope = ? WHERE member = ? AND gone IS NULL", envelope, m);
    this.sql.exec("UPDATE space SET epoch = ?, invite = ?", epoch, invite);
    this.empty(check);
    this.put(account, rows);
    this.hangUp(); // the old link does not lead here any more
  }

  private open(account: string, on: unknown): void {
    if (typeof on !== "boolean") throw new Refusal(422, "open is wrong");
    this.owned(account);
    this.sql.exec("UPDATE space SET open = ?", on ? 1 : 0);
    if (!on) this.hangUp();
  }

  /** If it is the owner who leaves, nobody shares the list any more. */
  private leave(account: string): void {
    const me = this.exists ? this.one<Member>("SELECT * FROM members WHERE account = ?", account) : null;
    if (!me) return;
    if (!me.owner) {
      this.sql.exec("DELETE FROM members WHERE account = ?", account);
      this.handOver();
      this.ctx.waitUntil(this.say(account, 0));
      this.spread();
    } else if (!this.about().closed) {
      this.ctx.storage.transactionSync(() => {
        this.sql.exec("UPDATE space SET closed = ?, open = 0", Date.now());
        this.sql.exec("UPDATE members SET envelope = NULL, sealer = NULL");
        this.empty(null);
      });
      this.hangUp();
      this.spread();
    }
  }

  /** An account is deleted. Its lists go to the members who have been there for longest. */
  async forgetAccount(account: string): Promise<void> {
    if (!this.exists) return;
    this.sql.exec("DELETE FROM members WHERE account = ?", account);
    const left = this.all();
    if (!left.length) {
      this.hangUp();
      await this.release();
      return await this.end();
    }
    if (!left[0].owner) this.sql.exec("UPDATE members SET owner = 1 WHERE account = ?", left[0].account);
    this.handOver();
    this.ctx.waitUntil(this.sayAll());
  }

  /** The files of those who are not here any more stay and count against the owner. */
  private handOver(): void {
    this.sql.exec("UPDATE needs SET payer = coalesce((SELECT account FROM members WHERE owner), payer) WHERE payer NOT IN (SELECT account FROM members WHERE gone IS NULL)");
  }

  private put(account: string, rows: Sent[]): void {
    const { reply } = this.sync(account, this.state().key_check!, "", rows, false, 0);
    if (Object.keys(reply.rejected).length) throw new Refusal(507, "There is no room for more");
  }

  // ---------- Files ----------

  protected get store(): string {
    return `s:${this.ctx.id.name}`;
  }

  /** Whether the account may see what is in the list */
  has(account: string): boolean {
    return this.exists && !this.about().closed && this.one("SELECT 1 FROM members WHERE account = ? AND gone IS NULL", account) !== null;
  }

  protected later(): void {
    this.wakeLater();
    this.ctx.waitUntil(this.settle());
  }

  protected roomChanged(): void {
    if (this.exists) this.ctx.waitUntil(this.sayAll());
  }

  // ---------- Telling the others ----------

  /**
   * Tells everybody at once. If this object stops in the middle, or an account does not answer, the alarm does it again.
   *
   * The alarm is set in the same moment as the change is stored, so either both happen or none.
   */
  private spread(teller = ""): void {
    const { rev } = this.state();
    this.tell({ rev });
    this.wakeLater();
    this.ctx.waitUntil(this.sayAll(teller));
  }

  private wakeLater(): void {
    if (!this.alarmed) void this.ctx.storage.setAlarm(Date.now() + 30_000);
    this.alarmed = true;
  }

  /** [teller]: the account that has done something of which the phones of the others should hear */
  private async sayAll(teller = ""): Promise<boolean> {
    const rev = this.about().closed ? 0 : this.state().rev;
    const all = this.sql.exec<{ account: string; gone: number | null }>("SELECT account, gone FROM members").toArray();
    return (await Promise.all(all.map((m) => this.say(m.account, m.gone ? 0 : rev, teller !== "" && teller !== m.account)))).every(Boolean);
  }

  private async say(account: string, rev: number, ring = false): Promise<boolean> {
    const used = rev ? this.used(account) : 0, news = `${rev}/${used}`;
    if (this.heard.get(account) === news) return true;
    this.heard.set(account, news);
    let there: DurableObjectStub<Account> | undefined = this.accounts.get(account); // the messages of one stub arrive in their order
    if (!there) this.accounts.set(account, (there = this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(account))));
    try {
      if (!(await there.told(this.ctx.id.name!, rev, used, ring))) await this.forgetAccount(account);
      return true;
    } catch {
      this.accounts.delete(account);
      this.heard.delete(account);
      return false;
    }
  }

  async alarm(): Promise<void> {
    this.alarmed = false;
    if (!this.exists) return;
    const { closed } = this.about();
    if (closed && closed < Date.now() - LONG_AGO) { // whoever has not heard of it by now will not
      await this.release();
      return await this.end();
    }
    const done = (await this.settle()) && (await this.sayAll());
    if (!this.exists || this.alarmed) return;
    if (!done) await this.ctx.storage.setAlarm(Date.now() + 5 * 60_000);
    else if (closed) await this.ctx.storage.setAlarm(closed + LONG_AGO + DAY);
  }

  protected forget(before: number): void {
    this.sql.exec("DELETE FROM members WHERE gone < ?", before);
  }
}

/** The key of the list, as a device names it. Of the word of the link only the hash is kept. */
function key(body: Record<string, unknown>): { check: string; epoch: number; invite: string } {
  if (!Number.isSafeInteger(body.epoch) || (body.epoch as number) < 1) throw new Refusal(422, "epoch is wrong");
  return { check: mark(body, "key"), epoch: body.epoch as number, invite: sha256(mark(body, "word")).toString("hex") };
}

function mark(body: Record<string, unknown>, field: string): string {
  const v = text(body, field, 32);
  if (!/^[0-9a-f]{32}$/.test(v)) throw new Refusal(422, `${field} is wrong`);
  return v;
}

function first(body: Record<string, unknown>): Sent[] {
  const rows = items(body, 100);
  if (!rows.length) throw new Refusal(422, "items are wrong");
  return rows;
}
