/** What the browser keeps for the program and how its windows agree with each other. */

import { base64, random, unbase64, utf8 } from "./core/hash.ts";
import type { Chest } from "./core/files.ts";
import type { KeptKeys } from "./core/keys.ts";
import type { Safe, Shelf } from "./core/store.ts";

const STORES = ["file", "safe", "photos", "parts"] as const;
type Stores = (typeof STORES)[number];
let opened: Promise<IDBDatabase> | null = null;

function open(): Promise<IDBDatabase> {
  return (opened ??= new Promise((done, fail) => {
    const request = indexedDB.open("asterleo", 2);
    request.onupgradeneeded = () => STORES.forEach((s) => request.result.objectStoreNames.contains(s) || request.result.createObjectStore(s));
    request.onsuccess = () => {
      request.result.onclose = request.result.onversionchange = () => {
        request.result.close();
        opened = null;
      };
      done(request.result);
    };
    request.onerror = () => {
      opened = null;
      fail(request.error);
    };
  }));
}

/** Resolves when the browser has written it to the disk. */
async function change(store: Stores, body: (s: IDBObjectStore) => void): Promise<void> {
  const db = await open();
  await new Promise<void>((done, fail) => {
    const t = db.transaction(store, "readwrite", { durability: "strict" });
    t.oncomplete = () => done();
    t.onerror = t.onabort = () => fail(t.error);
    body(t.objectStore(store));
  });
}

async function get<T>(store: Stores, key: IDBValidKey): Promise<T | undefined> {
  const db = await open();
  return new Promise((done, fail) => {
    const r = db.transaction(store).objectStore(store).get(key);
    r.onsuccess = () => done(r.result as T | undefined);
    r.onerror = () => fail(r.error);
  });
}

/** Messages between the windows. One does not hear itself. */
export type Note = "data" | "safe" | "work";
const channel = new BroadcastChannel("asterleo");
export const tell = (what: Note): void => channel.postMessage(what);
export const hear = (heard: (what: Note) => void): void => void (channel.onmessage = (m) => heard(m.data as Note));

/** The data file lies in the browser encrypted, with a key that the browser does not give out. */
export class BrowserShelf implements Shelf {
  readonly #key: CryptoKey;
  constructor(key: CryptoKey) { this.#key = key; }

  lock<T>(body: () => Promise<T>): Promise<T> { return navigator.locks.request("asterleo-data", body) as Promise<T>; }

  async read(): Promise<{ stamp: number; text: string } | null> {
    const file = await get<{ stamp: number; iv: Uint8Array<ArrayBuffer>; data: ArrayBuffer }>("file", "data");
    if (!file) return null;
    const data = await crypto.subtle.decrypt({ name: "AES-GCM", iv: file.iv }, this.#key, file.data);
    return { stamp: file.stamp, text: new TextDecoder().decode(data) };
  }

  async write(stamp: number, text: string): Promise<void> {
    const iv = random(12), data = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, this.#key, utf8(text));
    await change("file", (s) => s.put({ stamp, iv, data }, "data"));
  }
}

export class BrowserSafe implements Safe {
  #known = new Map<string, unknown>();
  #writing: Promise<unknown> = Promise.resolve();
  /** Something has changed in another window. */
  changed: () => void = () => {};

  static async open(): Promise<BrowserSafe> {
    const safe = new BrowserSafe();
    await safe.load();
    return safe;
  }

  async load(): Promise<void> {
    await this.#writing;
    const db = await open();
    this.#known = await new Promise((done, fail) => {
      const s = db.transaction("safe").objectStore("safe"), keys = s.getAllKeys(), values = s.getAll();
      values.onsuccess = () => done(new Map(keys.result.map((k, i) => [k as string, values.result[i]])));
      values.onerror = () => fail(values.error);
    });
  }

