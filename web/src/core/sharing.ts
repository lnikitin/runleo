/** What a device does with shared lists. All this needs a connection. The server side is rust/server/src/spaces.rs. */

import { ApiError, type Who } from "./api.ts";
import type { Database } from "./database.ts";
import { Step, Task } from "./entities.ts";
import { hex, random } from "./hash.ts";
import type { Keys } from "./keys.ts";
import { type Link, type Pair, linkText, newPair, openKey, sealKey } from "./links.ts";
import { type Json, type Row, SHARED, type Table, intOf, isDeleted, textOf, without } from "./rows.ts";
import { Rows, each } from "./rowstore.ts";
import { PLACE } from "./shared.ts";
import type { Syncer } from "./sync.ts";

/** A shared list as somebody sees it who only has the link */
export interface Look extends Seen { link: Link; store: Rows }
export interface Seen { name: string; people: string[]; tasks: Task[]; steps: Step[] }

/** Who has access to a shared list, as the server says, the owner first. `open`: whoever has the link can join. */
export interface Members { people: { id: string; name: string; isOwner: boolean; isMe: boolean }[]; open: boolean }

const status = (e: unknown): string => (e instanceof ApiError ? (e.problem === "needsKey" ? "409" : e.problem === "server" ? e.detail : e.problem) : "?");
const membersOf = (info: Row): string[] => (Array.isArray(info.members) ? info.members.filter((m) => typeof m === "string") : []);

/** The rows that go together with a request, so that nobody ever sees the list without them */
async function first(keys: Keys, people: Row[], list?: Row): Promise<Json> {
  const rows: [Table, Row][] = [...people.map((r): [Table, Row] => ["people", r]), ...(list ? [["lists", list] as [Table, Row]] : [])];
  await keys.learn(rows.map(([t, r]) => [t, textOf(r, "id")]));
  return Promise.all(rows.map(async ([t, r]) => ({ id: keys.name(t, textOf(r, "id")), rev: 0, data: await keys.seal(t, r) })));
}

/** With which a member introduces themselves: to whom a new secret is sealed, and how they are called */
function card(db: Database, member: string, name: string, key: string): Row {
  const now = db.time() + db.clock;
  return { id: member, name, key, deleted: false, created_at: now, updated_at: now };
}

