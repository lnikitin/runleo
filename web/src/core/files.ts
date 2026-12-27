/** Files of tasks: how they are sealed and named, which of them a row has, and how they get to the server and back.
 * server/tools/asterleo.py explains the fields, rust/server/src/files.rs the requests.
 *
 * A file that the user adds is sealed at once and its parts are kept in the browser, so they can be sent later. The field of the task
 * is written when all of them have arrived: whoever sees the name can also get the file. */

import { ApiError } from "./api.ts";
import type { Database } from "./database.ts";
import type { Moment } from "./day.ts";
import { hex, random, unUrlSafe, urlSafe, utf8 } from "./hash.ts";
import { ImportError, type MicrosoftToDo, type TodoData } from "./import.ts";
import { type Json, type Row, FILE, isDeleted, textOf } from "./rows.ts";
import type { Syncer } from "./sync.ts";

/** Bytes in one part */
const PART = 1 << 20;
/** The server sees the length of a file rounded up to this. */
const GRAIN = 1 << 14;
/** Files of one task */
const MANY = 100;
/** Parts that are on their way at the same time */
const AT_ONCE = 3;

export interface Attachment {
  readonly id: string;
  /** Every system can store it, and it does not pretend to be of another kind. */
  readonly name: string;
  readonly size: number;
  readonly key: string;
  readonly at: Moment;
}

/** Why a file is not sent: it is larger than the server allows, the files of the task are, the user has no room for more, or it cannot
 * be read */
export type NoRoom = "large" | "task" | "full" | "unreadable";

/** A file that is not on the server yet. "sent": the task has it, and the server hears of it with the next sync; "cancelled": the
 * server has to hear of it. */
export interface Upload extends Attachment { readonly task: string; readonly state: "waiting" | "sent" | "cancelled"; readonly problem?: NoRoom }

/** What the server allows for one file, for the files of one task and for all files of the user, and what is taken, in bytes */
export interface Room { readonly used: number; readonly limit: number; readonly file: number; readonly task: number }

// ---------- Names and rows ----------

const HIDDEN = /[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060\u2066-\u2069\ufeff]/g;
const RESERVED = /^(con|prn|aux|nul|com[1-9]|lpt[1-9])$/i;

