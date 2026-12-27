/** Import from Microsoft To Do. The browser asks Microsoft itself: neither the permission nor the tasks pass through our
 * server. The rules are the same as in server/tools/import_ms_todo.py and asterleo.py. */

import { type Day, type Moment, dayAt, isoDay, parseDay } from "./day.ts";
import { named, sha256, urlSafe } from "./hash.ts";
import { joinText } from "./notes.ts";
import { type Recurrence, encodeRule, every } from "./recurrence.ts";
import { type Json, type Row, type Table, intOf, shortNote, stamp, textOf } from "./rows.ts";

/** The app registration at Microsoft that the server uses. */
export interface TodoAccess { client: string; tenant: string }

/** What Microsoft had, as rows of Asterleo, and the tasks that need a look. */
export interface TodoData {
  /** Lists, then tasks, then steps */
  rows: [Table, Row][];
  /** Tasks that Asterleo repeats in a simpler way. */
  recurrence: string[];
  /** Tasks whose files are still only at Microsoft */
  attachments: string[];
  /** The same tasks with their places there */
  files: { task: string; place: string }[];
}

/** - cancelled: by the user, at Microsoft or here
 * - refused: Microsoft does not let the app read the tasks of this account */
export type ImportProblem = "offline" | "cancelled" | "refused" | "failed";
export class ImportError extends Error {
  readonly problem: ImportProblem;
  constructor(problem: ImportProblem) {
    super(problem);
    this.problem = problem;
  }
}

const SCOPE = "https://graph.microsoft.com/Tasks.Read", PAGE = 100, ATTEMPTS = 6;
const pause = (ms: number): Promise<void> => new Promise((go) => setTimeout(go, ms));
const text = textOf, object = (v: Json | undefined): Row => (typeof v === "object" && v !== null && !Array.isArray(v) ? v : {});
const objects = (v: Json | undefined): Row[] => (Array.isArray(v) ? v.map(object) : []);

export class MicrosoftToDo {
  readonly #access: TodoAccess;
  readonly #redirect: string;
  readonly #base: string;
  readonly #graph: string;

  /** `test`: a stand-in for Microsoft */
  constructor(access: TodoAccess, redirect: string, test = "") {
    this.#access = access;
    this.#redirect = redirect;
    this.#base = `${test || "https://login.microsoftonline.com"}/${encodeURIComponent(access.tenant)}/oauth2/v2.0`;
    this.#graph = `${test || "https://graph.microsoft.com"}/v1.0`;
  }

  /** Address of the page where the user signs in at Microsoft. */
  signInUrl(state: string, verifier: string): string {
    return `${this.#base}/authorize?${new URLSearchParams({
      client_id: this.#access.client, response_type: "code", redirect_uri: this.#redirect, response_mode: "query", scope: SCOPE,
      state, code_challenge: urlSafe(sha256(verifier)), code_challenge_method: "S256", prompt: "select_account",
    })}`;
  }

