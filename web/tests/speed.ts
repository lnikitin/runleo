/** How fast the web version is with many tasks: node tests/speed.ts [TASKS]. Uses the same tools as walk.ts. */

import { execFileSync, spawn } from "node:child_process";
import { createReadStream, existsSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import { chromium } from "playwright-core";

const count = Number(process.argv[2] ?? 3000), folder = "/tmp/asterleo-speed", SERVER = 18720, PAGE = 18721;
execFileSync("node", ["build.ts"], { env: { ...process.env, ASTERLEO_OUT: folder, ASTERLEO_SERVER: `http://127.0.0.1:${SERVER}` }, stdio: "ignore" });
const server = spawn("python3", ["tests/chaos.py", String(SERVER)], { cwd: "../server", env: { ...process.env, ASTERLEO_WEB_URL: `http://127.0.0.1:${PAGE}` }, stdio: "ignore" });
createServer((q, r) => {
  const path = new URL(q.url!, "http://x").pathname, file = `${folder}${path === "/" ? "/index.html" : path}`;
  if (!existsSync(file)) return void r.writeHead(404).end();
  r.writeHead(200, { ...(JSON.parse(readFileSync(`${folder}/headers.json`, "utf8")) as object), "Content-Type": { html: "text/html", js: "text/javascript", css: "text/css" }[file.split(".").at(-1)!] ?? "" });
  createReadStream(file).pipe(r);
}).listen(PAGE);
while (!(await fetch(`http://127.0.0.1:${SERVER}/api/health`).then((r) => r.ok, () => false))) await new Promise((go) => setTimeout(go, 100));

const browser = await chromium.launch({ executablePath: process.env.ASTERLEO_CHROME }), context = await browser.newContext({ viewport: { width: 1180, height: 760 } }), page = await context.newPage();
try {
  await page.goto(`http://127.0.0.1:${PAGE}`);
  await page.locator("input[name=username]").fill("test");
  await page.locator("input[name=password]").fill("test-password");
  await page.keyboard.press("Enter");
  await page.locator("dialog .main").click();
  // The tasks are pasted into the field one after another, as a user would do it, only faster.
  const adding = await page.evaluate(async (count) => {
    const field = document.querySelector<HTMLInputElement>("#new-task")!, times: number[] = [];
    for (let i = 0; i < count; i++) {
      field.value = `Task number ${i} with a title of a usual length`;
      field.dispatchEvent(new Event("input", { bubbles: true }));
      await new Promise((go) => queueMicrotask(() => setTimeout(go, 0)));
      const begin = performance.now();
      field.form!.requestSubmit();
      await new Promise((go) => setTimeout(go, 0));
      times.push(performance.now() - begin);
    }
    return times;
  }, count);
  const average = (x: number[]): string => (x.reduce((a, b) => a + b, 0) / x.length).toFixed(1);
  console.log(`adding a task: ${average(adding.slice(0, 100))} ms at first, ${average(adding.slice(-100))} ms with ${count} tasks`);
  await page.waitForTimeout(3000);
  for (const what of ["first", "again"]) {
    const begin = Date.now();
    await page.reload();
    await page.locator(".task").first().waitFor();
    console.log(`open ${what}: ${Date.now() - begin} ms`);
    await page.waitForTimeout(1500);
  }
  const click = await page.evaluate(async () => {
    const times: number[] = [];
    for (let i = 0; i < 20; i++) {
      const begin = performance.now();
      document.querySelectorAll<HTMLElement>(".task .check:not(.done)")[5].click();
      await new Promise((go) => requestAnimationFrame(() => setTimeout(go, 0)));
      times.push(performance.now() - begin);
      await new Promise((go) => setTimeout(go, 100));
    }
    return times;
  });
  console.log(`a click on a circle until the next picture: ${average(click)} ms`);
  const session = await context.newCDPSession(page);
  await session.send("HeapProfiler.collectGarbage");
  console.log(`memory of the program: ${(((await session.send("Runtime.getHeapUsage")) as { usedSize: number }).usedSize / 1e6).toFixed(0)} MB`);
} finally {
  await browser.close();
  server.kill();
}
process.exit(0);
