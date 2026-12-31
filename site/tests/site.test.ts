/** The page as it is built: addresses, texts, weight, and that what it shows of the app is true */

import assert from "node:assert/strict";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import test from "node:test";
import { Keys, readCode } from "../../web/src/core/keys.ts";
import { THEMES } from "../../web/src/themes.ts";
import type { Links } from "../src/page.ts";
import SEALED from "../src/sealed.json" with { type: "json" };
import TASKS from "../src/tasks.json" with { type: "json" };

const html = readFileSync("dist/index.html", "utf8"), links = JSON.parse(readFileSync("links.json", "utf8")) as Links;
const all = (what: RegExp): string[] => [...html.matchAll(what)].map((m) => m[1]);

test("everything that the page asks for is there", () => {
  const css = readFileSync(`dist/${/href="(style-\w+\.css)"/.exec(html)![1]}`, "utf8");
  const files = [...all(/ (?:src|srcset|href)="([^"#:]+)"/g).flatMap((x) => x.split(", ").map((y) => y.split(" ")[0])), ...[...css.matchAll(/url\("?([^")]+)/g)].map((m) => m[1])];
  assert(files.length > 30);
  for (const f of files) assert(existsSync(`dist/${f}`), f);
  for (const id of all(/ href="#([\w-]+)"/g)) assert(html.includes(` id="${id}"`), id);
  assert(existsSync("dist/card.jpg") && html.includes(`${links.site}/card.jpg`));
});

test("nothing of it is refused by its own policy, and nothing comes from strangers", () => {
  assert.doesNotMatch(html, / style="| on\w+="|<style|<script(?! type="module" src)/);
  const strangers = all(/ (?:src|srcset|action)="(\w+:[^"]+)"/g);
  assert.deepEqual(strangers, []);
  assert.match(readFileSync("dist/_headers", "utf8"), /default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'/);
});

test("pictures have a text or say that they have none, and keep their place", () => {
  for (const [img] of html.matchAll(/<img[^>]+>/g)) assert(/ alt="/.test(img) && / width="\d+" height="\d+"/.test(img), img);
  assert.equal([...html.matchAll(/<h1/g)].length, 1);
});

test("the page is light", () => {
  const size = ["index.html", ...readdirSync("dist").filter((f) => /^(style|main|gabarito)-/.test(f))].reduce((n, f) => n + readFileSync(`dist/${f}`).length, 0);
  assert(size < 160_000, `${size}`);
});

test("what the server has of the list is real: the code on the page opens it", async () => {
  const secret = await readCode(SEALED.code);
  assert(secret, "the code has a mistake");
  const keys = await Keys.fromSecret(secret);
  for (const [i, t] of TASKS.entries()) assert.equal((await keys.open(SEALED.rows[i].id, SEALED.rows[i].data))?.[1].title, t.title);
  assert(html.includes(SEALED.rows[0].data));
});

test("the colors are the ones of the app", () => {
  const css = readFileSync("src/style.css", "utf8");
  for (const [, id, tint] of css.matchAll(/\[data-theme="(\w+)"\] \{ --tint: (#\w+)/g)) assert.equal(THEMES.find((t) => t.id === id)?.tint, tint, id);
  assert(THEMES.filter((t) => t.picture).length === 10 && THEMES.length === 26, "the page says: ten landscapes, sixteen colors");
});

test("the news about a shared list has the words of the app", () => {
  const words = JSON.parse(readFileSync("../design/texts.json", "utf8")) as Record<string, unknown>, all = readFileSync("src/main.ts", "utf8") + html;
  for (const text of ["New task: {0}", "Completed: {0}", "Assigned to you: {0}", "Members: {0}"]) assert(text in words && all.includes(text.replace("{0}", "")), text);
});

test("addresses on the page", () => {
  for (const to of [links.web, `${links.server}/privacy`, `${links.server}/terms`, links.windows, links.android].filter(Boolean)) assert(html.includes(`href="${to}`), to);
  for (const name of ["Mac", "iPhone"] as const) assert.equal(new RegExp(`data-os="${name}"`).test(html), !!links[name.toLowerCase() as "mac"]);
});
