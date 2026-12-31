/** What the screens show and what they can do. */

import type { Activity } from "./core/activity.ts";
import { Api, ApiError, type AuthOptions, type SignIn } from "./core/api.ts";
import { chosen } from "./core/choices.ts";
import { received } from "./core/marks.ts";
import { BrowserChest, BrowserSafe, BrowserShelf, Leader, deletePhoto, download, hear, journey, savePhoto, tell } from "./browser.ts";
import type { Brought, Database } from "./core/database.ts";
import { type Day, type Moment, dayAt, later, today } from "./core/day.ts";
import { type Task, type View, listOf } from "./core/entities.ts";
import type { Attachment } from "./core/files.ts";
import { randomId, secretText, sha256, urlSafe } from "./core/hash.ts";
import { ImportError, MicrosoftToDo, type TodoAccess, type TodoData, convert } from "./core/import.ts";
import { type Link, findLink, linkText } from "./core/links.ts";
import { Live } from "./core/live.ts";
import { reminders } from "./core/queries.ts";
import type { Recurrence } from "./core/recurrence.ts";
import type { Look, Members } from "./core/sharing.ts";
import { Store } from "./core/store.ts";
import { CODE_SAVED, Syncer } from "./core/sync.ts";
import { Visit } from "./core/visit.ts";
import { photoKey } from "./themes.ts";
import { problem as explain, fileProblem, isAddress, language, noRoom, notices, listName, setLanguage, sharingProblem, tr } from "./words.ts";

/** The address of the sync server: the one that this version was built for, or the one that this page comes from. */
const meta = (name: string): string => document.querySelector<HTMLMetaElement>(`meta[name="${name}"]`)?.content ?? "";
export const SERVER = meta("asterleo-server") || location.origin;
/** Where Google and Microsoft send the user back to */
const HERE = `${location.origin}${location.pathname}`;
const MICROSOFT = meta("asterleo-microsoft"); // a stand-in for the tests
export const VERSION = meta("asterleo-version");

export type Panel = "" | "settings" | "themes" | "suggestions" | "import" | "code" | "enter-code" | "name" | "ask" | "add" | "date" | "repeat" | "share";
export type Stage = "sign-in" | "save-code" | "enter-code" | "first-sync" | "ready";

export interface Item { title: string; icon?: string; checked?: boolean; disabled?: boolean; danger?: boolean; line?: boolean; items?: Item[]; act?: () => void }
export interface Question { title: string; text: string; yes: string; act: () => void; back?: () => void }
/** The day or the rule that is being chosen */
export interface Picking { kind: "due" | "reminder" | "repeat"; day: Day | null; at: Moment | null; rule: Recurrence | null; done: (value: Day | Moment | Recurrence) => void }
export interface Naming { title: string; name: string; most?: number; done: (name: string) => void }
export interface Import { stage: "before" | "reading" | "files" | "done"; access: TodoAccess | null; missing: boolean; done: number; all: number; tasks: number; files: number; result: Brought | null; data: TodoData | null }
/** The list whose members and link are shown. `link` is empty until it is known, and for those who do not invite. */
export interface Sharing { list: string; members: Members | null; link: string }
/** A shared list that the user has come to with a link. Without `link` it was damaged. */
export interface Visiting { link: Link | null; look: Look | null; problem: string; signIn: boolean }

interface State {
  view: View;
  /** The task whose details are open */
  task: string;
  /** Tasks to which the next command applies */
  selected: string[];
  /** A touch chooses a task instead of opening it. */
  selecting: boolean;
  /** On a narrow screen the lists are a screen of their own. */
  lists: boolean;
  search: string;
  panel: Panel;
  menu: { x: number; y: number; right: boolean; items: Item[] } | null;
  asking: Question | null;
  picking: Picking | null;
  naming: Naming | null;
  /** What another app has given to be a new task */
  adding: { title: string; note: string } | null;
  importing: Import;
  sharing: Sharing | null;
  visiting: Visiting | null;
  /** What went wrong with the last thing that the user did */
  problem: string;
  busy: boolean;
  options: AuthOptions | null;
  undo: Task[] | null;
  /** Something that the user should know */
  notice: string;
  today: Day;
  /** Another version of the program waits for the user. */
  update: (() => void) | null;
  install: (() => void) | null;
  full: boolean;
}

