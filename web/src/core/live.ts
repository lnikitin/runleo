import { ApiError } from "./api.ts";
import type { Syncer } from "./sync.ts";

/** Whoever waits for the bell wakes up when it rings. A ring while nobody waits is not lost. */
class Bell {
  #rung = false;
  #wake: (() => void) | null = null;

  ring(): void {
    this.#rung = true;
    this.#wake?.();
  }
  reset(): void { this.#rung = false; }

  /** Resolves after a ring or after `limit` milliseconds. */
  async wait(limit?: number): Promise<void> {
    if (!this.#rung) {
      let timer: ReturnType<typeof setTimeout> | undefined;
      await new Promise<void>((go) => {
        this.#wake = go;
        if (limit !== undefined) timer = setTimeout(go, limit);
      });
      clearTimeout(timer);
      this.#wake = null;
    }
    this.#rung = false;
  }
}

/** Keeps the data of an open window up to date: sends every edit at once and hears from the server about those of others. */
export class Live {
  readonly #syncer: Syncer;
  readonly #report: (error: unknown) => void;
  /** There is something to send or to fetch. */
  readonly #work = new Bell();
  /** A sync has succeeded. */
  readonly #connected = new Bell();
  #line: WebSocket | null = null;
  #over = false;
  /** Something is done for files. */
  #busy = false;
  /** When the server was asked how much room there is */
  #asked = 0;

  /** `report` gets the error of every sync, or null. */
  constructor(syncer: Syncer, report: (error: unknown) => void) {
    this.#syncer = syncer;
    this.#report = report;
    void this.#exchange();
    void this.#listen();
  }

  nudge(): void { this.#work.ring(); }

  /** The computer has woken up or moved to another network: the old connection may be dead without anyone noticing. */
  reconnect(): void {
    this.#line?.close();
    this.#work.ring();
  }

  stop(): void {
    this.#over = true;
    this.#line?.close();
    this.#work.ring();
    this.#connected.ring();
  }

  async #exchange(): Promise<void> {
    let pause = 0, lastCheck = 0;
    while (!this.#over) {
      const now = Date.now(), check = now - lastCheck > 6 * 3_600_000;
      let error: unknown = null;
      try {
        await this.#syncer.sync(check);
        if (check) lastCheck = now;
      } catch (e) {
        error = e;
      }
      if (this.#over) return;
      this.#report(error);
      if (!error) {
        pause = 0;
        this.#connected.ring();
        void this.#files();
        await this.#work.wait();
        continue;
      }
      const problem = error instanceof ApiError ? error.problem : null;
      if (problem === "tooManyRequests") pause = 20;
      else if (problem === "needsKey" || problem === "oldApp" || problem === "moved") pause = 30; // only the user can help
      else pause = Math.min(Math.max(pause * 2, 0.3), 30);
      // Without a connection it is tried again and again. An edit does not have to wait for the next attempt.
      await this.#work.wait(pause * 1000 * (1 + Math.random() / 2));
    }
  }

  /** Files are sent beside the changes: a large one does not hold them up. */
  async #files(): Promise<void> {
    const { files } = this.#syncer;
    if (this.#busy) return;
    this.#busy = true;
    files.arrived = () => this.#work.ring();
    if (this.#syncer.store.db.uploads.some((u) => u.problem === "full")) this.#asked = 0; // the user may have deleted something
    for (let pause = 0.5; !this.#over; pause = Math.min(pause * 2, 30)) try {
      const now = Date.now();
      if (!this.#syncer.store.db.room || now - this.#asked > 6 * 3_600_000) {
        await files.askRoom();
        await files.tidy();
        this.#asked = now;
      }
      await files.send();
      break;
    } catch (e) {
      if (e instanceof ApiError && ["unauthorized", "oldApp", "moved"].includes(e.problem)) break;
      await new Promise((go) => setTimeout(go, pause * 1000));
    }
    this.#busy = false;
  }

  /** Keeps a connection open over which the server tells about changes of other devices. */
  async #listen(): Promise<void> {
    let failures = 0;
    for (;;) {
      await this.#connected.wait();
      if (this.#over) return;
      // Without an account it waits for the next sync, which comes after signing in.
      const heard = await this.#hear();
      if (heard === null) continue;
      // If only this connection does not work, a sync at growing intervals takes its place.
      if (heard) failures = 0;
      else if (failures) await new Promise((go) => setTimeout(go, Math.min(125 * 2 ** Math.min(failures, 8), 30_000)));
      failures++;
      this.#connected.reset();
      this.#work.ring();
    }
  }

  /** Resolves when the connection has ended: whether the server has said anything. */
  #hear(): Promise<boolean | null> {
    const { store, safe } = this.#syncer, keys = this.#syncer.keys(), token = safe.token;
    if (!token || !keys) return Promise.resolve(null);
    return new Promise((over) => {
      const line = new WebSocket(`${store.db.server.replace(/^http/, "ws")}/api/live?key=${keys.check}`, ["asterleo", token]);
      let heard = false, asked = true, timer: ReturnType<typeof setTimeout>;
      const end = (): void => {
        clearTimeout(timer);
        line.onopen = line.onmessage = line.onclose = line.onerror = null;
        line.close();
        if (this.#line === line) this.#line = null;
        over(heard);
      };
      // The first message comes right away. Later the server answers a ping from time to time: networks forget a silent
      // connection, some of them after half a minute.
      const watch = (): void => {
        clearTimeout(timer);
        timer = setTimeout(() => {
          if (asked) return end();
          asked = true;
          line.send("ping");
          watch();
        }, asked ? 12_000 : 25_000);
      };
      this.#line = line;
      line.onclose = line.onerror = end;
      line.onmessage = (m) => {
        [heard, asked] = [true, false];
        watch();
        if (m.data !== "pong" && store.db.isNews(JSON.parse(String(m.data)))) this.#work.ring();
      };
      watch();
    });
  }
}