  #put(key: string, value: unknown): void {
    if (value === null) this.#known.delete(key);
    else this.#known.set(key, value);
    this.#writing = this.#writing.then(() => change("safe", (s) => (value === null ? s.delete(key) : s.put(value, key)))).then(() => tell("safe"), () => {});
  }

  /** Things that concern the key happen in one window at a time, and every window knows what the others have done. */
  gate = <T>(body: () => Promise<T>): Promise<T> => navigator.locks.request("asterleo-key", async () => {
    await this.load();
    try { return await body(); } finally { await this.#writing; }
  }) as Promise<T>;

  /** The key of the data file */
  async local(): Promise<CryptoKey> {
    return await navigator.locks.request("asterleo-local", async () => {
      const known = await get<CryptoKey>("safe", "local");
      if (known) return known;
      const made = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
      await change("safe", (s) => s.put(made, "local"));
      return made;
    });
  }

  get token(): string | null { return (this.#known.get("token") as string) ?? null; }
  setToken(token: string | null): void { this.#put("token", token); }
  keys(account: string): KeptKeys | null { return (this.#known.get(`keys ${account}`) as KeptKeys) ?? null; }
  setKeys(account: string, keys: KeptKeys | null): void { this.#put(`keys ${account}`, keys); }
  code(account: string): string | null { return (this.#known.get(`code ${account}`) as string) ?? null; }
  setCode(account: string, code: string | null): void { this.#put(`code ${account}`, code); }
}

/** Parts of files that wait to be sent, sealed with the keys of the files */
export class BrowserChest implements Chest {
  put(id: string, n: number, part: Uint8Array<ArrayBuffer>): Promise<void> { return change("parts", (s) => s.put(part, [id, n])); }
  async get(id: string, n: number): Promise<Uint8Array<ArrayBuffer> | null> { return (await get<Uint8Array<ArrayBuffer>>("parts", [id, n])) ?? null; }
  drop(id: string): Promise<void> { return change("parts", (s) => s.delete(IDBKeyRange.bound([id], [id, []]))); }

  async ids(): Promise<string[]> {
    const db = await open();
    return new Promise((done, fail) => {
      const r = db.transaction("parts").objectStore("parts").getAllKeys();
      r.onsuccess = () => done([...new Set(r.result.map((k) => (k as [string, number])[0]))]);
      r.onerror = () => fail(r.error);
    });
  }
}

/** The browser stores a file like any other download. It is never opened here: a page inside it would be part of the program. */
export function download(name: string, content: Blob): void {
  const a = document.createElement("a");
  [a.href, a.download] = [URL.createObjectURL(content), name];
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 60_000);
}

/** Only one window talks to the server, the one that the user looks at. */
export class Leader {
  readonly #start: () => () => void;
  #stop: (() => void) | null = null;
  #queue: AbortController | null = null;

  constructor(start: () => () => void) {
    this.#start = start;
    this.#ask(false);
    const visible = (): void => { if (document.visibilityState === "visible" && !this.leads) this.#ask(true); };
    document.addEventListener("visibilitychange", visible);
    visible();
  }

  get leads(): boolean { return this.#stop !== null; }

  #ask(steal: boolean): void {
    this.#queue?.abort();
    this.#queue = steal ? null : new AbortController();
    const until = (): Promise<never> => {
      this.#stop = this.#start();
      return new Promise<never>(() => {});
    };
    navigator.locks.request("asterleo-live", steal ? { steal: true } : { signal: this.#queue!.signal }, until).catch(() => {
      if (!this.#stop) return; // it was only waiting
      this.#stop();
      this.#stop = null;
      this.#ask(false);
    });
  }
}

// Photos behind the tasks stay in this browser.

export async function savePhoto(name: string, file: Blob): Promise<void> {
  const picture = await createImageBitmap(file), scale = Math.min(1, 2560 / Math.max(picture.width, picture.height));
  const canvas = new OffscreenCanvas(Math.round(picture.width * scale), Math.round(picture.height * scale));
  canvas.getContext("2d")!.drawImage(picture, 0, 0, canvas.width, canvas.height); // without the place and other details
  const blob = await canvas.convertToBlob({ type: "image/jpeg", quality: 0.85 });
  await change("photos", (s) => s.put(blob, name));
}
const addresses = new Map<string, string>();
export async function photo(name: string): Promise<string | null> {
  const known = addresses.get(name), blob = known ? null : await get<Blob>("photos", name);
  if (blob) addresses.set(name, URL.createObjectURL(blob));
  return addresses.get(name) ?? null;
}
export async function deletePhoto(name: string): Promise<void> {
  URL.revokeObjectURL(addresses.get(name) ?? "");
  addresses.delete(name);
  await change("photos", (s) => s.delete(name));
}

/** What a page has to remember while the user is at Google or Microsoft. Only this window sees it. */
export const journey = {
  begin(content: object): void { sessionStorage.setItem("journey", base64(utf8(JSON.stringify(content)))); },
  end<T>(): T | null {
    const text = unbase64(sessionStorage.getItem("journey") ?? "");
    sessionStorage.removeItem("journey");
    return text?.length ? (JSON.parse(new TextDecoder().decode(text)) as T) : null;
  },
};
