// Compares the rules of sso.ts with those of rust/server/src/sso.rs, which passes the same tests/identities.json.
import { deepStrictEqual } from "node:assert";
import { readFileSync } from "node:fs";
import { type Person, SsoError, identify } from "../src/sso";

const cases = JSON.parse(readFileSync(new URL("../../tests/identities.json", import.meta.url), "utf8"));
for (const c of cases) {
  let result: { person: Person } | { error: string };
  try { result = { person: identify({ name: c.provider, client: "client", tenant: c.tenant }, c.claims, "n") }; } catch (e) {
    if (!(e instanceof SsoError)) throw e;
    result = { error: e.code };
  }
  deepStrictEqual(result, c.person ? { person: c.person } : { error: c.error }, JSON.stringify(c));
}
console.log(`${cases.length} identities`);
