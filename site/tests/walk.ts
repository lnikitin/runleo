/** Walks through the built page in a real browser: node tests/walk.ts
 *
 * ASTERLEO_BROWSER   chromium (the default), firefox or webkit
 * ASTERLEO_CHROME    the program to start instead of the one that Playwright brings
 * ASTERLEO_SHOTS     a folder for pictures */

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { type BrowserContextOptions, type Page, chromium, firefox, webkit } from "playwright-core";
import { serve } from "./serve.ts";

const kind = process.env.ASTERLEO_BROWSER ?? "chromium", shots = process.env.ASTERLEO_SHOTS, { address, stop } = serve(18792), problems: string[] = [];
const browser = await { chromium, firefox, webkit }[kind]!.launch({ executablePath: process.env.ASTERLEO_CHROME });

async function open(options: BrowserContextOptions, at = "17:48"): Promise<Page> {
  const page = await (await browser.newContext({ timezoneId: "Asia/Manila", ...options })).newPage();
  page.on("pageerror", (e) => problems.push(`${e.stack}`));
  page.on("console", (m) => m.type() === "error" && problems.push(m.text()));
  page.on("requestfailed", (r) => problems.push(`${r.url()} ${r.failure()?.errorText}`));
  await page.goto(`${address}/${at && `?at=${at}`}`);
  if (options.javaScriptEnabled !== false) await page.waitForFunction(() => document.documentElement.classList.contains("ready"));
  return page;
}
const shot = async (page: Page, name: string): Promise<void> => {
  const before = problems.length;
  if (shots) await page.screenshot({ path: `${shots}/${name}.png`, animations: "disabled" });
  problems.length = before; // For a picture Playwright puts a style of its own into the page, and WebKit complains about that.
};
const text = (page: Page, part: string): Promise<string | null> => page.locator(`[data-part=${part}]`).textContent();
const done = (page: Page, where: string): Promise<string[]> => page.locator(`${where} .task.done .title`).allTextContents();

