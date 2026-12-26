import { DurableObject } from "cloudflare:workers";
import { scryptSync } from "node:crypto";

type Attempt = [time: number, address: string];
const HOUR = 3600_000;

/**
 * Whose name this is: one object for every "google:ID", "email:ADDRESS" or "user:NAME". There is no central table of users,
 * so sign-in grows with their number like everything else.
 */
export class Name extends DurableObject {
  account(): string | null {
    return this.ctx.storage.kv.get<string>("account") ?? null;
  }

  /** The first one gets it. Returns the account that has the name now. */
  claim(account: string): string {
    const known = this.account();
    if (known) return known;
    this.ctx.storage.kv.put("account", account);
    return account;
  }

  release(account: string): void {
    if (this.account() === account) this.ctx.storage.deleteAll();
  }

  // Protection from guessing a password: at most 10 failures in 15 minutes from one address and 100 in an hour from all of
  // them. An attempt counts from its beginning, so that many at the same moment do not slip through together. The list is
  // stored, because this object is forgotten when nobody needs it, but only for a name that exists.

  private attempts: Attempt[] | undefined;

  private recent(): Attempt[] {
    this.attempts ??= this.ctx.storage.kv.get<Attempt[]>("attempts") ?? [];
    return (this.attempts = this.attempts.filter(([time]) => time > Date.now() - HOUR));
  }

  private keep(attempts: Attempt[]): void {
    this.attempts = attempts;
    if (this.account()) this.ctx.storage.kv.put("attempts", attempts);
  }

  attempt(address: string): boolean {
    const known = this.recent();
    if (known.length >= 100 || known.filter(([time, a]) => a === address && time > Date.now() - HOUR / 4).length >= 10) return false;
    this.keep([...known, [Date.now(), address]]);
    return true;
  }

  succeeded(address: string): void { this.keep(this.recent().filter(([, a]) => a !== address)); }

  /** Takes as long as checking a password, so that nobody can tell which names exist. */
  pretend(password: string): void { scryptSync(password, "nobody", 32); }

  /** For objects that count something. */
  count(change: number): number {
    const n = (this.ctx.storage.kv.get<number>("count") ?? 0) + change;
    if (change) this.ctx.storage.kv.put("count", n);
    return n;
  }

  /** A secret that nobody has to set or know: it seals what is on its way during a sign-in. */
  secret(): Uint8Array {
    let s = this.ctx.storage.kv.get<Uint8Array>("secret");
    if (!s) this.ctx.storage.kv.put("secret", (s = crypto.getRandomValues(new Uint8Array(32))));
    return s;
  }
}