/** A name that every system can store and that does not pretend to be of another kind. */
export function fileName(given: string): string {
  let name = given.replace(HIDDEN, "").replace(/[/\\:*?"<>|]/g, "_").replace(/^[ .]+|[ .]+$/g, "");
  const dot = name.lastIndexOf("."), ends = dot >= 0 && Array.from(name.slice(dot + 1)).length <= 16, base = Array.from(ends ? name.slice(0, dot) : name);
  while (utf8(base.join("")).length > 180) base.pop(); // systems count bytes
  name = base.join("").replace(/[ .]+$/, "") + (ends ? name.slice(dot) : "");
  return name === "" ? "file" : RESERVED.test(name.split(".")[0]) ? `_${name}` : name;
}

/** What people read: "1.2" and true for MB, or false for KB */
export function sizeText(size: number): [string, boolean] {
  if (size <= 999 * 1024) return [`${Math.max(Math.ceil(size / 1024), 1)}`, false];
  const tenths = Math.floor((size * 10 + (1 << 19)) / PART);
  return [tenths < 100 ? `${Math.floor(tenths / 10)}.${tenths % 10}` : `${Math.floor((size + (1 << 19)) / PART)}`, true];
}

/** Members of a shared list may write what they like, so only what can be a file counts. */
function parse(field: string, v: Json): Attachment | null {
  if (!field.startsWith(FILE) || !/^[0-9a-f]{32}$/.test(field.slice(FILE.length)) || typeof v !== "object" || v === null || Array.isArray(v)) return null;
  const { name, size, key, at } = v;
  if (typeof name !== "string" || typeof size !== "number" || !Number.isInteger(size) || size < 0 || size >= 2 ** 40 || typeof key !== "string" || !/^[\w-]{43}$/.test(key)) return null;
  return { id: field.slice(FILE.length), name: fileName(name), size, key, at: typeof at === "number" ? Math.trunc(at) : 0 };
}

export function filesOf(row: Row): Attachment[] {
  const found = Object.entries(row).flatMap(([f, v]) => parse(f, v) ?? []);
  return found.sort((a, b) => a.at - b.at || (a.id < b.id ? -1 : 1)).slice(0, MANY);
}

/** What the server is told: the files that this row needs. */
export const needed = (row: Row): string[] => (isDeleted(row) ? [] : filesOf(row).map((f) => f.id));

// ---------- Parts ----------

/** How much room a file of `size` bytes takes on the server */
export const lengthOf = (size: number): number => Math.max(Math.ceil(size / GRAIN), 1) * GRAIN;
const partsOf = (size: number): number => Math.ceil(lengthOf(size) / PART);

type About = Pick<Attachment, "id" | "size" | "key">;

async function cipher(f: About, n: number, iv: Uint8Array<ArrayBuffer>, use: KeyUsage): Promise<[AesGcmParams, CryptoKey]> {
  const key = await crypto.subtle.importKey("raw", unUrlSafe(f.key)!, "AES-GCM", false, [use]);
  return [{ name: "AES-GCM", iv, additionalData: utf8(`asterleo/file/1/${f.id}/${n}/${lengthOf(f.size)}`) }, key];
}

/** Part `n`, of which `text` is the content. Nobody can put it in another place or into another file, or cut the file off. */
export async function sealPart(f: About, n: number, text: Uint8Array, iv = random(12)): Promise<Uint8Array<ArrayBuffer>> {
  const whole = new Uint8Array(Math.min(lengthOf(f.size) - n * PART, PART));
  whole.set(text);
  const sealed = new Uint8Array(await crypto.subtle.encrypt(...(await cipher(f, n, iv, "encrypt")), whole)), all = new Uint8Array(13 + sealed.length);
  all[0] = 1;
  all.set(iv, 1);
  all.set(sealed, 13);
  return all;
}

/** null if this is not part `n` of the file. */
export async function openPart(f: About, n: number, sealed: Uint8Array<ArrayBuffer>): Promise<Uint8Array<ArrayBuffer> | null> {
  if (sealed.length < 29 || sealed[0] !== 1) return null;
  try {
    const text = await crypto.subtle.decrypt(...(await cipher(f, n, sealed.slice(1, 13), "decrypt")), sealed.subarray(13));
    return new Uint8Array(text, 0, Math.min(Math.max(f.size - n * PART, 0), text.byteLength));
  } catch {
    return null;
  }
}

// ---------- Sending and getting ----------

/** Where the sealed parts wait that are not on the server yet */
export interface Chest {
  put(id: string, n: number, part: Uint8Array<ArrayBuffer>): Promise<void>;
  get(id: string, n: number): Promise<Uint8Array<ArrayBuffer> | null>;
  drop(id: string): Promise<void>;
  /** Files with parts here */
  ids(): Promise<string[]>;
}

/** Runs `body` for each of the parts, a few of them at once, until one fails for good. */
async function eachPart(parts: number[], body: (n: number) => Promise<void>): Promise<void> {
  const waiting = [...parts];
  let failed = false;
  const work = async (): Promise<void> => {
    for (let n = waiting.shift(); n !== undefined && !failed; n = waiting.shift()) for (let pause = 1; ; pause *= 2) try {
      await body(n);
      break;
    } catch (e) {
      const passing = e instanceof ApiError && (e.problem === "offline" || e.problem === "tooManyRequests");
      if (!passing || pause > 4 || failed) {
        failed = true;
        throw e;
      }
      await new Promise((go) => setTimeout(go, pause * 1000));
    }
  };
  await Promise.all(Array.from({ length: AT_ONCE }, work));
}

export class Files {
  readonly #syncer: Syncer;
  readonly #chest: Chest;
  /** How much of a file has been sent, by its id, from 0 to 1 */
  readonly progress = new Map<string, number>();
  /** Something about the progress has changed. */
  moved: () => void = () => {};
  /** There is something for the next sync. */
  arrived: () => void = () => {};
  #sending = false;

  constructor(syncer: Syncer, chest: Chest) {
    this.#syncer = syncer;
    this.#chest = chest;
  }

  get #db(): Database { return this.#syncer.store.db; }

  /** The user may have deleted files in the meantime, here or on another device: only the server knows how much room there is now. */
  async #check(task: string, size: number): Promise<NoRoom | null> {
    if (this.#db.checkFile(task, size) === "full") await this.askRoom().catch(() => {});
    return this.#db.checkFile(task, size);
  }

  /** Brings the files of the tasks in `data`, which are here already, and resolves to how many. They are sent like any other file.
   * `data.attachments` keeps the tasks whose files have not all come. `progress` is asked before each file: it gets the number of tasks and
   * returns false if the user does not want to go on. */
  async bring(microsoft: MicrosoftToDo, token: string, data: TodoData, progress: (done: number, all: number) => boolean): Promise<number> {
    await this.askRoom().catch(() => {});
    const keys = this.#syncer.keys(), left: string[] = [];
    if (!keys || !this.#db.allowsFiles) return 0;
    let added = 0, goesOn = true;
    for (const [i, { task, place }] of data.files.entries()) {
      const db = this.#db, row = db.main.row("tasks", task), next = (): boolean => progress(i, data.files.length);
      if (!db.main.live("tasks", task)) {
        // A deleted one has no files if the user brings it back. What happens to a task in a shared list is up to its members.
        if (!db.task(task) && row && !filesOf(row).length) left.push(task);
        continue;
      }
      let all = goesOn && next();
      if (all) try {
        for (const f of await microsoft.files(token, place)) {
          const own = await keys.file(f.id);
          if (this.#db.knowsFile(task, own.id)) continue; // here already, or the user has removed it here
          if (next() && !(await this.#check(task, f.size)) && !(await this.add(task, f.name, await microsoft.content(token, place, f.id), own))) added++;
          else all = false;
        }
      } catch (e) {
        goesOn = !(e instanceof ImportError && e.problem === "offline");
        all = false;
      }
      if (!all) left.push(task);
    }
    data.attachments = left;
    return added;
  }

  /** Adds a file to a task. It is sent by send(). Resolves to why that is not possible, or to null. */
  async add(task: string, name: string, content: Blob, own = { id: hex(random(16)), key: urlSafe(random(32)) }): Promise<NoRoom | null> {
    const problem = await this.#check(task, content.size);
    if (problem) return problem;
    const f = { ...own, name: fileName(name), size: content.size };
    try {
      for (let n = 0; n < partsOf(f.size); n++) await this.#chest.put(f.id, n, await sealPart(f, n, new Uint8Array(await content.slice(n * PART, (n + 1) * PART).arrayBuffer())));
    } catch {
      await this.#chest.drop(f.id).catch(() => {});
      return "unreadable";
    }
    this.#syncer.store.edit((db) => db.addUpload(task, f));
    return null;
  }

  /** Sends what is waiting, one file after the other. An upload that has been broken off goes on where it was. */
  async send(): Promise<void> {
    if (this.#sending) return;
    this.#sending = true;
    try {
      let changed = false;
      for (let u = this.#db.nextUpload(); u; u = this.#db.nextUpload()) {
        const { token } = this.#syncer.safe, { id, task } = u, { store } = this.#syncer;
        if (!token) return;
        if (u.state === "waiting" && this.#db.task(task)) {
          let problem: NoRoom | null = null;
          try {
            if (await this.#sendFile(u, token)) {
              store.edit((db) => db.fileArrived(id));
              this.arrived();
            }
          } catch (e) {
            const why = e instanceof ApiError ? e : null;
            problem = why?.problem === "limitReached" ? "large" : why?.detail === "507" ? "full" : why?.problem === "damaged" ? "unreadable" : null;
            if (!problem) throw e;
          } finally {
            this.progress.delete(id);
            this.moved();
          }
          if (problem) store.edit((db) => db.fileProblem(id, problem));
        } else {
          // Cancelled, or somebody has deleted the task in the meantime.
          if (u.state !== "sent" || !this.#db.task(task)?.files.some((f) => f.id === id)) {
            await this.#syncer.api().call(`files/${id}/delete`, {}, { token }).catch((e) => {
              if (!(e instanceof ApiError) || e.problem !== "server") throw e;
            });
          }
          store.edit((db) => db.dropUpload(id));
          await this.#chest.drop(id);
        }
        changed = true;
      }
      if (changed) await this.askRoom();
    } finally {
      this.#sending = false;
    }
  }

  /** False if the user has cancelled it. */
  async #sendFile(f: Upload, token: string): Promise<boolean> {
    const api = this.#syncer.api(), all = partsOf(f.size), r = await api.call(`files/${f.id}`, { size: lengthOf(f.size) }, { token }), have = textOf(r, "have");
    if (have.length !== all) throw new ApiError("notAsterleo");
    const missing = Array.from(have, (x, n) => (x === "1" ? -1 : n)).filter((n) => n >= 0), waits = () => this.#db.uploads.some((u) => u.id === f.id && u.state === "waiting");
    let done = all - missing.length;
    const show = (): void => {
      this.progress.set(f.id, done / all);
      this.moved();
    };
    show();
    await eachPart(missing, async (n) => {
      if (!waits()) return;
      const part = await this.#chest.get(f.id, n);
      if (!part) throw new ApiError("damaged");
      await api.part(f.id, n, token, part);
      done++;
      show();
    });
    return waits();
  }

  async fetch(f: Attachment): Promise<Blob> {
    const { token } = this.#syncer.safe, api = this.#syncer.api(), all = partsOf(f.size), parts: Uint8Array<ArrayBuffer>[] = [];
    if (!token) throw new ApiError("unauthorized");
    let done = 0;
    this.progress.set(f.id, 0);
    this.moved();
    try {
      await eachPart(Array.from({ length: all }, (_, n) => n), async (n) => {
        const part = await api.part(f.id, n, token), text = await openPart(f, n, part);
        if (!text) throw new ApiError(part.length && part[0] !== 1 ? "oldApp" : "damaged");
        parts[n] = text;
        this.progress.set(f.id, ++done / all);
        this.moved();
      });
    } finally {
      this.progress.delete(f.id);
      this.moved();
    }
    return new Blob(parts, { type: "application/octet-stream" });
  }

  /** Asks the server how much room there is. */
  async askRoom(): Promise<void> {
    const { safe, store } = this.#syncer, { token } = safe, { session } = store.db;
    if (!token) return;
    const r = await this.#syncer.api().call("files", undefined, { token }).catch((e) => {
      if (e instanceof ApiError && e.detail === "404") return {} as Row; // an older server
      throw e;
    });
    const n = (f: string): number => (typeof r[f] === "number" ? Math.max(0, r[f]) : 0), room = { used: n("used"), limit: n("limit"), file: n("file"), task: n("task") };
    store.edit((db) => { if (db.session === session) db.setRoom(room); });
  }

  /** Throws away the parts of files that are not waiting any more. */
  async tidy(): Promise<void> {
    for (const id of await this.#chest.ids()) if (!this.#db.uploads.some((u) => u.id === id)) await this.#chest.drop(id);
  }
}