try {
  const page = await open({ viewport: { width: 1440, height: 900 } });

  // The sun, with a finger and with the keys
  assert.deepEqual([await text(page, "clock"), (await done(page, "#top")).length], ["17:48", 5]);
  await page.locator("#sun").focus();
  await page.keyboard.press("Home");
  assert.deepEqual([await text(page, "clock"), await page.locator("#top .phone").getAttribute("data-theme"), (await done(page, "#top")).length], ["6:00", "mountains", 0]);
  await page.keyboard.press("End");
  assert.deepEqual([await text(page, "clock"), await text(page, "who"), (await done(page, "#top")).length], ["0:00", "Drag the moon", 6]);
  const path = (await page.locator(".path").boundingBox())!;
  await page.mouse.move(path.x + path.width - 34, path.y + 60);
  await page.mouse.down();
  await page.mouse.move(path.x + path.width * .4, path.y + 40, { steps: 8 });
  await page.mouse.up();
  assert.match((await text(page, "clock"))!, /^1[23]:/);
  assert.equal(await page.locator("#top .phone").getAttribute("data-theme"), "ocean");
  await page.waitForFunction(() => document.querySelector("[data-part=sky] picture.on")?.getAttribute("data-name") === "ocean");
  await page.locator("#top .task[data-id=parents] .check").click();
  assert((await done(page, "#top")).includes("Call Mom and Dad"), "a task that the visitor ticks off himself");
  await shot(page, "1-top");

  // The morning
  await page.locator("#morning .take").first().click();
  assert(await page.locator("#morning .task[data-id=tickets]").isVisible() && !(await page.locator("#morning .empty").isVisible()));
  for (let n = 3; n--;) await page.locator("#morning .take").first().click();
  assert(await page.getByText("That is plenty for one day.").isVisible());
  await shot(page, "2-morning");

  // A list of two people: what Anna does is news on the other phone, and taking it back is not
  const news = page.locator("[data-part=news] li"), anna = (what: string) => page.locator(`[data-anna=${what}]`);
  assert.deepEqual(await news.allTextContents(), ["Anna · Trip to TashkentNew task: Book the museum"]);
  assert(!(await page.locator("#together .task[data-id=plov]").isVisible()) && !(await page.locator("#together [data-id=suitcase] .face").isVisible()));
  for (const what of ["add", "give", "finish"]) await anna(what).click();
  assert.deepEqual(await news.locator("p").evaluateAll((all) => all.map((p) => p.lastChild!.textContent)), ["Completed: Exchange some money", "Assigned to you: Pack the suitcase", "New task: Find the best plov in town"]);
  assert(await page.locator("#together .task[data-id=plov]").isVisible() && await page.locator("#together [data-id=suitcase] .face").isVisible());
  assert.deepEqual((await done(page, "#together")).sort(), ["Exchange some money", "Renew the passport"]);
  await shot(page, "2a-together");
  for (const what of ["add", "give", "finish"]) await anna(what).click();
  assert.deepEqual([await news.count(), await done(page, "#together"), await page.locator("#together .open .task:visible").count()], [3, ["Renew the passport"], 4]);
  await page.locator("#together .task[data-id=museum] .check").click();
  assert.match((await news.first().textContent())!, /Completed: Book the museum$/);

  // Two devices, with and without a signal
  const rent = "#noon .laptop .task.done[data-id=rent]";
  await page.locator("#noon .phone .task[data-id=rent] .check").click();
  await page.locator(rent).waitFor();
  await page.getByText("Airplane mode on the phone").click();
  await page.locator("#noon .phone .task[data-id=rent] .check").click();
  await page.locator("#noon .phone .task[data-id=slides] .check").click();
  assert.equal(await text(page, "state"), "2 changes are waiting for a signal.");
  await page.waitForTimeout(300);
  assert(await page.locator(rent).count() === 1, "the laptop knows about the change without a signal");
  await shot(page, "3-noon");
  await page.getByText("Airplane mode on the phone").click();
  assert.deepEqual([await page.locator(rent).count(), await page.locator("#noon .laptop .task.done[data-id=slides]").count(), await text(page, "state")], [0, 1, "Both devices are in sync."]);

  // The repeats and the eyes of the server
  await page.getByLabel("On the last day of the month").check();
  assert.match((await text(page, "dates"))!, /^Next: \w{3} \w{3} (28|29|30|31), \w{3} \w{3} (28|29|30|31), \w{3} \w{3} (28|29|30|31)$/);
  await shot(page, "4-evening");
  await page.getByLabel("With the eyes of our server").check();
  assert(await page.locator("[data-part=server]").isVisible());
  await shot(page, "5-night");
  await page.getByLabel("With your eyes").check();
  assert(!(await page.locator("[data-part=server]").isVisible()));

  // Nothing is wider than the screen, and nothing small to hit on a phone
  for (const width of [320, 390, 768, 861, 1024, 1280, 1920]) {
    await page.setViewportSize({ width, height: 844 });
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width, `${width}`);
  }
  await page.context().close();

  const small = await open({ viewport: { width: 390, height: 844 }, hasTouch: true, ...(kind === "firefox" ? {} : { isMobile: true }) });
  assert((await small.locator("[data-part=sun]").boundingBox())!.y < 700, "the sun is below the first screen of a phone");
  await small.locator("[data-anna=add]").tap();
  await small.locator("#together .task[data-id=plov]").waitFor();
  await small.locator("#noon .phone .task[data-id=rent]").tap();
  await small.locator(rent).waitFor();
  await small.locator("#noon .pair").scrollIntoViewIfNeeded();
  await shot(small, "6-phone");
  await small.context().close();

  // Without scripts it is a page to read
  const plain = await open({ javaScriptEnabled: false, viewport: { width: 1280, height: 800 } }, "");
  assert(await plain.locator("h1").isVisible() && await plain.locator("[data-part=sky] img").count() === 1);
  await plain.context().close();

  // Rules of accessibility, on a computer and on a phone, in the evening and at night
  const axe = readFileSync(createRequire(import.meta.url).resolve("axe-core/axe.min.js"), "utf8");
  for (const [width, at] of [[1440, "17:48"], [390, "21:00"]] as const) {
    const p = await open({ viewport: { width, height: 900 }, bypassCSP: true, reducedMotion: "reduce" }, at);
    await p.evaluate(axe);
    const found = await p.evaluate(async () => (await (window as unknown as { axe: { run: () => Promise<{ violations: { id: string; nodes: { html: string; failureSummary: string }[] }[] }> } }).axe.run()).violations.flatMap((v) => v.nodes.map((n) => `${v.id}: ${n.html.slice(0, 140)} ${n.failureSummary}`)));
    assert.deepEqual(found, []);
    await p.context().close();
  }
  assert.deepEqual(problems, []);
  console.log(`${kind}: passed`);
} finally {
  await browser.close();
  stop();
}