  /** Exchanges the one-time code for a token that can only read tasks. The program forgets it after the import. */
  async token(code: string, verifier: string): Promise<string> {
    const [status, reply] = await this.#call(`${this.#base}/token`, "", new URLSearchParams({
      client_id: this.#access.client, grant_type: "authorization_code", code, redirect_uri: this.#redirect, code_verifier: verifier, scope: SCOPE,
    }));
    const token = text(reply, "access_token");
    if (!token) throw new ImportError(status >= 400 && status < 500 ? "refused" : "failed");
    return token;
  }

  #call(address: string, token: string, body?: URLSearchParams): Promise<[number, Row]> {
    return this.#load(address, token, async (r) => object((await r.json().catch(() => null)) as Json), 30, body);
  }

  async #load<T>(address: string, token: string, read: (r: Response) => Promise<T>, seconds: number, body?: URLSearchParams): Promise<[number, T]> {
    const headers: Record<string, string> = token ? { Authorization: `Bearer ${token}`, Prefer: 'outlook.timezone="UTC", outlook.body-content-type="text"' } : {};
    for (let attempt = 0; attempt <= ATTEMPTS; attempt++) {
      let response: Response, content: T;
      try {
        response = await fetch(address, { method: body ? "POST" : "GET", body, headers, credentials: "omit", cache: "no-store", signal: AbortSignal.timeout(seconds * 1000) });
        content = await read(response);
      } catch {
        // The code works only once: the request for the token is not repeated.
        if (body || attempt === ATTEMPTS) break;
        await pause(500 << attempt);
        continue;
      }
      if ([429, 500, 502, 503, 504].includes(response.status) && attempt < ATTEMPTS) {
        const wait = Number(response.headers.get("Retry-After") ?? NaN);
        await pause(Math.min(60, wait >= 0 ? wait : 2 ** attempt) * 1000);
        continue;
      }
      return [response.status, content];
    }
    throw new ImportError("offline");
  }

  /** null if Microsoft does not understand the question. */
  async #pages(first: string, token: string): Promise<Row[] | null> {
    const rows: Row[] = [];
    for (let next = first; next; ) {
      if (!next.startsWith(`${this.#graph}/`)) throw new ImportError("failed"); // the token goes to Microsoft only
      const [status, reply] = await this.#call(next, token);
      if (status === 400) return null;
      if (status !== 200) throw new ImportError([401, 403, 404].includes(status) ? "refused" : "failed");
      rows.push(...objects(reply.value));
      next = text(reply, "@odata.nextLink");
    }
    return rows;
  }

  /** Microsoft sometimes leaves out the link to the next page of lists, so it is asked for the rest until nothing new comes. */
  async #lists(token: string): Promise<Row[]> {
    const lists = new Map<string, Row>();
    for (;;) {
      const found = (await this.#pages(`${this.#graph}/me/todo/lists?$top=${PAGE}${lists.size ? `&$skip=${lists.size}` : ""}`, token)) ?? [], before = lists.size;
      for (const l of found) if (!lists.has(text(l, "id"))) lists.set(text(l, "id"), l);
      if (lists.size === before) return [...lists.values()];
    }
  }

  /** All lists with their tasks and steps. `progress` gets the number of lists read, of all lists and of tasks, and returns
   * false if the user does not want to go on. */
  async read(token: string, progress: (done: number, all: number, tasks: number) => boolean): Promise<Row[]> {
    const lists = await this.#lists(token), out: Row[] = [];
    let count = 0;
    for (const list of lists) {
      if (!progress(out.length, lists.length, count)) throw new ImportError("cancelled");
      const base = `${this.#graph}/me/todo/lists/${encodeURIComponent(text(list, "id"))}/tasks`;
      let tasks = await this.#pages(`${base}?$top=${PAGE}&$expand=checklistItems`, token);
      if (!tasks) {
        tasks = [];
        for (const task of (await this.#pages(`${base}?$top=${PAGE}`, token)) ?? []) {
          tasks.push({ ...task, checklistItems: ((await this.#pages(`${base}/${encodeURIComponent(text(task, "id"))}/checklistItems`, token)) ?? []) as Json });
        }
      }
      count += tasks.length;
      out.push({ ...list, tasks: tasks as Json });
    }
    if (!progress(lists.length, lists.length, count)) throw new ImportError("cancelled");
    return out;
  }

  /** The files of a task. Their sizes are not exact. */
  async files(token: string, task: string): Promise<{ id: string; name: string; size: number }[]> {
    const found = (await this.#pages(`${this.#graph}/me/todo/${task}/attachments`, token)) ?? [], kind = "@odata.type";
    return found.filter((f) => !text(f, kind) || text(f, kind).endsWith("taskFileAttachment")).map((f) => ({ id: text(f, "id"), name: text(f, "name"), size: intOf(f, "size") ?? 0 }));
  }

  async content(token: string, task: string, file: string): Promise<Blob> {
    const [status, content] = await this.#load(`${this.#graph}/me/todo/${task}/attachments/${encodeURIComponent(file)}/$value`, token, (r) => r.blob(), 300);
    if (status !== 200) throw new ImportError([401, 403, 404].includes(status) ? "refused" : "failed");
    return content;
  }
}

// Conversion

const idOf = (source: string): string => named(source, "6f1c1d0e4a574c559d5b0f6f3f0f2a11");

/** Date and time as Microsoft writes them: 2026-03-01T01:30:00.1234567, sometimes with a Z. It is asked for UTC and answers in
 * UTC. */
function written(value: string): Moment | null {
  const day = parseDay(value), m = /T(\d+):(\d+)(?::(\d+))?(?:\.(\d+))?/.exec(value);
  if (day === null || !m) return null;
  return day * 86_400_000 + ((+m[1] * 60 + +m[2]) * 60 + +(m[3] ?? 0)) * 1000 + +`${m[4] ?? ""}000`.slice(0, 3);
}
const inside = (r: Row, field: string): Moment | null => written(text(object(r[field]), "dateTime"));

/** To Do keeps a date as the midnight of the place where the user has chosen it. */
function dateOf(at: Moment): Day {
  const local = new Date(at);
  if (at % 86_400_000 < 60_000) return Math.floor(at / 86_400_000);
  if (local.getHours() === 0 && local.getMinutes() === 0) return dayAt(at);
  return Math.floor((at + 43_200_000) / 86_400_000); // chosen in another time zone
}

/** The text of a page. Only what To Do writes itself has to come out well. */
export function plain(page: string): string {
  const signs: Record<string, string> = { nbsp: " ", lt: "<", gt: ">", quot: '"', "#39": "'", amp: "&" };
  return page.replace(/<(head|style|script)\b[^>]*>[\s\S]*?(<\/\1>|$)/gi, "").replace(/<(br\/?|\/(p|div|li|tr|h[1-6]))\b[^>]*>/gi, "\n").replace(/<[^>]*>/g, "")
    .replace(/&(nbsp|lt|gt|quot|#39|amp);/g, (_, name: string) => signs[name]);
}

function noteOf(body: Row): string {
  const content = text(body, "content").replaceAll("\r\n", "\n");
  return shortNote((text(body, "contentType") === "html" ? plain(content) : content).trim());
}

const DAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"];
const KINDS = { daily: "daily", weekly: "weekly", absoluteMonthly: "monthly", relativeMonthly: "monthly", absoluteYearly: "yearly", relativeYearly: "yearly" } as const;

/** The rule and whether it says exactly the same. */
function ruleOf(v: Row): [Recurrence | null, boolean] {
  const p = object(v.pattern), kind = text(p, "type");
  if (!v.pattern) return [null, true];
  if (!(kind in KINDS)) return [null, false];
  const frequency = KINDS[kind as keyof typeof KINDS], days = frequency === "weekly" && Array.isArray(p.daysOfWeek) ? p.daysOfWeek : [];
  const rule = every(frequency, intOf(p, "interval") ?? 1, days.map((d) => DAYS.indexOf(String(d).toLowerCase()) + 1)), day = intOf(p, "dayOfMonth") ?? 0;
  const end = text(object(v.range), "type") || "noEnd";
  return [{ ...rule, day: day > 0 && kind.startsWith("absolute") ? day : null }, !kind.startsWith("relative") && end === "noEnd"];
}

/** `home` is the default list of Asterleo. */
export function convert(lists: Row[], home: string): TodoData {
  const rows: Record<"lists" | "tasks" | "steps", Row[]> = { lists: [], tasks: [], steps: [] }, look = { recurrence: [] as string[], attachments: [] as string[], files: [] as TodoData["files"] };
  lists.forEach((list, i) => {
    const kind = text(list, "wellknownListName"), items = objects(list.tasks), own = kind === "defaultList";
    if (kind === "flaggedEmails" && !items.length) return; // everybody has this list, and few use it
    const listId = own ? home : idOf(text(list, "id"));
    // Microsoft does not say when a list was changed.
    if (!own) rows.lists.push({ id: listId, name: text(list, "displayName"), position: i + 1, show_completed: true, created_at: 1, updated_at: 1 });
    // To Do puts new tasks at the top.
    const dated = (xs: Row[]): [Moment, Row][] => xs.map((x) => [written(text(x, "createdDateTime")) ?? 0, x]);
    dated(items).sort((a, b) => b[0] - a[0]).forEach(([at, t], n) => {
      const id = idOf(text(t, "id")), changed = written(text(t, "lastModifiedDateTime")) ?? at, done = text(t, "status") === "completed", due = inside(t, "dueDateTime"), [rule, exact] = ruleOf(object(t.recurrence));
      if (!exact) look.recurrence.push(id);
      if (t.hasAttachments === true) {
        look.attachments.push(id);
        look.files.push({ task: id, place: `lists/${encodeURIComponent(text(list, "id"))}/tasks/${encodeURIComponent(text(t, "id"))}` });
      }
      rows.tasks.push({
        id, list_id: listId, title: text(t, "title"), note: noteOf(object(t.body)), is_completed: done, is_important: text(t, "importance") === "high",
        completed_at: done ? (inside(t, "completedDateTime") ?? changed) : null, due_date: due === null ? null : isoDay(dateOf(due)),
        reminder_at: t.isReminderOn === true ? inside(t, "reminderDateTime") : null, recurrence: rule && encodeRule(rule), position: n, created_at: at, updated_at: changed,
      });
      dated(objects(t.checklistItems)).sort((a, b) => a[0] - b[0]).forEach(([, s], position) => rows.steps.push({
        id: idOf(`${text(t, "id")}/${text(s, "id")}`), task_id: id, title: text(s, "displayName"), is_completed: s.isChecked === true, position, created_at: at, updated_at: changed,
      }));
    });
  });
  return { rows: (["lists", "tasks", "steps"] as const).flatMap((t) => rows[t].map((r): [Table, Row] => [t, r])), ...look };
}

// A repeated import

/** What belongs together. A repeated import looks at each of these parts on its own. */
const partsOf = (t: Table): string[][] => (t === "lists" ? [["name"]]
  : t === "tasks" ? [["title"], ["note"], ["is_completed", "completed_at"], ["is_important"], ["due_date", "recurrence"], ["reminder_at"]] : [["title"], ["is_completed"]]);

function markOf(row: Row, part: string[]): string {
  const texts = part.filter((f) => f !== "completed_at").map((f) => {
    const v = row[f];
    return typeof v === "string" ? v : typeof v === "boolean" ? String(Number(v)) : typeof v === "number" ? String(Math.trunc(v)) : "";
  });
  return urlSafe(sha256(texts.join("/")).subarray(0, 3));
}

/** The field `todo`: four characters for each part as it was in the other app. */
export const marks = (row: Row, t: Table): string => partsOf(t).map((p) => markOf(row, p)).join("");

/** The fields that a repeated import changes in this row. What has been changed only here stays. If a part has been changed in
 * both apps, the later change wins, but of two notes nothing is lost. */
export function imported(old: Row, row: Row, t: Table): Row {
  const before = text(old, "todo"), now = marks(row, t), fields: Record<string, Json> = {};
  partsOf(t).forEach((part, i) => {
    const was = before.slice(i * 4, i * 4 + 4), there = now.slice(i * 4, i * 4 + 4), here = markOf(old, part);
    if (there === was || there === here) return;
    if (was === here || stamp(row, part[0]) > stamp(old, part[0])) for (const f of part) fields[f] = row[f] ?? null;
    if (part[0] === "note" && was !== here) fields.note = shortNote(joinText(text(old, "note"), text(row, "note")));
  });
  if (now !== before) fields.todo = now;
  return fields;
}
