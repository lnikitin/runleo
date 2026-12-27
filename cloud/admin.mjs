#!/usr/bin/env node
// Administration of the public server. The address and the token come from the environment:
//   ASTERLEO_URL=https://api.example.com ADMIN_TOKEN=… node admin.mjs ACTION [NAME] [TIME]
// NAME is an email address or the name of a user with a password. Nobody, this script included, can read the tasks.
const actions = {
  stats: "how many accounts there are",
  add: "NAME    adds a user with a password, for example for the reviewers of the app stores",
  show: "NAME    numbers about an account: devices, encrypted rows and their size",
  disable: "NAME    signs the user out everywhere and does not let them in; the data stays",
  enable: "NAME    lets them in again",
  storage: "NAME MB    room for files of tasks for this account; without a number the usual room",
  delete: "NAME    deletes the account",
  rewind: "NAME TIME    returns an account, or a shared list by its number, to how it was at TIME (2026-12-25T18:00Z), up to 30 days ago",
};
const [action, name, time] = process.argv.slice(2), { ASTERLEO_URL: url, ADMIN_TOKEN: token } = process.env;
if (!(action in actions) || !url || !token || (action !== "stats" && !name)) {
  console.log("ASTERLEO_URL=… ADMIN_TOKEN=… node admin.mjs ACTION\n\n" + Object.entries(actions).map(([k, v]) => `  ${k.padEnd(9)}${v}`).join("\n"));
  process.exit(2);
}
const body = action === "storage" ? { action, name, ...(time ? { mb: Number(time) } : {}) } : { action, name, time };
if (action === "add") {
  const { createInterface } = await import("node:readline/promises");
  const input = createInterface({ input: process.stdin, output: process.stdout });
  body.password = (await input.question("Password (at least 8 characters): ")).trim();
  input.close();
}
const r = await fetch(`${url.replace(/\/+$/, "")}/api/admin`, { method: "POST", body: JSON.stringify(body), headers: { "Content-Type": "application/json", Authorization: `Bearer ${token}` } });
console.log(r.ok ? await r.json() : `Error ${r.status}: ${await r.text()}`);
process.exit(r.ok ? 0 : 1);