export class Sharing {
  readonly #syncer: Syncer;
  constructor(syncer: Syncer) { this.#syncer = syncer; }

  get #db(): Database { return this.#syncer.store.db; }
  get #who(): Who {
    const token = this.#syncer.safe.token;
    if (!token) throw new ApiError("unauthorized");
    return { token };
  }
  #space(list: string, action = "", body?: Json): Promise<Row> { return this.#syncer.api().call(`spaces/${list}${action && `/${action}`}`, body, this.#who); }
  /** An edit after a request, unless the user has signed out in the meantime */
  #edit(session: string, body: (db: Database) => void): void {
    this.#syncer.store.edit((db) => {
      if (db.session === session) body(db);
    });
  }

  // Part of the sync

  /** The server hears that the user has left a list or does not share it any more. */
  async passOnLeaving(): Promise<void> {
    const { session } = this.#db, left = this.#db.main.all("spaces").filter((r) => isDeleted(r) && r.done === false).map((r) => textOf(r, "id")).sort();
    for (const list of left) {
      await this.#space(list, "leave", {});
      this.#edit(session, (db) => db.write(null, "spaces", list, { done: true }));
    }
  }

  /** False if the list is not here any more or cannot be synced now */
  async sync(list: string, check: boolean): Promise<boolean> {
    for (let n = 0; n < 4; n++) {
      const { session } = this.#db;
      try {
        return await this.#syncer.exchange(list, check);
      } catch (e) {
        if (status(e) === "410") {
          this.#edit(session, (db) => db.forget(list, true));
          return false;
        }
        if (!["404", "409"].includes(status(e))) throw e;
        if (!(await this.#repair(list, status(e) === "409"))) return false;
      }
    }
    return false;
  }

  /** The server does not know the list or the member, or it has another key. True if it is worth trying again. */
  async #repair(list: string, known: boolean): Promise<boolean> {
    const db = this.#db, { session } = db, s = db.shared.get(list), mine = db.main.live("spaces", list);
    if (!s || !mine) return false;
    const { secret, store } = s, member = textOf(mine, "member"), owner = mine.owner === true, epoch = intOf(mine, "epoch") ?? 1, keys = await this.#syncer.keysOf(secret);
    const me: Row = { ...(store.row("people", member) ?? card(db, member, "", textOf(mine, "public"))), deleted: false };
    // Without it this device has never seen the list, and another one has to make it again.
    const row = store.row("lists", list);
    const create = async (): Promise<Row> => this.#syncer.api().call("spaces", { id: list, member, key: keys.check, epoch, word: keys.word, items: await first(keys, [me], row) }, this.#who);
    /** Whether the server has done it */
    const tried = (request: Promise<Row>): Promise<boolean> => request.then(() => true, (e) => {
      if (status(e) === "offline") throw e;
      return false;
    });
    if (!known) {
      // It was restored from a copy that is older than the list or than the member.
      if (owner && !row) return false;
      const done = await tried(owner ? create() : this.#space(list, "join", { word: keys.word, member, items: await first(keys, [me]) }));
      if (done) this.#edit(session, (db) => db.store(list)?.startOver());
      return done; // the owner has to be first; until then the list stays as it is
    }
    let info: Row;
    try {
      info = await this.#space(list);
    } catch (e) {
      if (e instanceof ApiError && e.problem === "server") return true; // it is gone, and the next attempt finds that out
      throw e;
    }
    if (info.key === keys.check) return true;
    const there = intOf(info, "epoch") ?? 0;
    if (there < epoch) {
      // The copy is older than the present key.
      if (!owner || !row) return false;
      await this.#changeKey(list, info, secret, epoch, membersOf(info).filter((m) => isDeleted(store.row("people", m) ?? {})));
      return true;
    }
    const sealer = textOf(info, "sealer"), theirs = sealer === mine.keeper ? textOf(mine, "keeper_key") : textOf(store.row("people", sealer) ?? {}, "key"), envelope = textOf(info, "envelope");
    const fresh = envelope && (await openKey({ private: textOf(mine, "private"), public: textOf(mine, "public") }, theirs, list, textOf(info, "key"), envelope));
    if (fresh) {
      this.#edit(session, (db) => db.newSecret(list, fresh, there));
      return true;
    }
    // Two devices of the owner have begun to share the list at the same moment, and nothing is in it yet.
    const settled = owner && !!row && !envelope && (await tried(create()));
    this.#edit(session, (db) => {
      const now = db.shared.get(list);
      if (now?.secret === secret && now.locked === settled) [now.locked, now.store.touched] = [!settled, true];
    });
    return settled;
  }

  async #changeKey(list: string, info: Row, secret: string, epoch: number, remove: string[]): Promise<void> {
    const db = this.#db, { session } = db, store = db.store(list), mine = db.main.live("spaces", list), keys = await this.#syncer.keysOf(secret), envelopes: Record<string, string> = {};
    if (!store || !mine) throw new ApiError("server", "410");
    const pair = { private: textOf(mine, "private"), public: textOf(mine, "public") };
    for (const m of membersOf(info).filter((m) => !remove.includes(m))) {
      const envelope = await sealKey(pair, m === mine.member ? pair.public : textOf(store.row("people", m) ?? {}, "key"), list, secret, keys.check);
      if (envelope) envelopes[m] = envelope; // without a key this member needs a new link
    }
    const items = await first(keys, store.allLive("people").filter((r) => !remove.includes(textOf(r, "id"))), store.row("lists", list));
    await this.#space(list, "key", { key: keys.check, epoch, word: keys.word, replaces: info.key, envelopes, remove, items });
    this.#edit(session, (db) => {
      for (const m of remove) db.write(list, "people", m, { deleted: true });
      db.newSecret(list, secret, epoch);
    });
  }

  // What the user does

  /** The list `list` of the account is shared from now on. `name` is what the others see of the user. */
  async share(list: string, name: string, secret = hex(random(16)), member = hex(random(16)), pair?: Pair): Promise<void> {
    await this.#syncer.sync();
    const own = pair ?? (await newPair()), db = this.#db, { session } = db;
    if (db.shared.has(list)) return; // another device of the user was faster
    const found = db.main.live("lists", list);
    if (!found || found.is_default === true) throw new ApiError("server", "410");
    const keys = await this.#syncer.keysOf(secret), epoch = (intOf(db.main.row("spaces", list) ?? {}, "epoch") ?? 0) + 1;
    const row = without(found, "is_default", "moved"), common = without(row, ...PLACE), me = card(db, member, name, own.public);
    await this.#syncer.api().call("spaces", { id: list, key: keys.check, epoch, word: keys.word, member, items: await first(keys, [me], common) }, this.#who);
    this.#edit(session, (db) => {
      if (!db.main.live("lists", list)) return;
      db.enter(list, secret, { epoch, member, private: own.private, public: own.public, keeper: member, keeper_key: own.public, owner: true, ...Object.fromEntries(PLACE.map((f) => [f, row[f] ?? null])) });
      db.store(list)!.put("people", me);
      db.bringIn(list, "lists", common);
      db.write(null, "lists", list, { deleted: true, moved: list });
      for (const t of db.main.allLive("tasks")) if (t.list_id === list) db.moveTask(textOf(t, "id"), list);
    });
    await this.#syncer.sync();
  }

  /** The link to a shared list. It leads to the web version if the server knows one, and otherwise to this one. */
  async link(list: string, here: string): Promise<string> {
    const web = await this.#syncer.api().authOptions().then((o) => o.web, () => ""), secret = this.#db.shared.get(list)?.secret;
    if (!secret) throw new ApiError("server", "410");
    return linkText({ list, secret }, web || here);
  }

  /** What is behind a link, for somebody who has not joined yet */
  async look(link: Link, server = this.#db.server): Promise<Look> {
    const keys = await this.#syncer.keysOf(link.secret), store = new Rows(SHARED, each(() => 0));
    await this.lookAgain(store, link, keys, server);
    return { link, store, ...seen(store, link.list) };
  }

  keysOf(link: Link): Promise<Keys> { return this.#syncer.keysOf(link.secret); }

  async lookAgain(store: Rows, link: Link, keys: Keys, server: string): Promise<void> {
    const api = this.#syncer.api(server);
    for (;;) {
      const reply = await api.sync(link.list, keys, store.cursor, [], { word: keys.word }, false);
      if (reply.more && reply.cursor === store.cursor) throw new ApiError("notAsterleo");
      await keys.learn([...(reply.damaged.size || reply.newer.size ? store.names() : []), ...reply.items.map(([t, r]) => [t, textOf(r, "id")] as const)]);
      store.mergeAll(reply, [], keys);
      if (!reply.more) return;
    }
  }

  /** The user becomes a member of the list behind the link. */
  async join(link: Link, name: string, member = hex(random(16)), pair?: Pair): Promise<void> {
    await this.#syncer.sync();
    const { list, secret } = link, { session } = this.#db, known = this.#db.shared.get(list);
    if (known && !known.locked) return;
    if (this.#db.main.live("lists", list)) throw new ApiError("server", "409"); // a list of the account
    // First only as a visitor: so the key of the owner is known before anybody can change it.
    const own = pair ?? (await newPair()), look = await this.look(link), keys = await this.#syncer.keysOf(secret), me = card(this.#db, member, name, own.public);
    const info = await this.#space(list, "join", { word: keys.word, member, items: await first(keys, [me]) }), owner = textOf(info, "owner");
    this.#edit(session, (db) => {
      const bottom = db.lists.reduce((m, x) => Math.max(m, x.position), 0) + 1;
      db.enter(list, secret, {
        epoch: intOf(info, "epoch"), member, private: own.private, public: own.public, owner: owner === member, position: bottom, show_completed: true,
        keeper: owner, keeper_key: owner === member ? own.public : textOf(look.store.row("people", owner) ?? {}, "key"), // whose new secrets are to be trusted from now on
      });
      const store = db.store(list)!;
      for (const t of SHARED) for (const r of look.store.all(t)) if (!store.row(t, textOf(r, "id"))) store.keep(t, textOf(r, "id"), r);
      store.put("people", me);
    });
    await this.#syncer.sync();
  }

  async members(list: string): Promise<Members> {
    const info = await this.#space(list), names = new Map(this.#db.people(list).map((p) => [p.id, p.name]));
    return { people: membersOf(info).map((id) => ({ id, name: names.get(id) ?? "", isOwner: id === info.owner, isMe: id === info.member })), open: info.open === true };
  }

  /** Takes the list away from these members, and gives the others a new secret. Without a name only the link changes. */
  async remove(list: string, who: string[], secret = hex(random(16))): Promise<void> {
    await this.#syncer.sync();
    const info = await this.#space(list), known = intOf(this.#db.main.row("spaces", list) ?? {}, "epoch") ?? 0;
    await this.#changeKey(list, info, secret, Math.max(known, intOf(info, "epoch") ?? 0) + 1, membersOf(info).filter((m) => who.includes(m)));
    await this.#syncer.sync();
  }

  /** Switches the link on or off. Those who have joined stay. */
  async setOpen(list: string, open: boolean): Promise<void> { await this.#space(list, "open", { open }); }

  /** A member leaves the list. If it is the owner, the others lose it, and with `keep` it is a list of the account again. */
  async leave(list: string, keep: boolean): Promise<void> {
    await this.#syncer.sync();
    const { session } = this.#db;
    if (!this.#db.shared.has(list)) return;
    if (!this.#db.owns(list)) {
      this.#edit(session, (db) => db.write(list, "people", db.member(list), { deleted: true }));
      await this.#syncer.exchange(list, false).catch((e) => {
        if (["offline", "unauthorized", "moved"].includes(status(e))) throw e;
      });
    }
    this.#edit(session, (db) => {
      const row = db.store(list)?.row("lists", list), mine = db.main.row("spaces", list) ?? {};
      if (row && keep && db.owns(list)) {
        db.bringIn(null, "lists", row, Object.fromEntries(PLACE.map((f) => [f, mine[f] ?? null])));
        for (const t of db.store(list)!.allLive("tasks")) db.moveTask(textOf(t, "id"), list);
      }
      db.forget(list, false);
    });
    await this.#syncer.sync();
  }
}

/** What somebody sees who only has the link */
export function seen(store: Rows, list: string): Seen {
  const inOrder = <T extends { id: string; position: number }>(all: T[]): T[] => all.sort((a, b) => a.position - b.position || (a.id < b.id ? -1 : 1));
  const tasks = inOrder(store.allLive("tasks").map((r) => new Task(r))), steps = inOrder(store.allLive("steps").map((r) => new Step(r)));
  return { name: textOf(store.row("lists", list) ?? {}, "name"), people: store.allLive("people").map((r) => textOf(r, "name")), tasks, steps };
}
