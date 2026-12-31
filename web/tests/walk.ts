/** Walks through the web version in a real browser against the real server: node tests/walk.ts
 *
 * With the names of parts only these are walked: node tests/walk.ts together
 *
 * ASTERLEO_BROWSER   chromium (the default), firefox or webkit
 * ASTERLEO_CHROME    the program to start instead of the one that Playwright brings
 * ASTERLEO_SHOTS     a folder for pictures */

import assert from "node:assert/strict";
import { type ChildProcess, execFileSync, spawn } from "node:child_process";
import { createReadStream, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { type Socket, connect, createServer as listen } from "node:net";
import { tmpdir } from "node:os";
import { type Browser, type BrowserContext, type Locator, type Page, chromium, firefox, webkit } from "playwright-core";
import { Api } from "../src/core/api.ts";
import { choose, chosen, hide, hides } from "../src/core/choices.ts";
import { today } from "../src/core/day.ts";
import type { KeptKeys } from "../src/core/keys.ts";
import { every } from "../src/core/recurrence.ts";
import { type Safe, type Shelf, Store } from "../src/core/store.ts";
import { Syncer, oneByOne } from "../src/core/sync.ts";
import { setLanguage, tr } from "../src/words.ts";

const kind = process.env.ASTERLEO_BROWSER ?? "chromium", shots = process.env.ASTERLEO_SHOTS, folder = `${tmpdir()}/asterleo-web`;
const SERVER = 18710, LINE = 18715, MICROSOFT = 18711, SSO = 18712, PAGE = 18713, ELSEWHERE = 18716, at = (port: number): string => `http://127.0.0.1:${port}`;
const sleep = (ms: number): Promise<void> => new Promise((go) => setTimeout(go, ms)), running: ChildProcess[] = [], problems: string[] = [];
const chaos = async (query: string): Promise<void> => void (await (await fetch(`${at(SERVER)}/chaos?${query}`)).text());
const ZONE = "Asia/Manila";
let version = "a", down = false;
setLanguage("ru");
process.env.TZ = ZONE; // The browser and the second device have the same day, whatever the clock of this machine

async function until(what: string, done: () => unknown, seconds = 15): Promise<number> {
  const start = performance.now();
  while (!(await done())) {
    assert(performance.now() - start < seconds * 1000, what);
    await sleep(5);
  }
  return Math.round(performance.now() - start);
}

function python(port: number, file: string, env: Record<string, string>): void {
  running.push(spawn(process.env.PYTHON ?? "python3", [`tests/${file}`, String(port)], { cwd: "../server", env: { ...process.env, PORT: String(port), ...env }, stdio: ["ignore", "ignore", "inherit"] }));
}

/** The line between the browser and the server. It can be cut. */
const lines = new Set<Socket>();
function line(from: number, to: number): void {
  listen((a) => {
    if (down) return void a.destroy();
    const b = connect(to, "127.0.0.1");
    for (const [x, y] of [[a, b], [b, a]]) lines.add(x.on("error", () => {}).on("close", () => (lines.delete(x), y.destroy())).pipe(y) && x);
  }).listen(from, "127.0.0.1").unref();
}

async function offline(context: BrowserContext, on: boolean): Promise<void> {
  down = on;
  if (on) lines.forEach((x) => x.destroy());
  if (kind !== "webkit") await context.setOffline(on); // There it stops even what comes from the browser itself.
}

/** What a host for files does, with the headers that the build asks for */
function host(port: number, name: () => string): void {
  const types: Record<string, string> = { html: "text/html", js: "text/javascript", css: "text/css", png: "image/png", webp: "image/webp", webmanifest: "application/manifest+json" };
  createServer((q, r) => {
    if (down) return void q.socket.destroy();
    const path = new URL(q.url!, at(port)).pathname, file = `${folder}/${name()}${path === "/" ? "/index.html" : path}`;
    if (path.includes("..") || !existsSync(file)) return void r.writeHead(404).end();
    r.writeHead(200, { ...(JSON.parse(readFileSync(`${folder}/${name()}/headers.json`, "utf8")) as Record<string, string>), "Strict-Transport-Security": "", "Content-Type": types[file.split(".").at(-1)!] ?? "", "Cache-Control": "no-cache" });
    createReadStream(file).pipe(r);
  }).listen(port, "127.0.0.1").unref();
}

function build(name: string, server: string): void {
  execFileSync("node", ["build.ts"], { env: { ...process.env, ASTERLEO_OUT: `${folder}/${name}`, ASTERLEO_SERVER: server, ASTERLEO_MICROSOFT: at(MICROSOFT) }, stdio: "inherit" });
}

/** Another device of the user */
class Phone {
  syncer!: Syncer;
  static async open(name: string, code: string): Promise<Phone> {
    const phone = new Phone(), gate = oneByOne(), keys = new Map<string, KeptKeys | null>(), codes = new Map<string, string | null>();
    let file: { stamp: number; text: string } | null = null;
    const shelf: Shelf = { lock: oneByOne(), read: async () => file, write: async (stamp, text) => void (file = { stamp, text }) };
    const safe: Safe = { token: null, setToken(t) { (this as { token: string | null }).token = t; }, keys: (a) => keys.get(a) ?? null, setKeys: (a, k) => void keys.set(a, k), code: (a) => codes.get(a) ?? null, setCode: (a, c) => void codes.set(a, c) };
    phone.syncer = new Syncer(await Store.open(shelf), safe, gate);
    phone.syncer.signIn(await new Api(at(SERVER)).login(name, "test-password", "phone"));
    assert.equal(await phone.syncer.unlock(code), true);
    await phone.sync();
    return phone;
  }
  get db() { return this.syncer.store.db; }
  sync(): Promise<unknown> { return this.syncer.sync(); }
  async edit(body: (db: Phone["db"]) => void): Promise<void> {
    this.syncer.store.edit(body);
    await this.sync();
  }
  task(title: string) { return this.db.tasks.find((t) => t.title === title); }
}

/** How long it takes until the phone knows something */
const reaches = (what: string, done: () => unknown, seconds = 15): Promise<number> => until(what, async () => {
  await phone.sync();
  return (await done()) || void (await sleep(60)); // The server limits how often one may ask.
}, seconds);

/** The account from the design drafts */
function fill(db: Phone["db"]): void {
  const now = today(), [trip, islands, work] = ["Поездка в Ташкент", "Отпуск на островах", "Работа"].map((n) => db.addList(n, null)), own = db.addGroup("Личное");
  const [home, sport, shopping] = ["Дом", "Тренировки", "Покупки"].map((n) => db.addList(n, own));
  for (const [list, theme] of [[trip, "uzbekistan"], [islands, "philippines"], [work, "city"], [home, "autumn"], [sport, "forest"], [shopping, "pink"], [db.defaultList!.id, "ocean"]]) db.setTheme(`list:${list}`, theme);
  db.setTheme("myday", "mountains");
  const plain = { list: null as string | null, important: false, myDay: false, due: null as number | null, reminder: null as number | null, rule: null as ReturnType<typeof every> | null };
  const add = (title: string, more: Partial<typeof plain>): string => db.addTask({ title, ...plain, ...more })!;
  add("Собрать чемодан 🧳", { list: trip });
  add("Обменять деньги", { list: trip, due: now + 3 });
  add("Купить билеты в Ташкент", { list: trip, myDay: true });
  add("Регистрация на рейс", { list: trip, important: true, due: now + 4, reminder: new Date().setHours(9, 30, 0, 0) + 4 * 86_400_000 });
  for (const title of ["Продлить паспорт", "Выбрать даты"]) db.setDone(add(title, { list: trip }), true);
  add("Забронировать билеты в музей", { list: islands, due: now + 6 });
  db.edit("tasks", add("Оплатить аренду", { list: home, myDay: true, due: now - 1, rule: every("monthly") }), { note: "Квитанция приходит на почту" });
  add("Генеральная уборка", { list: home, due: now + 1, rule: every("weekly", 2) });
  add("Собрать сумку на тренировку", { list: sport });
  add("Выбрать подарки", { list: shopping, due: now + 1 });
  add("Забрать посылку", { due: now });
  db.setDone(add("Записаться к врачу", { myDay: true }), true);
  const talk = add("Подготовить презентацию", { list: work, important: true, myDay: true, due: now });
  db.edit("tasks", talk, { note: "Начать с выводов, таблицы убрать в приложение. Уложиться в 10 слайдов." });
  db.edit("steps", db.addStep("Собрать цифры за квартал", talk)!, { is_completed: true });
  db.addStep("Сделать слайды", talk);
}

class Walk {
  page!: Page;
  readonly context: BrowserContext;
  readonly name: string;
  constructor(context: BrowserContext, name: string) { [this.context, this.name] = [context, name]; }

  static async open(browser: Browser, name: string, address: string, options: Parameters<Browser["newContext"]>[0] = {}): Promise<Walk> {
    const w = new Walk(await browser.newContext({ ...(kind === "chromium" ? { permissions: ["notifications"] } : {}), locale: "ru-RU", timezoneId: ZONE, viewport: { width: 1180, height: 760 }, ...options }), name);
    w.page = await w.window(address);
    return w;
  }

  async window(address: string, again = true): Promise<Page> {
    const page = await this.context.newPage();
    page.on("pageerror", (e) => problems.push(`${this.name}: ${e.stack ?? e.message}`));
    // Only the engine of Safari complains about the style that Playwright adds for a picture.
    page.on("console", (m) => { if (m.type() === "error" && !/Failed to load resource|ERR_|NetworkError|Cross-Origin Request|access control|due to|interactive-widget|because its hash/.test(m.text())) problems.push(`${this.name}: ${m.text()}`); });
    page.on("response", (r) => { if (r.status() >= 400 && ![409, 429].includes(r.status()) && !(["moved", "google"].includes(this.name) && r.status() === 410) && !(this.name.startsWith("visitor") && [403, 410].includes(r.status()))) problems.push(`${this.name}: ${r.status()} ${r.url()}`); });
    page.setDefaultTimeout(15_000);
    // What a person sees counts, and every caller waits for that: Firefox once did not report the end of loading.
    // Now and then it does not even begin, and such a page stays as it is: a new one takes its place, and the warning says how often.
    const begun = await page.goto(address, { waitUntil: "commit" }).then(() => true, (e) => {
      console.log(`::warning title=The page has not begun to load::${this.name}: ${String(e).split("\n")[0]}`);
      return false;
    });
    if (!begun) {
      assert(again, `${address} does not load`);
      await page.close();
      return this.window(address, false);
    }
    return page;
  }

  async shot(name: string): Promise<void> {
    if (!shots) return;
    await sleep(250);
    await this.page.screenshot({ path: `${shots}/${name}.png` });
  }
  button(name: string | RegExp): Locator { return this.page.getByRole("button", { name, exact: true }); }
  async click(name: string | RegExp): Promise<void> { await this.button(name).last().click(); }
  item(name: string): Locator { return this.page.getByRole("menuitem", { name }); }
  task(title: string): Locator { return this.page.locator(".tasks .task", { has: this.page.getByText(title, { exact: true }) }); }
  text(text: string): Locator { return this.page.getByText(text, { exact: true }).first(); }
}

async function main(): Promise<void> {
  mkdirSync(folder, { recursive: true });
  if (shots) mkdirSync(shots, { recursive: true });
  build("a", at(LINE));
  build("sso", ""); // for the server that has the web version itself
  python(SERVER, "chaos.py", { ASTERLEO_WEB_URL: at(PAGE), MICROSOFT_IMPORT_CLIENT_ID: "test-client" });
  python(MICROSOFT, "fake_microsoft.py", {});
  python(SSO, "fake_sso_server.py", { ASTERLEO_WEB_FILES: `${folder}/sso`, ALL_BUTTONS: "1", ASTERLEO_DB: `${folder}/sso-${Date.now()}.db` });
  line(LINE, SERVER);
  line(ELSEWHERE, SERVER);
  host(PAGE, () => version);
  for (const port of [SERVER, SSO]) await until(`The server ${port} does not start`, () => fetch(`${at(port)}/api/health`).then((r) => r.ok, () => false), 30);

  const engine = { chromium, firefox, webkit }[kind]!;
  // The whole Chromium and not only what is enough for pages: the other one has no notifications.
  const browser = await engine.launch({ executablePath: process.env.ASTERLEO_CHROME, ...(kind === "chromium" && !process.env.ASTERLEO_CHROME ? { channel: "chromium" } : {}), args: kind === "chromium" ? ["--force-color-profile=srgb"] : [], env: { ...process.env, LC_ALL: "C.UTF-8" } }); // names of files
  try {
    const only = process.argv.slice(2);
    for (const part of [google, desktop, small, files, together, moved, attacked].filter((p) => !only.length || only.includes(p.name))) {
      const begin = performance.now();
      await part(browser);
      console.log(`${kind}: ${part.name} in ${((performance.now() - begin) / 1000).toFixed(1)} s`);
    }
    assert.deepEqual(problems, []);
  } catch (e) {
    let n = 0;
    for (const c of browser.contexts()) for (const p of c.pages()) if (shots) await p.screenshot({ path: `${shots}/failure-${n++}.png` }).catch(() => {});
    console.log(problems.join("\n"));
    throw e;
  } finally {
    await browser.close();
  }
}

/** The web version on an own server, and signing in with a page of Google that takes its place for a moment */
async function google(browser: Browser): Promise<void> {
  const w = await Walk.open(browser, "google", `${at(SSO)}/app/`, { serviceWorkers: "block" }); // otherwise Safari does not let the test answer below
  await w.button(tr("Continue with Google")).waitFor();
  await w.shot("01-sign-in");
  await w.click(tr("Continue with Google"));
  await w.text(tr("Save your recovery code")).waitFor();
  assert.equal(new URL(w.page.url()).search, "", "the one-time code stays in the address");
  await w.click(tr("I have saved the code"));
  await w.text(tr("Plan your day")).waitFor();
  // The page comes from the user's own server, so it can say where the other one is.
  await w.page.route("**/api/sync", (r) => r.fulfill({ status: 410, json: { detail: "The server has moved", moved: "https://todo.example.com" } }));
  await w.page.locator("#new-task").fill("Полить цветы");
  await w.page.keyboard.press("Enter");
  await w.page.getByText(tr("The server is now at another address: {0}", "https://todo.example.com")).waitFor();
  await w.shot("01-moved");
  await w.context.close();
}

/** The server has another address: the next version of the page knows it, and a page that comes from the server itself says so. */
async function moved(browser: Browser): Promise<void> {
  const name = `n${Date.now() % 1_000_000_000}`, asked = new Set<string>();
  await chaos(`rate=0&user=${name}`);
  const before = version;
  version = "a";
  const w = await Walk.open(browser, "moved", at(PAGE)), { page } = w;
  await page.getByPlaceholder(tr("Username")).fill(name);
  await page.getByPlaceholder(tr("Password")).fill("test-password");
  await page.keyboard.press("Enter");
  await w.text(tr("Save your recovery code")).waitFor();
  const code = (await page.locator("output").textContent())!;
  await w.click(tr("I have saved the code"));
  await page.locator("#new-task").fill("Полить цветы");
  await page.keyboard.press("Enter");
  const tablet = await Phone.open(name, code);
  await until("The task does not arrive", async () => (await tablet.sync(), await sleep(60), tablet.task("Полить цветы")));

  // Another device has a newer app.
  const keys = tablet.syncer.keys()!, row = Date.now().toString(16).padStart(32, "0"), api = new Api(at(SERVER)), token = tablet.syncer.safe.token!;
  await api.call("sync", { protocol: 3, key: keys.check, cursor: "", items: [{ id: row, rev: 0, data: `Ag${"A".repeat(82)}` }] }, { token });
  await page.getByText(tr("Some tasks were changed in a newer version of Asterleo. Update the app to see the changes.")).waitFor();
  await w.shot("60-behind");
  const { items } = await api.call("sync", { protocol: 3, key: keys.check, cursor: "", items: [] }, { token }), rev = (items as { id: string; rev: number }[]).find((x) => x.id === row)!.rev;
  await api.call("sync", { protocol: 3, key: keys.check, cursor: "", items: [{ id: row, rev, data: "AQ==" }] }, { token });
  await page.getByText(tr("Some tasks were changed in a newer version of Asterleo. Update the app to see the changes.")).waitFor({ state: "detached" });

  // This page was made for a public service: it believes no address that a server names.
  await chaos(`set=ASTERLEO_MOVED:${encodeURIComponent("https://todo.example.com")}`);
  await page.locator("#new-task").fill("Купить хлеб");
  await page.keyboard.press("Enter");
  await page.getByText(tr("Update the app to keep syncing")).waitFor();
  assert.equal(await page.getByText("todo.example.com").count(), 0);
  await w.shot("61-outdated");
  await chaos("set=ASTERLEO_MOVED:");
  page.on("request", (r) => asked.add(new URL(r.url()).port));
  build("elsewhere", at(ELSEWHERE));
  version = "elsewhere";
  await page.evaluate(() => navigator.serviceWorker.getRegistration().then((r) => r!.update()).then(() => undefined));
  await page.getByText(tr("A new version is ready")).click();
  await until("The new version does not talk to the new server", () => asked.has(`${ELSEWHERE}`));
  asked.clear();
  await until("The task does not arrive", async () => (await tablet.sync(), await sleep(60), tablet.task("Купить хлеб")));
  await tablet.edit((db) => void db.addTask({ title: "С планшета", myDay: true }));
  await w.task("С планшета").waitFor();
  await page.locator("#new-task").fill("Всё на месте");
  await page.keyboard.press("Enter");
  await until("The task does not arrive", async () => (await tablet.sync(), await sleep(60), tablet.task("Всё на месте")));
  assert.deepEqual([...asked], [`${ELSEWHERE}`]);
  await w.shot("62-moved");
  await w.context.close();
  version = before;
}

const user = `w${Date.now() % 1_000_000_000}`;
let phone: Phone, code = "";

async function desktop(browser: Browser): Promise<void> {
  await chaos(`rate=0&user=${user}`);
  const w = await Walk.open(browser, "desktop", at(PAGE)), { page } = w;

  // Signing in, the recovery code
  await page.getByPlaceholder(tr("Username")).fill(user);
  await page.getByPlaceholder(tr("Password")).fill("test-password");
  await w.shot("02-password");
  await page.keyboard.press("Enter");
  await w.text(tr("Save your recovery code")).waitFor();
  code = (await page.locator("output").textContent())!;
  assert.match(code, /^([0-9A-Z]{4}-){6}[0-9A-Z]{4}$/);
  await w.shot("03-code");
  await page.keyboard.press("Escape");
  await w.click(tr("I have saved the code"));
  await w.text(tr("Plan your day")).waitFor();
  await w.shot("04-empty");
  phone = await Phone.open(user, code);
  await phone.edit(fill);
  await w.task("Подготовить презентацию").waitFor();
  await sleep(700);
  await w.shot("05-my-day");

  // How fast a change of another device is on the screen, and the other way round
  const times: number[] = [], back: number[] = [];
  for (let i = 0; i < 10; i++) {
    await page.evaluate((title) => {
      const look = globalThis as unknown as { seen: Promise<number> };
      look.seen = new Promise((done) => new MutationObserver((_, o) => { if (document.body.innerText.includes(title)) (o.disconnect(), done(Date.now())); }).observe(document.body, { childList: true, subtree: true, characterData: true }));
    }, `Билеты ${i}`);
    const id = phone.db.tasks.find((t) => t.title.startsWith("Билеты") || t.title === "Купить билеты в Ташкент")!.id, begin = Date.now();
    await phone.edit((db) => db.edit("tasks", id, { title: `Билеты ${i}` }));
    times.push((await page.evaluate(() => (globalThis as unknown as { seen: Promise<number> }).seen)) - begin);
  }
  await phone.edit((db) => db.edit("tasks", phone.task("Билеты 9")!.id, { title: "Купить билеты в Ташкент" }));
  console.log(`another device is on the screen after ${times.sort((a, b) => a - b)[5]} ms, at most ${times.at(-1)} ms`);

  // A new task with the keyboard
  await page.keyboard.press("n");
  await page.keyboard.type("Позвонить маме");
  await page.getByRole("button", { name: tr("Due date") }).click();
  await w.shot("06-new-task");
  await w.item(tr("Tomorrow")).click();
  await page.getByRole("button", { name: tr("Repeat"), exact: true }).click();
  await w.item(tr("Weekly")).click();
  await page.locator("#new-task").press("Enter");
  back.push(await reaches("The new task does not reach the phone", () => phone.task("Позвонить маме")));
  assert.equal(phone.task("Позвонить маме")!.due, today() + 1);
  assert.equal(phone.task("Позвонить маме")!.rule?.frequency, "weekly");
  await page.keyboard.press("Escape");
  await w.task("Позвонить маме").getByRole("checkbox").click();
  back.push(await reaches("The phone does not see that the task is done", () => phone.db.tasks.filter((t) => t.title === "Позвонить маме").map((t) => t.isDone).sort().join() === "false,true")); // and there is the next one
  console.log(`an edit is on the phone after ${back} ms`);

  const finished = page.locator(".tasks .task", { has: page.getByRole("checkbox", { checked: true }) }).locator(".title");
  assert.deepEqual(await finished.evaluateAll((all) => all.map((x) => getComputedStyle(x).textDecorationLine)), ["line-through", "line-through"]);
  await w.shot("06b-done");
  // Details: steps, a note, dates
  await w.task("Подготовить презентацию").click();
  await page.locator(".details").waitFor();
  await page.locator(".new-step input").fill("Отправить коллегам");
  await page.keyboard.press("Enter");
  await w.shot("07-details");
  const title = page.locator(".details textarea.title");
  await title.fill("Подготовить презентацию к среде");
  await reaches("The title does not reach the phone", () => phone.task("Подготовить презентацию к среде"));
  // The other device writes into the same note while the user is writing.
  const talk = phone.task("Подготовить презентацию к среде")!.id, note = page.locator(".details .rich .text");
  await phone.edit((db) => db.edit("tasks", talk, { note: "Начать с выводов.\n\nУложиться в 10 слайдов." }));
  await until("The note does not change", async () => (await note.innerText()).startsWith("Начать с выводов.\n"));
  await note.click();
  await page.keyboard.press("Control+End");
  await page.keyboard.type(" Показать Анне.", { delay: 15 });
  await phone.edit((db) => db.edit("tasks", talk, { note: `Важно!\n${phone.db.task(talk)!.note}` }));
  await reaches("Both changes of the note are not there", async () => /^Важно!\n[^]* Показать Анне\.$/.test(phone.db.task(talk)!.note) && (await note.innerText()).replaceAll("\n\n\n", "\n\n").trim() === phone.db.task(talk)!.note.trim());
  await title.fill("Подготовить презентацию");
  await page.locator(".details").getByRole("button", { name: /Повтор/ }).first().click();
  await w.item(tr("Custom")).click();
  await w.text(tr("Repeat every")).waitFor();
  await w.shot("08-repeat");
  await page.keyboard.press("Escape");
  await page.locator(".details").getByRole("button", { name: /Напомин/ }).first().click();
  await w.shot("09-reminder-menu");
  await w.item(tr("Pick a date and time")).click();
  await w.shot("10-calendar");
  await page.keyboard.press("Escape");
  await page.locator("body").press("Escape");

  // What looks like a page inside a task is only text.
  const evil = '<img src=x onerror="document.title=`hacked`"><script>document.title="hacked"</script>', before = await page.title();
  await phone.edit((db) => { for (const t of [evil, "javascript:alert(1)"]) db.edit("tasks", db.addTask({ title: t, list: null, important: false, myDay: true, due: null, reminder: null, rule: null })!, { note: evil }); });
  await w.task(evil).click();
  await until("The note is not there", async () => (await page.locator(".details .rich .text").innerText()).trim() === evil);
  assert.deepEqual([await page.title(), await page.locator(".tasks img, .details img, #root script").count()], [before, 0]);
  await phone.edit((db) => { for (const t of db.tasks.filter((x) => x.title === evil || x.title.startsWith("javascript"))) db.edit("tasks", t.id, { deleted: true }); });
  await w.task(evil).waitFor({ state: "detached" });

  // Lists, search, themes
  await page.keyboard.press("3");
  await w.shot("11-planned");
  await page.getByRole("link", { name: /Поездка в Ташкент/ }).click();
  await w.shot("12-list");
  await w.task("Обменять деньги").click({ button: "right" });
  await w.shot("13-menu");
  await page.keyboard.press("Escape");
  const [from, to] = [w.task("Собрать чемодан 🧳"), w.task("Регистрация на рейс")].map((x) => x.boundingBox()), [a, b] = [(await from)!, (await to)!];
  await page.mouse.move(a.x + 200, a.y + 20);
  await page.mouse.down();
  await page.mouse.move(a.x + 200, a.y - 20, { steps: 4 });
  await page.mouse.move(b.x + 200, b.y + 6, { steps: 8 });
  await w.shot("14-drag");
  await page.mouse.up();
  assert.match((await page.locator(".tasks .task").first().textContent())!, /Собрать чемодан/);
  await page.keyboard.press("/");
  await page.keyboard.type("билет");
  await w.task("Забронировать билеты в музей").waitFor();
  await w.shot("15-search");
  await page.keyboard.press("Escape");
  await w.click(tr("Theme"));
  await w.shot("16-themes");
  await page.getByRole("button", { name: tr("Autumn") }).or(page.locator(".picture").nth(3)).first().click();
  await page.keyboard.press("Escape");
  await page.getByRole("link", { name: /Мой день/ }).click();
  await w.click(tr("Suggestions"));
  await w.shot("17-suggestions");
  await page.keyboard.press("Escape");
  await w.click(tr("Settings"));
  await w.shot("18-settings");
  await page.keyboard.press("Escape");

  await likeToDo(w);

  // Import: the page of Microsoft takes the place of this one
  await w.click(tr("Settings"));
  await w.click(tr("Import"));
  await w.shot("19-import");
  await w.click(tr("Continue with Microsoft"));
  await w.text(tr("Import finished")).waitFor({ timeout: 40_000 });
  await w.shot("20-imported");
  await w.text(tr("Files added: {0}", 3)).waitFor();
  await w.click(tr("Done"));
  await reaches("The imported tasks do not reach the phone", () => phone.db.tasks.length > 200, 30);
  await reaches("The imported files do not reach the phone", () => phone.db.tasks.some((t) => t.files.length === 3), 30);

  // The program is there without a connection, and what is done then is not lost.
  await page.evaluate(() => navigator.serviceWorker.ready.then(() => undefined));
  await offline(w.context, true);
  const second = await w.window(at(PAGE));
  await second.locator(".tasks .task").first().waitFor();
  await second.locator("#new-task").fill("Без связи");
  await second.keyboard.press("Enter");
  await page.locator(".tasks .task", { hasText: "Без связи" }).waitFor(); // in the first window as well
  await second.getByText(tr("Cannot reach the server")).waitFor({ timeout: 15_000 });
  await second.close();
  await offline(w.context, false);
  const time = await reaches("What was done offline does not reach the phone", () => phone.task("Без связи"), 30);
  console.log(`back online: sent after ${time} ms`);

  // Two windows: each sees at once what the other one does.
  const other = await w.window(at(PAGE));
  await other.locator(".tasks .task", { hasText: "Без связи" }).click();
  await other.locator(".details textarea.title").fill("Снова на связи");
  await page.locator(".tasks .task", { hasText: "Снова на связи" }).waitFor();
  await page.locator(".tasks .task", { hasText: "Снова на связи" }).getByRole("checkbox").click();
  await other.locator(".details .check.done").first().waitFor();
  await reaches("A change of the second window does not reach the phone", () => phone.task("Снова на связи")?.isDone);
  await other.close();

  // A new version is offered and takes over as a whole.
  build("b", at(LINE));
  const page2 = `${folder}/b/index.html`, sw = `${folder}/b/sw.js`;
  writeFileSync(page2, readFileSync(page2, "utf8").replace(/(asterleo-version" content=")[^"]*/, "$19.9.9"));
  const { createHash } = await import("node:crypto"), sum = `sha384-${createHash("sha384").update(readFileSync(page2)).digest("base64")}`;
  writeFileSync(sw, readFileSync(sw, "utf8").replace(/("\.\/":\s*")sha384-[^"]*/, `$1${sum}`).replace(/"[0-9a-f]{12}"/, '"0123456789ab"').replace(/asterleo-[0-9a-f]{12}/, "asterleo-0123456789ab"));
  version = "b";
  await page.evaluate(() => navigator.serviceWorker.getRegistration().then((r) => r!.update()).then(() => undefined));
  await page.getByText(tr("A new version is ready")).waitFor();
  await page.getByText(tr("A new version is ready")).click();
  await page.waitForFunction(() => document.querySelector<HTMLMetaElement>('meta[name="asterleo-version"]')?.content === "9.9.9");
  await w.task("Подготовить презентацию").waitFor();

  // What the browser keeps can be read by nobody without the keys, and the keys do not come out.
  const kept = await page.evaluate(async () => {
    const db = await new Promise<IDBDatabase>((done) => { const r = indexedDB.open("asterleo"); r.onsuccess = () => done(r.result); });
    const all = (store: string) => new Promise<unknown[]>((done) => { const r = db.transaction(store).objectStore(store).getAll(); r.onsuccess = () => done(r.result as unknown[]); });
    const [file] = (await all("file")) as { data: ArrayBuffer }[], text = new TextDecoder("utf-8", { fatal: false }).decode(file.data), found: string[] = [];
    let out = 0, keys = 0;
    const look = async (x: unknown): Promise<void> => {
      if (x instanceof CryptoKey) {
        keys++;
        await crypto.subtle.exportKey("raw", x).then(() => out++, () => {});
      } else if (typeof x === "string") found.push(x);
      else if (x && typeof x === "object") for (const y of Object.values(x)) await look(y);
    };
    for (const x of await all("safe")) await look(x);
    db.close();
    return { readable: text.includes("title") || text.includes("Подготовить"), out, keys, found, storage: localStorage.length + sessionStorage.length };
  });
  assert.deepEqual({ ...kept, found: kept.found.some((x) => x.replaceAll("-", "") === code.replaceAll("-", "")), storage: kept.storage }, { readable: false, out: 0, keys: kept.keys, found: false, storage: 0 });
  assert(kept.keys >= 3, `${kept.keys} keys`);

  // Signing out leaves nothing.
  await w.click(tr("Settings"));
  await w.click(tr("Sign out"));
  await w.shot("21-sign-out");
  await w.click(tr("Sign out"));
  await page.getByPlaceholder(tr("Username")).waitFor();
  await w.context.close();
}

/** Notes with formatting, several tasks at once, categories and the settings */
async function likeToDo(w: Walk): Promise<void> {
  const { page } = w, note = page.locator(".details .rich .text"), noteOf = (title: string): string => phone.task(title)?.note ?? "", mod = "Control";
  await phone.edit((db) => ["Первая", "Вторая", "Третья", "Четвёртая"].reverse().forEach((title) => db.addTask({ title, list: db.lists.find((l) => l.name === "Работа")!.id })));
  await page.getByRole("link", { name: /Работа/ }).click();
  await w.task("Первая").click();
  await note.click();
  await page.keyboard.type("План на ");
  await page.keyboard.press(`${mod}+b`);
  await page.keyboard.type("неделю");
  await page.keyboard.press(`${mod}+b`);
  await page.keyboard.type(", см. https://example.com/a_b");
  await page.keyboard.press("Enter");
  await page.keyboard.type("- хлеб");
  await page.keyboard.press("Enter");
  await page.keyboard.type("2 * 3 *шт*");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Tab");
  await page.keyboard.type("внутри");
  await w.shot("22-note");
  await reaches("The note with formatting does not reach the phone", () => noteOf("Первая") === "План на **неделю**, см. https://example.com/a_b\n- хлеб\n- 2 \u2060* 3 \u2060*шт\u2060*\n  - внутри").catch(async (e) => {
    throw new Error(`${e.message}: ${JSON.stringify([noteOf("Первая"), await note.innerHTML()])}`);
  });
  // A heading and a link
  await note.press("Control+Home");
  await page.locator(".tools").getByRole("button", { name: tr("Text style") }).click();
  await page.getByRole("menuitem", { name: tr("Heading"), exact: true }).click();
  await reaches("The heading does not reach the phone", () => noteOf("Первая").startsWith("# План на **неделю**"));
  await note.locator("li").first().selectText();
  await page.locator(".tools").getByRole("button", { name: tr("Link") }).click();
  await page.locator("dialog input").fill("example.com/bread");
  await page.keyboard.press("Enter");
  await reaches("The link does not reach the phone", () => noteOf("Первая").includes("- [хлеб](https://example.com/bread)"));
  await note.press("Escape");
  await until("The address is no link", async () => (await note.locator("a").count()) === 2);
  // An address that is changed leads to the new one.
  await note.locator("a.bare").evaluate((a) => (a.closest<HTMLElement>("[contenteditable]")!.focus(), getSelection()!.collapse(a.firstChild, 15)));
  await page.keyboard.type("s");
  await reaches("The changed address does not reach the phone", () => noteOf("Первая").split("\n")[0].endsWith("https://examples.com/a_b"));
  await note.press("Escape");
  await w.shot("23-note-formatted");
  // The other device changes the formatting.
  await phone.edit((db) => db.setNote(phone.task("Первая")!.id, "1. *раз*\n2. __два__\n## Итог", noteOf("Первая")));
  await until("The new formatting is not there", async () => (await note.locator("ol > li").count()) === 2 && (await note.locator("h2").innerText()) === "Итог" && (await note.locator("li u").innerText()) === "два");
  await page.keyboard.press("Escape");

  // Several tasks
  await w.task("Первая").click({ modifiers: [mod] });
  await w.task("Третья").click({ modifiers: ["Shift"] });
  await w.text(tr("Selected: {0}", 3)).waitFor();
  await w.shot("24-selection");
  const bar = page.locator(".selection");
  await bar.getByRole("button", { name: tr("Mark as important") }).click();
  await bar.getByRole("button", { name: tr("Categories") }).click();
  await w.item(tr("New category")).click();
  await page.locator("dialog input").fill("Дача");
  await page.keyboard.press("Enter");
  await bar.getByRole("button", { name: tr("Due date") }).click();
  await w.item(tr("Tomorrow")).click();
  const three = ["Первая", "Вторая", "Третья"];
  await reaches("The changes of several tasks do not reach the phone", () => three.every((t) => ((x) => x?.isImportant && x.due === today() + 1 && x.categories.join() === "Дача")(phone.task(t))) && !phone.task("Четвёртая")!.isImportant);
  await page.keyboard.press("Escape");
  await bar.waitFor({ state: "detached" });
  await w.task("Вторая").locator(".category").waitFor();
  await w.shot("25-categories");
  await w.task("Вторая").click({ button: "right" });
  await w.item(tr("Select tasks")).click();
  await w.task("Третья").click();
  await bar.getByRole("button", { name: tr("Delete") }).click();
  await w.shot("26-delete-tasks");
  await page.locator("dialog").getByRole("button", { name: tr("Delete") }).click();
  await reaches("The deleted tasks are still on the phone", () => !phone.task("Вторая") && !phone.task("Третья"));

  // The settings are the same on the phone.
  await w.click(tr("Settings"));
  const change = (title: string) => page.getByRole("switch", { name: title }).click();
  await change(tr("Add new tasks on top"));
  await change(tr("Confirm before deleting"));
  await change(tr("Show tasks due today in My Day"));
  await change(tr("Completed"));
  await w.shot("27-settings");
  await reaches("The settings do not reach the phone", () => chosen(phone.db, "new_below") && !chosen(phone.db, "ask_before_deleting") && chosen(phone.db, "due_in_my_day") && hides(phone.db, "completed"));
  await page.keyboard.press("Escape");
  assert.equal(await page.locator(".sidebar").getByRole("link", { name: new RegExp(tr("Completed")) }).count(), 0);
  await page.locator("#new-task").fill("Пятая");
  await page.keyboard.press("Enter");
  await until("The new task is not the last one", async () => (await page.locator(".tasks .task .title").allTextContents()).at(-1) === "Пятая");
  await w.task("Пятая").locator(".open").press("Delete");
  await w.click(tr("Undo"));
  await w.task("Пятая").waitFor();
  await page.getByRole("link", { name: /Мой день/ }).click();
  await w.task("Забрать посылку").waitFor(); // it is due today
  await phone.edit((db) => (choose(db, "new_below", false), choose(db, "due_in_my_day", false), hide(db, "completed", false)));
  await w.task("Забрать посылку").waitFor({ state: "detached" });

  // Another program shares a page with the installed one.
  const other = await w.window(`${at(PAGE)}/?st=${encodeURIComponent("Рецепт")}&su=${encodeURIComponent("https://example.com/soup")}`);
  await other.locator("dialog input").waitFor();
  if (shots) await other.screenshot({ path: `${shots}/28-shared.png` });
  assert.equal(new URL(other.url()).search, "");
  await other.locator("dialog").getByRole("button", { name: tr("Add") }).click();
  await reaches("The shared page does not reach the phone", () => noteOf("Рецепт") === "https://example.com/soup");
  await other.close();
}

/** A phone with a dark screen. It has to ask for the code. */
async function small(browser: Browser): Promise<void> {
  const w = await Walk.open(browser, "phone", at(PAGE), { viewport: { width: 390, height: 780 }, deviceScaleFactor: 2, hasTouch: true, ...(kind === "firefox" ? {} : { isMobile: true }), colorScheme: "dark" }), { page } = w;
  await page.getByPlaceholder(tr("Username")).fill(user);
  await page.getByPlaceholder(tr("Password")).fill("test-password");
  await page.keyboard.press("Enter");
  await page.locator("#recovery-code").fill(code.replace(/.$/, (c) => (c === "0" ? "1" : "0")));
  await w.click(tr("Continue"));
  await page.getByText(tr("There is a mistake in the code. Check the characters.")).waitFor();
  await w.shot("30-wrong-code");
  await page.locator("#recovery-code").fill(code.toLowerCase().replaceAll("-", " "));
  await w.click(tr("Continue"));
  await page.locator(".side", { hasText: tr("My Day") }).waitFor({ timeout: 20_000 });
  await w.shot("31-lists");
  await page.locator(".side", { hasText: tr("My Day") }).tap();
  await w.task("Подготовить презентацию").waitFor();
  await w.shot("32-my-day");
  await page.locator("#new-task").tap();
  await page.keyboard.type("С телефона");
  await w.shot("33-new-task");
  await page.locator(".new .button").tap();
  await w.task("С телефона").waitFor();
  await page.locator("#new-task").blur();
  await w.task("Подготовить презентацию").getByText("Подготовить презентацию").tap();
  await page.locator(".details").waitFor();
  await w.shot("34-details");
  await page.goBack();
  await page.locator(".details").waitFor({ state: "detached" });
  await page.goBack();
  await page.locator(".side", { hasText: "Поездка в Ташкент" }).tap();
  await w.shot("35-list");
  await w.click(tr("Lists"));
  await w.click(tr("Settings"));
  await w.shot("36-settings");
  await page.getByRole("radio", { name: "English" }).tap();
  await w.click("Close");
  await page.locator(".side", { hasText: "Planned" }).tap();
  await w.shot("37-english");
  await w.context.close();
}

const signIn = async (w: Walk, name: string): Promise<string> => {
  await w.page.getByPlaceholder(tr("Username")).fill(name);
  await w.page.getByPlaceholder(tr("Password")).fill("test-password");
  await w.page.keyboard.press("Enter");
  await w.text(tr("Save your recovery code")).waitFor();
  const code = (await w.page.locator("output").textContent())!;
  await w.click(tr("I have saved the code"));
  return code;
};

/** Files of a task: they arrive on the other device as they were, and can be opened, removed and seen by others. */
async function files(browser: Browser): Promise<void> {
  const name = `f${Date.now() % 1_000_000_000}`, content = (size: number): Buffer => Buffer.from(Uint8Array.from({ length: size }, (_, i) => (i * i) % 251));
  await chaos(`rate=0&user=${name}`);
  const w = await Walk.open(browser, "files", at(PAGE)), { page } = w, mine = await Phone.open(name, await signIn(w, name)), { files } = mine.syncer;
  await mine.edit(fill);
  const task = mine.task("Подготовить презентацию")!.id, names = (): string => mine.db.task(task)!.files.map((f) => f.name).join(), row = (title: string): Locator => page.locator(".details .file", { hasText: title });
  await w.task("Подготовить презентацию").click();
  const picker = page.locator(".details input[type=file]");
  await page.locator(".details").getByRole("button", { name: tr("Add file") }).waitFor();
  const big = content(3_300_000);
  await picker.setInputFiles([{ name: "Презентация Q4.pptx", mimeType: "", buffer: big }, { name: "Смета.xlsx", mimeType: "", buffer: content(310_000) }]);
  await until("The files do not arrive", async () => (await mine.sync(), names() === "Презентация Q4.pptx,Смета.xlsx"));
  assert(Buffer.from(await (await files.fetch(mine.db.task(task)!.files[0]!)).arrayBuffer()).equals(big));
  await row("Презентация Q4.pptx").getByText("3,1 МБ").waitFor();

  // One from the phone, and the way back
  await mine.syncer.store.edit(() => {});
  assert.equal(await files.add(task, "Фото зала.jpg", new Blob([new Uint8Array(content(4_800))])), null);
  await files.send();
  await mine.sync();
  const [download] = await Promise.all([page.waitForEvent("download"), row("Фото зала.jpg").getByRole("button").first().click()]);
  assert.equal(download.suggestedFilename().replace("_", " "), "Фото зала.jpg"); // WebKit for Linux does not like spaces
  assert(readFileSync((await download.path())!).equals(content(4_800)));
  await w.shot("60-files");

  // Too large, and without a connection
  const large = `${folder}/Видео.mp4`;
  writeFileSync(large, Buffer.alloc(51 << 20));
  await picker.setInputFiles(large);
  rmSync(large);
  await page.getByText(tr("“{0}” is too large. A file can take up to {1}.", "Видео.mp4", "50 МБ")).waitFor();
  await w.shot("61-too-large");
  await w.click(tr("Close"));
  await offline(w.context, true);
  // A file that is dropped on the details
  await page.evaluate(() => {
    const dataTransfer = new DataTransfer(), at = document.querySelector(".details .note")!;
    dataTransfer.items.add(new File(["Договор"], "Договор.pdf"));
    for (const type of ["dragover", "drop"]) at.dispatchEvent(new DragEvent(type, { dataTransfer, bubbles: true, cancelable: true }));
  });
  await row("Договор.pdf").getByText(tr("Waiting to be sent")).waitFor();
  await w.shot("62-waiting");
  await offline(w.context, false);
  await until("The file that was added offline does not arrive", async () => (await mine.sync(), names().endsWith(",Договор.pdf")), 30);

  // One is removed
  await row("Смета.xlsx").getByRole("button", { name: `${tr("Delete file")}: Смета.xlsx` }).click();
  await w.shot("63-delete-file");
  await w.click(tr("Delete"));
  await row("Смета.xlsx").waitFor({ state: "detached" });
  await until("The file is still there", async () => (await mine.sync(), !names().includes("Смета")));
  await page.locator(".details").getByRole("button", { name: tr("Close") }).click();
  await w.task("Подготовить презентацию").getByRole("img", { name: tr("Files") }).waitFor();
  await w.shot("64-list");
  await w.click(tr("Settings"));
  await page.getByText(tr("{0} of {1} are taken", "3,2 МБ", "250 МБ")).waitFor();
  await w.shot("65-settings");
  await page.keyboard.press("Escape");

  // Who has only the link sees the names.
  const list = mine.db.task(task)!.list;
  await mine.syncer.sharing.share(list, "Лев");
  await mine.sync();
  const visitor = await Walk.open(browser, "visitor of files", await mine.syncer.sharing.link(list, `${at(PAGE)}/`), { viewport: { width: 390, height: 780 }, deviceScaleFactor: 2, colorScheme: "dark" });
  await visitor.page.getByRole("button", { name: /Подготовить презентацию/ }).click();
  await visitor.text("Договор.pdf").waitFor();
  await visitor.text(tr("To open the files, join the list.")).waitFor();
  await visitor.shot("66-visitor");
  // The files have gone along into the shared list.
  const [again] = await Promise.all([page.waitForEvent("download"), (async () => {
    await w.task("Подготовить презентацию").click();
    await row("Презентация Q4.pptx").getByRole("button").first().click();
  })()]);
  assert(readFileSync((await again.path())!).equals(big));
  for (const x of [w, visitor]) await x.context.close();
}

/** Two people and a list: one shares it, the other one looks at it without an account, signs in and joins. */
async function together(browser: Browser): Promise<void> {
  const [first, second] = ["a", "b"].map((x) => `${x}${Date.now() % 1_000_000_000}`);
  await chaos(`rate=0&user=${first}`);
  await chaos(`user=${second}`);
  const a = await Walk.open(browser, "owner", at(PAGE)), dialog = a.page.locator("dialog");
  const mine = await Phone.open(first, await signIn(a, first));
  await mine.edit(fill);
  const list = mine.db.lists.find((l) => l.name === "Поездка в Ташкент")!.id, packing = mine.task("Собрать чемодан 🧳")!.id;
  await mine.edit((db) => {
    db.addStep("Паспорт", packing);
    db.addStep("Зарядка", packing);
    db.edit("tasks", packing, { note: "Не больше 23 кг" });
  });

  // The owner shares the list
  await a.page.getByRole("link", { name: /Поездка в Ташкент/ }).click();
  await a.click(tr("Share list"));
  await dialog.getByLabel(tr("Your name")).fill("Лев");
  await a.shot("40-share");
  await a.click(tr("Create link"));
  const link = await dialog.getByLabel(tr("Link to the list")).inputValue();
  assert(link.startsWith(`${at(PAGE)}/#share=`), link);
  await a.shot("41-shared");
  await a.page.keyboard.press("Escape");
  await a.page.getByText(tr("Members: {0}", 1)).waitFor();
  await mine.sync();
  assert(mine.db.shared.has(list) && mine.task("Обменять деньги")?.list === list);

  // Somebody with the link looks at it, and sees every change at once
  const phoneScreen = { viewport: { width: 390, height: 780 }, deviceScaleFactor: 2, hasTouch: true, ...(kind === "firefox" ? {} : { isMobile: true }) };
  const looking = await Walk.open(browser, "visitor on a phone", link, { ...phoneScreen, colorScheme: "dark" }), b = await Walk.open(browser, "visitor", link);
  for (const w of [looking, b]) await w.task("Обменять деньги").waitFor();
  await b.page.getByRole("button", { name: /Собрать чемодан/ }).click();
  await b.text("Не больше 23 кг").waitFor();
  await b.shot("42-visitor");
  await looking.shot("43-visitor-phone");
  await mine.edit((db) => db.edit("tasks", mine.task("Обменять деньги")!.id, { title: "Обменять 200 долларов" }));
  await b.task("Обменять 200 долларов").waitFor();
  assert.equal(await b.page.getByRole("checkbox").count(), 0);
  // A damaged link says so.
  const wrong = await Walk.open(browser, "damaged link", link.slice(0, -1));
  await wrong.page.getByText(tr("The link is damaged. Copy it once more as a whole.")).waitFor();
  await wrong.context.close();

  // They sign in and join
  await b.click(tr("Sign in and join"));
  await b.page.getByText(tr("To join “{0}”, sign in", "Поездка в Ташкент")).waitFor();
  await b.shot("44-sign-in-to-join");
  const theirs = await Phone.open(second, await signIn(b, second));
  await b.page.getByText(tr("Join the list?")).waitFor();
  assert(!b.page.url().includes("share="), "the link stays in the address");
  await b.page.getByLabel(tr("Your name")).fill("Анна");
  await b.task("Обменять 200 долларов").waitFor({ state: "detached" });
  await b.shot("45-join");
  await b.click(tr("Join"));
  await b.task("Обменять 200 долларов").waitFor();
  await b.shot("46-joined");
  await b.task("Обменять 200 долларов").getByRole("checkbox").click();
  await a.page.locator(".tasks .task", { hasText: "Обменять 200 долларов" }).getByRole("checkbox", { checked: true }).waitFor();
  // What is the user's own stays with them.
  await b.task("Собрать чемодан 🧳").getByRole("button", { name: tr("Mark as important") }).click();
  await until("The star does not reach the other device", async () => (await theirs.sync(), theirs.db.task(packing)?.isImportant));
  await mine.sync();
  assert.equal(mine.db.task(packing)!.isImportant, false);

  // A task for somebody: “@” in the field, then the menu of the details
  const field = a.page.getByLabel(tr("Add a task")), faces = (w: Walk, title: string) => w.page.locator(".tasks .task", { hasText: title }).locator(".face");
  assert.equal(await a.page.getByRole("link", { name: tr("Assigned to me") }).count(), 1);
  await field.fill("Забронировать отель @");
  assert.equal(await a.page.getByRole("option").count(), 2);
  await field.pressSequentially("ан");
  assert.equal(await a.page.getByRole("option").count(), 1);
  await a.shot("4a-mention");
  await field.press("Enter");
  assert.equal(await field.inputValue(), "Забронировать отель ");
  await a.page.locator(".choice.set", { hasText: "Анна" }).waitFor();
  await field.press("Enter");
  assert.equal(await faces(a, "Забронировать отель").getAttribute("title"), tr("Assigned to {0}", "Анна"));
  await b.page.getByRole("link", { name: tr("Assigned to me") }).click();
  await b.page.getByRole("button", { name: /^Забронировать отель/ }).click();
  await b.text(tr("Assigned to {0}", "Анна")).waitFor();
  await b.shot("4b-assigned");
  await b.task("Забронировать отель").getByRole("checkbox").click();
  await b.text(tr("Nothing assigned to you")).waitFor();
  await until("Nobody knows who has done it", async () => (await faces(a, "Забронировать отель").getAttribute("title")) === tr("Completed: {0}", "Анна"));
  await a.page.getByRole("button", { name: /^Забронировать отель/ }).click();
  await a.page.locator("footer", { hasText: tr("Completed: {0}", `${tr("Today").toLowerCase()}, Анна`) }).waitFor();
  await a.page.getByRole("button", { name: /^Собрать чемодан/ }).click();
  await a.page.locator(".details").getByRole("button", { name: tr("Assign to") }).click();
  await a.page.getByRole("menuitemradio", { name: /^Лев/ }).click();
  await b.page.getByRole("link", { name: /Поездка в Ташкент/ }).click();
  await until("The assignment does not arrive", async () => (await faces(b, "Собрать чемодан").getAttribute("title")) === tr("Assigned to {0}", "Лев"));
  // Whoever does not look at the program is told what the others do.
  if (kind === "chromium") {
    // What the worker shows. Asking the browser for its notifications while it is about to show one makes it forget that one.
    const [worker] = b.context.serviceWorkers(), shown = () => worker!.evaluate(() => [...(self as any).shown].sort() as string[]);
    await worker!.evaluate(() => {
      const me = self as any, show = me.registration.showNotification.bind(me.registration);
      me.shown = [];
      me.registration.showNotification = (title: string, options: NotificationOptions) => { me.shown.push(`${title}: ${options.body}`); return show(title, options); };
    });
    await b.click(tr("Settings"));
    await b.page.getByRole("switch", { name: tr("Shared list activity"), checked: true }).waitFor();
    await b.shot("4e-activity");
    await b.page.keyboard.press("Escape");
    await field.fill("Купить адаптер");
    await field.press("Enter");
    await b.task("Купить адаптер").waitFor();
    assert.deepEqual(await shown(), []);
    await worker!.evaluate(() => { (self as any).clients.matchAll = async () => []; });
    await field.fill("Поменять симку @ан");
    await field.press("Enter");
    await field.press("Enter");
    await a.task("Купить адаптер").getByRole("checkbox").click();
    await until("No word of what the owner does", async () => (await shown()).length === 2);
    assert.deepEqual(await shown(), [`Лев · Поездка в Ташкент: ${tr("Assigned to you: {0}", "Поменять симку")}`, `Лев · Поездка в Ташкент: ${tr("Completed: {0}", "Купить адаптер")}`]);
  }
  await a.shot("4c-details");
  await b.shot("4d-faces");
  await a.page.locator(".details").getByRole("button", { name: tr("Close") }).click();

  // The owner sees the members, switches the link off and removes one
  await a.click(tr("Members"));
  await dialog.getByText("Анна").waitFor();
  await a.shot("47-members");
  await dialog.getByRole("switch").click();
  await dialog.getByLabel(tr("Link to the list")).waitFor({ state: "detached" });
  await looking.page.getByText(tr("The link is switched off. Ask the owner of the list for a new one.")).waitFor();
  await looking.shot("48-link-off");
  await dialog.getByRole("button", { name: `${tr("Remove from list")}: Анна` }).click();
  await a.shot("49-remove");
  await a.click(tr("Remove from list"));
  await dialog.getByText("Анна").waitFor({ state: "detached" });
  await b.page.getByRole("link", { name: /Поездка в Ташкент/ }).waitFor({ state: "detached" });

  // The list is again one of the account
  await a.click(tr("Stop sharing"));
  await a.click(tr("Stop sharing"));
  await dialog.waitFor({ state: "detached" });
  await a.task("Обменять 200 долларов").waitFor();
  await until("The list is still shared on the other device", async () => (await mine.sync(), !mine.db.shared.size && mine.task("Обменять 200 долларов")?.isDone));
  for (const w of [a, b, looking]) await w.context.close();
}

/** If somebody did manage to get something into the page, the browser would still not run it or let anything out. */
async function attacked(browser: Browser): Promise<void> {
  const context = await browser.newContext(), page = await context.newPage(), heard: string[] = [];
  const elsewhere = createServer((q, r) => { heard.push(q.url!); r.end(); }).listen(MICROSOFT + 9, "127.0.0.1").unref();
  // Firefox has once not finished loading here. If it happens again, this says what it was waiting for.
  const waiting = new Set<string>();
  page.on("request", (r) => waiting.add(r.url()));
  for (const e of ["requestfinished", "requestfailed"] as const) page.on(e as "requestfinished", (r) => waiting.delete(r.url()));
  await page.goto(at(PAGE), { timeout: 15_000 }).catch(async (e) => {
    console.log(`::warning title=The page has not finished loading::${await page.evaluate("document.readyState").catch(() => "no document")}, waiting for ${[...waiting].join(", ") || "nothing"}: ${String(e).split("\n")[0]}`);
    await page.goto(at(PAGE));
  });
  await page.getByPlaceholder("Username").waitFor();
  const out = await page.evaluate(async (elsewhere) => {
    const attempt = async (body: () => unknown): Promise<string> => { try { return String(await body()); } catch { return "refused"; } }, w = window as unknown as { hacked?: number };
    const add = (tag: string, fields: Record<string, string>): void => { document.body.append(Object.assign(document.createElement(tag), fields)); };
    await attempt(() => { const s = document.createElement("script"); s.append("window.hacked = 1"); document.body.append(s); });
    await attempt(() => add("script", { src: `${elsewhere}/x.js` }));
    await attempt(() => { const i = document.createElement("img"); i.setAttribute("onerror", "window.hacked = 2"); i.src = "/nothing.png"; document.body.append(i); });
    await attempt(() => { document.body.insertAdjacentHTML("beforeend", "<svg onload='window.hacked = 3'></svg><iframe srcdoc='<script>parent.hacked = 4</script>'></iframe>"); });
    await attempt(() => { const a = Object.assign(document.createElement("a"), { href: "javascript:window.hacked = 5" }); document.body.append(a); a.click(); });
    await attempt(() => add("img", { src: `${elsewhere}/image` }));
    await attempt(() => add("iframe", { src: `${elsewhere}/frame` }));
    await attempt(() => add("link", { rel: "stylesheet", href: `${elsewhere}/style` }));
    await attempt(() => { const f = Object.assign(document.createElement("form"), { action: `${elsewhere}/form`, method: "post" }); document.body.append(f); f.submit(); });
    const sent = await attempt(() => fetch(`${elsewhere}/fetch`, { method: "POST", mode: "no-cors", body: "secret" }).then(() => "sent"));
    const beacon = await attempt(() => navigator.sendBeacon(`${elsewhere}/beacon`, "secret") && "queued");
    await new Promise((go) => setTimeout(go, 500));
    return { hacked: w.hacked ?? 0, sent, beacon };
  }, at(MICROSOFT + 9));
  assert.deepEqual([out.hacked, out.sent], [0, "refused"]);
  assert.deepEqual(heard, []);
  assert((await fetch(at(MICROSOFT + 9))).ok && heard.length === 1); // it was listening
  elsewhere.close();
  // Nobody can put the page into theirs to catch clicks.
  await page.goto(`${at(SERVER)}/api/health`);
  const other = createServer((_, r) => void r.writeHead(200, { "Content-Type": "text/html" }).end(`<iframe src="${at(PAGE)}"></iframe>`)).listen(MICROSOFT + 8, "127.0.0.1").unref();
  await page.goto(at(MICROSOFT + 8));
  await sleep(1000);
  // Firefox does not answer from a frame that it has refused to load.
  for (const f of page.frames().slice(1)) assert.equal(await Promise.race([f.getByPlaceholder("Username").count(), sleep(2000).then(() => 0)]), 0);
  other.close();
  await context.close();
}

try {
  await main();
  console.log("passed");
} finally {
  for (const p of running) p.kill();
}
process.exit(0);
