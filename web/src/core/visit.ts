import type { Keys } from "./keys.ts";
import type { Link } from "./links.ts";
import { type Look, type Sharing, seen } from "./sharing.ts";
import type { Rows } from "./rowstore.ts";

/** Keeps a shared list up to date for somebody who only has the link and no account. */
export class Visit {
  readonly #sharing: Sharing;
  readonly #link: Link;
  readonly #server: string;
  readonly #report: (look: Look | null, error: unknown) => void;
  #line: WebSocket | null = null;
  #wake: (() => void) | null = null;
  #over = false;

  /** `report` gets what is in the list, or why it cannot be read now. */
  constructor(sharing: Sharing, link: Link, server: string, report: (look: Look | null, error: unknown) => void) {
    [this.#sharing, this.#link, this.#server, this.#report] = [sharing, link, server, report];
    void this.#run();
  }

  /** The user wants to see it now. */
  again(): void { this.#line ? this.#line.close() : this.#wake?.(); }

  stop(): void {
    this.#over = true;
    this.#line?.close();
    this.#wake?.();
  }

  async #run(): Promise<void> {
    let store: Rows | null = null, pause = 0;
    while (!this.#over) {
      try {
        const keys = await this.#sharing.keysOf(this.#link), first: Look = await this.#sharing.look(this.#link, this.#server);
        store = first.store;
        if (this.#over) return;
        this.#report(first, null);
        if (await this.#listen(store, keys)) pause = 0;
      } catch (e) {
        if (this.#over) return;
        this.#report(null, e);
      }
      pause = Math.min(Math.max(pause * 2, 1), 60);
      if (!this.#over) {
        await new Promise<void>((go) => {
          this.#wake = go;
          setTimeout(go, pause * 1000 * (1 + Math.random() / 2));
        });
      }
      this.#wake = null;
    }
  }

  /** Resolves when the connection has ended: whether the server has said anything. */
  #listen(store: Rows, keys: Keys): Promise<boolean> {
    return new Promise((over) => {
      const line = new WebSocket(`${this.#server.replace(/^http/, "ws")}/api/spaces/${this.#link.list}/live`, ["asterleo", keys.word]);
      let heard = false, asked = false, busy = false, latest = 0;
      const pulse = setInterval(() => {
        if (asked) return end();
        asked = true;
        if (line.readyState === WebSocket.OPEN) line.send("ping");
      }, 25_000);
      const end = (): void => {
        clearInterval(pulse);
        line.onmessage = line.onclose = line.onerror = null;
        line.close();
        this.#line = null;
        over(heard);
      };
      const read = async (): Promise<void> => {
        if (busy) return;
        busy = true;
        try {
          while (latest > store.revision && !this.#over) await this.#sharing.lookAgain(store, this.#link, keys, this.#server);
          if (!this.#over) this.#report({ link: this.#link, store, ...seen(store, this.#link.list) }, null);
        } catch {
          end(); // the next round finds out why
        }
        busy = false;
      };
      this.#line = line;
      line.onclose = line.onerror = end;
      line.onmessage = (m) => {
        [heard, asked] = [true, false];
        const rev = m.data === "pong" ? 0 : (JSON.parse(String(m.data)) as { rev?: number }).rev;
        if (typeof rev === "number" && rev > latest) latest = rev;
        if (latest > store.revision) void read();
      };
    });
  }
}
