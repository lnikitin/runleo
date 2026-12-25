import { DurableObject } from "cloudflare:workers";

/**
 * Whose name this is: one object for every "google:ID", "email:ADDRESS" or "user:NAME". There is no central table of users,
 * so sign-in grows with their number like everything else.
 */
export class Name extends DurableObject {
  private failures: number[] = [];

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

  /** Protection from guessing a password: at most 10 failures in 15 minutes. */
  blocked(): boolean {
    this.failures = this.failures.filter((t) => t > Date.now() - 900_000);
    return this.failures.length >= 10;
  }
  fail(): void { this.failures.push(Date.now()); }
  succeed(): void { this.failures = []; }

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
