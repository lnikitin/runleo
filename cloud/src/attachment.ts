import { DurableObject } from "cloudflare:workers";
import type { Env } from "./index";

/** Bytes of a file in one part, and how much longer the part is when it is sealed */
export const PART = 1 << 20, SEAL = 29;
/** Files of one entry */
export const MANY = 1000;
const DAY = 24 * 3600_000;
const UNFINISHED = 7 * DAY; // an upload that has not gone on for so long is given up

/** How long a file stays that nobody needs any more */
export const keep = (env: Env): number => Number(env.TEST_KEEP || 30 * DAY);
/** Room for the files of one user and the length of one file, in bytes. Without a bucket there are no files. */
export const limits = (env: Env): { user: number; file: number } => ({ user: env.FILES ? Number(env.ASTERLEO_MAX_FILES_MB || 250) * PART : 0, file: Number(env.ASTERLEO_MAX_FILE_MB || 50) * PART });

type State = {
  /** The account that has added the file */
  owner: string; size: number;
  /** One character for each part: 1 if it is in the bucket */
  have: string;
  /** When the upload last went on */
  at: number;
  /** Accounts ("a:…") and shared lists ("s:…") with entries that need the file: 0, or since when they do not need it any more */
  needs: Record<string, number>;
};

/**
 * A file of a task. The rules are described in rust/server/src/files.rs. The parts are in the bucket; this object knows which of them
 * are there and who needs the file, and it erases them when nobody has needed it for 30 days.
 *
 * Accounts and shared lists tell it what they need after every change, again and again until they have an answer.
 */
export class Attachment extends DurableObject<Env> {
  private file: State | null = null;
  private erasing = false;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    void ctx.blockConcurrencyWhile(async () => { this.file = (await ctx.storage.get<State>("file")) ?? null; });
  }

  private get parts(): number {
    return Math.ceil(this.file!.size / PART);
  }

  private save(): void {
    void this.ctx.storage.put("file", this.file);
    const due = this.due();
    void (due === Infinity ? this.ctx.storage.deleteAlarm() : this.ctx.storage.setAlarm(Math.max(due, Date.now())));
  }

  private due(): number {
    const { needs, at, have } = this.file!, since = Object.values(needs);
    if (since.includes(0)) return Infinity;
    return since.length ? Math.max(...since) + keep(this.env) : at + (have.includes("0") ? UNFINISHED : keep(this.env));
  }

  async alarm(): Promise<void> {
    if (!this.file) return;
    if (this.due() > Date.now()) return this.save();
    await this.erase();
  }

  private async erase(): Promise<void> {
    this.erasing = true;
    try {
      const keys = Array.from({ length: this.parts }, (_, n) => `${this.ctx.id.name}/${n}`);
      while (keys.length) await this.env.FILES!.delete(keys.splice(0, 1000));
      await this.ctx.storage.deleteAlarm();
      await this.ctx.storage.deleteAll();
      this.file = null;
    } finally {
      this.erasing = false;
    }
  }

  // ---------- For whoever sends it ----------

  /** Which parts are here */
  create(owner: string, size: number): string | "taken" | "busy" {
    if (this.erasing) return "busy";
    this.file ??= { owner, size, have: "0".repeat(Math.ceil(size / PART)), at: 0, needs: {} };
    if (this.file.owner !== owner || this.file.size !== size) return "taken";
    this.file.at = Date.now();
    this.save();
    return this.file.have;
  }

  /** How long part [n] has to be, sealed */
  expects(owner: string, n: number): number | null {
    return this.file?.owner === owner && !this.erasing && n < this.parts ? Math.min(this.file.size - n * PART, PART) + SEAL : null;
  }

  arrived(n: number): boolean {
    if (!this.file || this.erasing) return false;
    this.file.have = `${this.file.have.slice(0, n)}1${this.file.have.slice(n + 1)}`;
    this.file.at = Date.now();
    this.save();
    return true;
  }

  /** If it has arrived completely, it goes like the files of a deleted entry: the task may still come back. */
  async giveUp(owner: string): Promise<void> {
    if (this.file?.owner !== owner || Object.keys(this.file.needs).length || this.erasing) return;
    if (this.file.have.includes("0")) return await this.erase();
    this.file.needs[`a:${owner}`] = Date.now();
    this.save();
  }

  // ---------- For whoever needs it ----------

  private async mayEnter(account: string, lately: boolean): Promise<boolean> {
    if (!this.file) return false;
    if (this.file.owner === account) return true;
    const stores = Object.entries(this.file.needs).filter(([, since]) => lately || !since).map(([store]) => store);
    if (stores.includes(`a:${account}`)) return true;
    const lists = stores.filter((s) => s.startsWith("s:")).map((s) => this.env.SPACE.get(this.env.SPACE.idFromName(s.slice(2))).has(account));
    return (await Promise.all(lists)).some(Boolean);
  }

  readable(account: string): Promise<boolean> {
    return this.mayEnter(account, false);
  }

  /** The account or the shared list [store] needs the file, because [account] says so, or it does not need it any more since [gone].
   *  Null if there is no such file for them. */
  async needed(store: string, account: string, gone: number | null): Promise<{ size: number } | null> {
    if (!this.file) return null;
    if (!(store in this.file.needs)) {
      if (gone !== null) return { size: this.file.size };
      if (!(await this.mayEnter(account, true)) || !this.file) return null;
      if (!Object.keys(this.file.needs).length) await this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(this.file.owner)).arrived(this.ctx.id.name!);
    }
    this.file.needs[store] = gone ?? 0;
    this.save();
    return { size: this.file.size };
  }
}