const NO_IMPORT: Import = { stage: "before", access: null, missing: false, done: 0, all: 0, tasks: 0, files: 0, result: null, data: null };

export class App {
  readonly store: Store;
  readonly safe: BrowserSafe;
  readonly syncer: Syncer;
  state: State = {
    view: "myday", task: "", selected: [], selecting: false, lists: false, search: "", panel: "", menu: null, asking: null, picking: null, naming: null, adding: null, importing: NO_IMPORT, sharing: null, visiting: null, problem: "", busy: false, options: null, undo: null, notice: "",
    today: today(), update: null, install: null, full: false,
  };
  /** Why the last sync did not work */
  error: unknown = null;
  /** Draws the screen anew. */
  draw: () => void = () => {};
  #live: Live | null = null;
  #drawing = false;
  #offline: ReturnType<typeof setTimeout> | undefined;
  #undo: ReturnType<typeof setTimeout> | undefined;
  #cancelled = false;
  #visit: Visit | null = null;

  private constructor(store: Store, safe: BrowserSafe) {
    this.store = store;
    this.safe = safe;
    this.syncer = new Syncer(store, safe, safe.gate, new BrowserChest());
    this.syncer.files.moved = () => this.changed();
    this.syncer.heard = (all) => void this.#tell(all);
    store.changed = () => this.changed();
    store.saved = () => tell("data");
    store.full = () => this.update({ full: true });
    hear((what) => {
      if (what === "data") void store.refresh().then(() => this.#live?.nudge());
      else if (what === "safe") void safe.load().then(() => this.changed());
      else this.#live?.nudge();
    });
    this.applySettings();
    new Leader(() => {
      const live = (this.#live = new Live(this.syncer, (e) => this.#synced(e)));
      return () => {
        live.stop();
        this.#live = null;
      };
    });
    addEventListener("online", () => this.#live?.reconnect());
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") {
        this.#live?.nudge();
        this.#day();
      }
    });
    setInterval(() => this.#day(), 20_000); // My Day starts fresh at midnight.
    addEventListener("popstate", () => this.#route());
    matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => this.applySettings());
    this.#route();
  }

  static async start(): Promise<App> {
    const safe = await BrowserSafe.open(), store = await Store.open(new BrowserShelf(await safe.local()));
    const app = new App(store, safe);
    // The browser may otherwise throw the data away when it runs out of space.
    if (store.db.hasAccount) void navigator.storage?.persist?.();
    // This version of the page belongs to another server than the one before: the account has moved there.
    await app.syncer.moveTo(SERVER);
    void app.#arrived();
    return app;
  }

  get db(): Database { return this.store.db; }

  update(change: Partial<State>): void {
    this.state = { ...this.state, ...change };
    this.changed();
  }

  changed(): void {
    if (this.#drawing) return;
    this.#drawing = true;
    queueMicrotask(() => {
      this.#drawing = false;
      const { db } = this, link = this.state.visiting?.link, joined = link && db.defaultList ? db.shared.get(link.list) : null;
      if (link && joined && !joined.locked) {
        this.endVisit();
        this.show(`list:${link.list}`);
      }
      const { view, task } = this.state, list = listOf(view);
      // The list or the task may have been deleted on another device.
      if (list !== null && db.defaultList && !db.list(list)) this.state = { ...this.state, view: "myday" };
      if (task && !db.task(task)) this.state = { ...this.state, task: "" };
      if (this.state.selected.some((id) => !db.task(id))) this.state = { ...this.state, selected: this.state.selected.filter((id) => db.task(id)) };
      this.#remind();
      this.draw();
    });
  }

  edit<T>(body: (db: Database) => T): T {
    const result = this.store.edit(body);
    if (this.#live) this.#live.nudge();
    else tell("work");
    return result;
  }

  /** The address that the user's own server names as its new one. A page that was built for a public service only believes the page
   * itself: a new version of it knows the new server. */
  get newAddress(): string {
    const { error } = this, to = error instanceof ApiError && error.problem === "moved" ? error.detail : "";
    return !meta("asterleo-server") && isAddress(to) ? to : "";
  }

  syncNow(): void { this.#live ? this.#live.reconnect() : tell("work"); }

  #synced(error: unknown): void {
    clearTimeout(this.#offline);
    const offline = error instanceof ApiError && error.problem === "offline";
    // A connection that comes back within seconds is not worth a message.
    if (offline && !this.error && this.db.defaultList) this.#offline = setTimeout(() => ((this.error = error), this.changed()), 4000);
    else this.error = error;
    this.changed();
  }

  #day(): void { if (this.state.today !== today()) this.update({ today: today() }); }

  get stage(): Stage {
    const { db, safe, error } = this;
    if (!db.hasAccount || (!safe.token && !db.defaultList)) return "sign-in";
    if (this.syncer.keys() && this.syncer.code && !db.settings.code_later) return "save-code";
    if (db.defaultList) return "ready";
    return error instanceof ApiError && error.problem === "needsKey" ? "enter-code" : "first-sync";
  }

  applySettings(): void {
    const { lang, mode } = this.db.settings;
    setLanguage(typeof lang === "string" ? lang : null);
    const dark = mode === 2 || (mode !== 1 && matchMedia("(prefers-color-scheme: dark)").matches);
    document.documentElement.dataset.theme = dark ? "dark" : "light";
    this.changed();
  }

  // Addresses: #/ is the list of lists on a phone, then #/VIEW and #/VIEW/TASK

  #address(): string {
    const { lists, view, task } = this.state;
    return lists ? "#/" : `#/${encodeURIComponent(view)}${task ? `/${task}` : ""}`;
  }

  #route(): void {
    if (location.hash.startsWith("#share=")) return this.#open(findLink(location.hash));
    const [, view = "", task = ""] = location.hash.split("/").map(decodeURIComponent), known = ["myday", "important", "planned", "assigned", "all", "completed"].includes(view) || view.startsWith("list:");
    if (view === "done" && task) this.edit((db) => db.setDone(task, true)); // the button of a reminder
    if (view === "task" && task) return this.show("myday", task);
    this.state = { ...this.state, view: known ? (view as View) : "myday", task: known ? task : "", lists: !known && innerWidth < 760, menu: null, search: "" };
    if (!known) history.replaceState(null, "", this.#address());
    this.changed();
  }

  #go(change: Partial<State>): void {
    const before = this.#address();
    this.state = { ...this.state, selected: [], selecting: false, ...change };
    const after = this.#address();
    if (before !== after) history.pushState(null, "", after);
    this.changed();
  }

  show(view: View, task = ""): void { this.#go({ view, task, lists: false, search: "", menu: null }); }
  openTask(task: string): void {
    // On a wide screen one task after another is not a way that one wants to go back.
    if (this.state.task && task) {
      this.state = { ...this.state, task };
      history.replaceState(null, "", this.#address());
      this.changed();
    } else if (task !== this.state.task) this.#go({ task });
  }
  showLists(): void { this.#go({ lists: true, task: "" }); }

  openSettings(): void {
    this.update({ panel: "settings", problem: "" });
    void this.syncer.files.askRoom().catch(() => {});
  }

  // What the user does

  /** The user is asked first or can bring the task back, depending on the settings. */
  deleteTask(id: string): void { this.deleteTasks([id]); }

  deleteTasks(ids: string[]): void {
    const tasks = ids.map((id) => this.db.task(id)).filter((t) => t !== null), one = tasks.length === 1, act = (): void => {
      this.edit((db) => tasks.forEach((t) => db.delete("tasks", t.id)));
      if (ids.includes(this.state.task)) this.openTask("");
      this.update({ selected: [], selecting: false });
    };
    if (!tasks.length) return;
    if (chosen(this.db, "ask_before_deleting")) {
      return this.ask(one ? tr("Delete task?") : tr("Delete selected tasks?"), one ? tr("The task “{0}” will be deleted permanently.", tasks[0].title) : tr("Tasks to be deleted permanently: {0}", tasks.length), tr("Delete"), act);
    }
    act();
    const undo = tasks;
    this.update({ undo, notice: "" });
    clearTimeout(this.#undo);
    this.#undo = setTimeout(() => this.update({ undo: null }), 6000);
  }

  undoDelete(): void {
    const { undo } = this.state;
    if (undo) this.edit((db) => undo.forEach((t) => db.restore(t)));
    this.update({ undo: null });
  }

  // Choosing several tasks

  toggle(id: string): void {
    const { selected } = this.state;
    this.update({ selected: selected.includes(id) ? selected.filter((x) => x !== id) : [...selected, id] });
  }
  select(selected: string[], selecting = this.state.selecting): void { this.update({ selected, selecting }); }

  say(notice: string): void { this.update({ notice, undo: null }); }

  // Files of a task

  async addFiles(task: string, files: Iterable<File>): Promise<void> {
    const problems: string[] = [];
    for (const f of files) {
      const problem = await this.syncer.files.add(task, f.name, f);
      if (problem) problems.push(noRoom(problem, f.name, this.db.room!));
      else this.edit(() => {}); // the window that talks to the server sends it
    }
    if (problems.length) this.say([...new Set(problems)].join(" "));
  }

  async openFile(f: Attachment): Promise<void> {
    const { files } = this.syncer;
    if (files.progress.has(f.id)) return;
    try { download(f.name, await files.fetch(f)); } catch (e) { this.say(fileProblem(e)); }
  }

  /** `sent`: the task has it. Otherwise it is only on its way, and there is nothing to be sorry for. */
  removeFile(task: string, f: Attachment, sent: boolean): void {
    const act = (): void => this.edit((db) => db.removeFile(task, f.id));
    sent ? this.ask(tr("Delete file?"), tr("“{0}” will be deleted permanently.", f.name), tr("Delete"), act) : act();
  }

  menu(at: HTMLElement | { x: number; y: number }, items: Item[]): void {
    const box = at instanceof HTMLElement ? at.getBoundingClientRect() : null;
    this.update({ menu: { x: box ? box.left : (at as { x: number }).x, y: box ? box.bottom + 4 : (at as { y: number }).y, right: !!box && box.left > innerWidth / 2, items } });
    if (box && box.left > innerWidth / 2) this.state.menu!.x = box.right;
  }

  ask(title: string, text: string, yes: string, act: () => void, back?: () => void): void { this.update({ panel: "ask", asking: { title, text, yes, act, back }, menu: null }); }
  name(title: string, name: string, done: (name: string) => void, most?: number): void { this.update({ panel: "name", naming: { title, name, done, most }, menu: null }); }
  pick(picking: Picking): void { this.update({ panel: picking.kind === "repeat" ? "repeat" : "date", picking, menu: null }); }
  close(): void { this.update({ panel: "", problem: "", asking: null, naming: null, adding: null, picking: null, sharing: null }); }

  newList(group: string | null = null): void {
    this.name(tr("New list"), "", (name) => this.show(`list:${this.edit((db) => db.addList(name, group))}`));
  }

  deleteList(id: string): void {
    if (this.db.sharedList(id)) return this.leaveList(id);
    this.ask(tr("Delete list?"), tr("“{0}” and all its tasks will be deleted permanently.", listName(this.db.list(id))), tr("Delete"), () => {
      this.edit((db) => db.deleteList(id));
      if (this.state.view === `list:${id}`) this.show("myday");
    });
  }

  setTheme(id: string | null): void {
    const { view } = this.state, name = photoKey(view);
    if (this.db.settings[name]) void deletePhoto(name);
    this.edit((db) => {
      db.set(name, null);
      if (db.theme(view) !== id) db.setTheme(view, id);
    });
  }

  async usePhoto(file: Blob): Promise<void> {
    const name = photoKey(this.state.view);
    await deletePhoto(name);
    await savePhoto(name, file).catch(() => this.update({ full: true }));
    this.edit((db) => db.set(name, randomId()));
  }

  /** Does something that takes a while and shows what went wrong. */
  async work<T>(body: () => Promise<T>, words = explain): Promise<T | undefined> {
    this.update({ busy: true, problem: "" });
    try {
      return await body();
    } catch (e) {
      this.update({ problem: words(e) });
    } finally {
      this.update({ busy: false });
    }
  }

  // Signing in

  async loadOptions(): Promise<void> {
    if (this.state.options || this.state.busy) return;
    const options = await this.work(() => new Api(SERVER).authOptions());
    if (options) this.update({ options });
  }

  #signedIn(s: SignIn): void {
    this.error = null;
    if (this.state.visiting) history.replaceState(null, "", this.#address()); // the way to the list is not needed in the address any more
    this.syncer.signIn(s);
    this.edit((db) => db.set("terms", this.state.options?.terms ?? null));
    this.syncNow();
    void navigator.storage?.persist?.();
  }

  signIn(name: string, password: string): Promise<void> {
    return this.work(async () => this.#signedIn(await new Api(SERVER).login(name.trim(), password, device()))) as Promise<void>;
  }

  /** The page of Google or Microsoft takes the place of this one and comes back with a one-time code. */
  signInWith(provider: string): void {
    const state = secretText(), verifier = secretText();
    journey.begin({ state, verifier, link: this.state.visiting?.link });
    location.assign(new Api(SERVER).startUrl(provider, HERE, state, urlSafe(sha256(verifier)), language));
  }

  /** The user comes back from Google or Microsoft. */
  async #arrived(): Promise<void> {
    const q = new URLSearchParams(location.search), kept = journey.end<{ state: string; verifier: string; access?: TodoAccess; link?: Link }>(), code = q.get("code"), error = q.get("error");
    if (!location.search) return;
    const [title, text, address] = ["st", "sx", "su"].map((n) => q.get(n) ?? "");
    if (title || text || address) {
      history.replaceState(null, "", `${location.pathname}#/`);
      this.#route();
      return this.update({ panel: "add", adding: received(title, text, address) });
    }
    history.replaceState(null, "", kept?.link ? linkText(kept.link, location.pathname) : `${location.pathname}#/`);
    this.#route();
    if (!kept || kept.state !== q.get("state")) return;
    if (!kept.access) {
      await this.work(async () => {
        this.update({ options: await new Api(SERVER).authOptions() });
        if (!code) throw new ApiError("refused", error ?? "");
        this.#signedIn(await new Api(SERVER).exchange(code, kept.verifier, device()));
      });
    } else if (code) await this.#import(kept.access, code, kept.verifier);
    else this.update({ panel: "import", problem: error === "access_denied" ? "" : tr("Sign-in was cancelled") });
  }

  leave(how: "here" | "everywhere" | "delete"): void {
    if (this.syncer.code && this.syncer.keys()) return this.update({ panel: "code", problem: tr("Save the recovery code before you sign out: this browser is the only place that still has it.") });
    const waiting = this.db.pending, lost = waiting ? `${tr("Changes not sent yet: {0}. They will be lost if you sign out.", waiting)} ` : "";
    const words = {
      here: [tr("Sign out?"), lost + tr("The tasks and the key will be erased from this browser. To come back you will need the recovery code."), tr("Sign out")],
      everywhere: [tr("Sign out on all devices?"), tr("You will need to sign in again everywhere. Changes that a device has not sent yet will be lost."), tr("Sign out")],
      delete: [tr("Delete account?"), tr("Your account and all your lists and tasks will be deleted permanently. This cannot be undone."), tr("Delete")],
    }[how];
    this.ask(words[0], words[1], words[2], () => void this.work(async () => {
      const { token } = this.safe, api = new Api(this.db.server);
      if (token && how === "delete") await api.deleteAccount(token);
      // Without a connection the token stays valid until the user signs out elsewhere.
      else if (token) await api.signOut(token, how === "everywhere").catch((e) => { if (how === "everywhere") throw e; });
      // Others may use this browser as well: nothing stays here.
      this.syncer.signOut(true);
      this.edit((db) => [CODE_SAVED, "code_later", "terms"].forEach((k) => db.set(k, null)));
      this.error = null;
      this.show("myday");
    }));
  }

  enterCode(code: string): Promise<void> {
    return this.work(async () => {
      const right = await this.syncer.unlock(code);
      if (right) {
        this.error = null;
        this.close();
        this.syncNow();
      } else this.update({ problem: right === false ? tr("There is a mistake in the code. Check the characters.") : tr("This is the code of another account") });
    }) as Promise<void>;
  }

  startOver(): void {
    const text = tr("Without the code nobody can read the tasks on the server. They will be deleted, and you will get a new code. Tasks that are still on your other devices will come back when you enter the new code there.");
    this.ask(tr("Start over?"), text, tr("Delete and start over"), () => void this.work(async () => {
      await this.syncer.replaceKey();
      this.error = null;
      this.syncNow();
    }));
  }

  // Shared lists

  /** Somebody has given the user a link. Without an account they only look. */
  #open(link: Link | null): void {
    this.#visit?.stop();
    this.state = { ...this.state, lists: false, menu: null, search: "", visiting: { link, look: null, problem: link ? "" : tr("The link is damaged. Copy it once more as a whole."), signIn: false } };
    // Whoever has the link can read the list, so it does not stay in the address.
    if (this.stage !== "sign-in") history.replaceState(null, "", this.#address());
    this.#visit = link && new Visit(this.syncer.sharing, link, this.db.server || SERVER, (look, e) => {
      const now = this.state.visiting;
      // Without a connection the last state stays, but not if the link does not work any more.
      const over = e instanceof ApiError && e.problem === "server";
      if (now) this.update({ visiting: { ...now, look: over ? null : (look ?? now.look), problem: look ? "" : sharingProblem(e) } });
    });
    this.changed();
  }

  lookAgain(): void { this.#visit?.again(); }

  endVisit(): void {
    this.#visit?.stop();
    this.#visit = null;
    this.state = { ...this.state, visiting: null, problem: "" };
    if (location.hash.startsWith("#share=")) history.replaceState(null, "", this.#address());
    this.changed();
  }

  /** How the user was called in the last shared list, or something to begin with */
  get ownName(): string {
    const { settings, ownName, username } = this.db, [name, host] = username.split("@");
    if (typeof settings.own_name === "string") return settings.own_name;
    return ownName || (host === "privaterelay.appleid.com" ? "" : name.split(/[._]/).map((x) => x.charAt(0).toUpperCase() + x.slice(1)).join(" "));
  }

  join(name: string): Promise<void> {
    const link = this.state.visiting?.link;
    return this.work(async () => {
      if (!link) return;
      this.edit((db) => db.set("own_name", name));
      await this.syncer.sharing.join(link, name);
    }, sharingProblem) as Promise<void>;
  }

  openShare(list: string): void {
    this.update({ panel: "share", sharing: { list, members: null, link: "" }, problem: "", menu: null });
    if (this.db.sharedList(list)) void this.#share(list);
  }

  refreshShare(list: string): void { void this.#share(list); }

  /** Does something with a shared list and shows how it is then. */
  async #share(list: string, act?: () => Promise<unknown>): Promise<void> {
    const { sharing } = this.syncer;
    if (this.state.sharing?.list !== list) this.update({ panel: "share", sharing: { list, members: null, link: "" } });
    await this.work(async () => {
      await act?.();
      if (!this.db.sharedList(list)) return this.close();
      const members = await sharing.members(list), link = this.db.owns(list) && members.open ? await sharing.link(list, HERE) : "";
      if (this.state.sharing?.list === list) this.update({ sharing: { list, members, link } });
    }, sharingProblem);
  }

  share(list: string, name: string): void {
    this.edit((db) => db.set("own_name", name));
    void this.#share(list, () => this.syncer.sharing.share(list, name));
  }
  setOpen(list: string, on: boolean): void { void this.#share(list, () => this.syncer.sharing.setOpen(list, on)); }

  newLink(list: string): void {
    this.ask(tr("Make a new link?"), tr("The old link stops working for good. The members stay."), tr("Create"), () => void this.#share(list, () => this.syncer.sharing.remove(list, [])), () => this.openShare(list));
  }

  removeMember(list: string, id: string, name: string): void {
    this.ask(tr("Remove {0}?", name), tr("The list disappears from the devices of this member and gets a new link. What they have already seen cannot be taken back."), tr("Remove from list"),
      () => void this.#share(list, () => this.syncer.sharing.remove(list, [id])), () => this.openShare(list));
  }

  stopSharing(list: string): void {
    this.ask(tr("Stop sharing?"), tr("The list stays with you and disappears from the devices of the other members."), tr("Stop sharing"), () => void this.#share(list, () => this.syncer.sharing.leave(list, true)), () => this.openShare(list));
  }

  /** A member leaves the list, and the owner deletes it for all. */
  leaveList(list: string): void {
    const owner = this.db.owns(list), text = owner ? tr("“{0}” and all its tasks will be deleted for all members.", listName(this.db.list(list))) : tr("The list disappears from your devices. With a link from the owner you can join again.");
    this.ask(owner ? tr("Delete list?") : tr("Leave list?"), text, owner ? tr("Delete") : tr("Leave"), () => void this.#share(list, () => this.syncer.sharing.leave(list, false)));
  }

  renameMe(list: string): void {
    this.name(tr("Your name"), this.ownName, (name) => {
      this.edit((db) => {
        db.set("own_name", name);
        db.setOwnName(list, name);
      });
      this.openShare(list);
    });
  }

  // Import from Microsoft To Do

  openImport(): void {
    this.update({ panel: "import", importing: NO_IMPORT, problem: "" });
    void this.work(() => new Api(this.db.server).authOptions()).then((o) => o && this.update({ importing: { ...NO_IMPORT, access: o.todo, missing: !o.todo } }));
  }

  #microsoft(access: TodoAccess): MicrosoftToDo { return new MicrosoftToDo(access, HERE, MICROSOFT); }

  startImport(): void {
    const { access } = this.state.importing, state = secretText(), verifier = secretText();
    if (!access) return;
    journey.begin({ state, verifier, access });
    location.assign(this.#microsoft(access).signInUrl(state, verifier));
  }

  async #import(access: TodoAccess, code: string, verifier: string): Promise<void> {
    this.#cancelled = false;
    this.update({ panel: "import", importing: { ...NO_IMPORT, access, stage: "reading" } });
    const microsoft = this.#microsoft(access);
    let token = "";
    const data = await this.work(async () => {
      token = await microsoft.token(code, verifier);
      const lists = await microsoft.read(token, (done, all, tasks) => {
        this.update({ importing: { ...this.state.importing, done, all, tasks } });
        return !this.#cancelled;
      });
      await this.syncer.sync().catch(() => {}); // another device may have imported or changed something
      const home = this.db.defaultList?.id;
      if (!home) throw new ImportError("offline");
      return convert(lists, home);
    });
    if (!data) return this.update({ importing: { ...NO_IMPORT, access }, problem: this.#cancelled ? "" : this.state.problem });
    const result = this.edit((db) => db.bring(data, false));
    let files = 0;
    if (data.files.length) {
      const show = (done: number): void => this.update({ importing: { ...this.state.importing, stage: "files", done, all: data.files.length } });
      show(0);
      files = await this.syncer.files.bring(microsoft, token, data, (done) => {
        show(done);
        this.edit(() => {}); // the window that talks to the server sends what has come
        return !this.#cancelled;
      });
      this.edit(() => {});
    }
    this.update({ importing: { ...this.state.importing, stage: "done", data, result, files } });
  }

  /** The tasks are here already. The file that is on its way still comes. */
  skipFiles(): void {
    this.#cancelled = true;
    this.update({});
  }

  get skipsFiles(): boolean { return this.#cancelled; }

  stopImport(): void {
    this.#cancelled = true;
    this.close();
  }

  bringBack(): void {
    const { data, result } = this.state.importing;
    if (!data || !result) return;
    const now = this.edit((db) => db.bring(data, true));
    this.update({ importing: { ...this.state.importing, result: { ...result, added: result.added + now.added, deleted: 0 } } });
  }

  // Reminders appear while a window is open: this browser cannot wake up by itself.

  #next: { timer: ReturnType<typeof setTimeout>; key: string } | null = null;

  #remind(): void {
    if (!("Notification" in globalThis) || Notification.permission !== "granted" || !this.db.settings.reminders) return;
    const first = reminders(this.db, Date.now(), 1)[0], key = first ? `${first.task} ${first.at}` : "";
    if (this.#next?.key === key) return;
    clearTimeout(this.#next?.timer);
    this.#next = null;
    if (!first) return;
    const wait = Math.min(first.at - Date.now(), 2 ** 31 - 1);
    this.#next = { key, timer: setTimeout(() => {
      this.#next = null;
      if (first.at <= Date.now() + 500) void this.#notify(first.task);
      this.#remind();
    }, wait) };
  }

  async #notify(id: string): Promise<void> {
    const task = this.db.task(id);
    if (!task || task.isDone) return;
    // Every window has a timer, and one notice is enough.
    await navigator.locks.request(`asterleo-notice-${id}-${task.reminder}`, { ifAvailable: true }, async (lock) => {
      if (!lock) return;
      const page = await navigator.serviceWorker?.ready;
      const options = { body: listName(this.db.list(task.list)), tag: id, icon: "icons/192.png", badge: "icons/badge.png", requireInteraction: true, data: { task: id }, actions: [{ action: "done", title: tr("Done") }] };
      await page?.showNotification(task.title, options as NotificationOptions);
      await new Promise((go) => setTimeout(go, 3000));
    });
  }

  /** The worker shows what others have done in the shared lists, unless the user is looking at the program anyway. */
  async #tell(all: Activity[]): Promise<void> {
    if (!this.tellsActivity) return;
    const page = await navigator.serviceWorker?.ready, icons = { icon: new URL("icons/192.png", HERE).href, badge: new URL("icons/badge.png", HERE).href };
    page?.active?.postMessage({ notices: notices(all, this.db).map((n) => ({ title: n.title, options: { body: n.body, tag: n.task || n.list, data: { task: n.task, list: n.list }, ...icons } })) });
  }

  /** Whether this browser tells what others do in the shared lists */
  get tellsActivity(): boolean { return "Notification" in globalThis && Notification.permission === "granted" && !this.db.settings.activity_off; }

  async #mayNotify(): Promise<boolean> {
    if (Notification.permission === "granted" || (await Notification.requestPermission()) === "granted") return true;
    this.update({ problem: tr("The browser does not allow notifications. You can change this in its settings for this site.") });
    return false;
  }

  async allowReminders(on: boolean): Promise<void> {
    if (!on || (await this.#mayNotify())) this.edit((db) => db.set("reminders", on || null));
  }
  async allowActivity(on: boolean): Promise<void> {
    if (!on || (await this.#mayNotify())) this.edit((db) => db.set("activity_off", !on || null));
  }

  moveToTomorrow(id: string): void {
    const t = this.db.task(id), now = today();
    if (!t) return;
    const at = t.reminder ?? Date.now();
    this.edit((db) => {
      db.setReminder(id, later(at, Math.max(1, now + 1 - dayAt(at))));
      if (t.due !== null && t.due <= now) db.setDue(id, now + 1);
    });
  }
}

/** The name of this browser in the list of devices */
function device(): string {
  const agent = navigator.userAgent, has = (x: string): boolean => agent.includes(x);
  const browser = has("Edg/") ? "Edge" : has("OPR/") ? "Opera" : has("YaBrowser") ? "Yandex" : has("Firefox/") ? "Firefox" : has("Chrome/") ? "Chrome" : has("Safari/") ? "Safari" : "Browser";
  const system = has("Android") ? "Android" : has("iPhone") ? "iPhone" : has("Windows") ? "Windows" : has("Mac OS") ? "Mac" : has("Linux") ? "Linux" : "";
  return system ? `${browser}, ${system}` : browser;
}
