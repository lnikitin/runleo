import type { Database } from "./database.ts";
import { type Json, type Row, type Table, isDeleted, stamp, textOf } from "./rows.ts";

/** What another member has done in a shared list. The rules are in server/tools/asterleo.py, see happened() and worth_telling(). */
export type Deed = "assigned" | "completed" | "added";
export type Activity = { deed: Deed; who: string; list: string; task: string; title: string; at: number };

type Before = { done: boolean; assignee: string };
/** The tasks of the shared lists as they were before a sync: what of them makes news. Only lists that have been read to the end are here,
 * so that joining a list is not a hundred news. */
export type Known = Map<string, Map<string, Before>>;

const DAY = 86_400_000;

/** `old` is null if there was no such task. */
export function happened(old: Before | null, row: Row, me: string, since: number): [Deed, string, number] | null {
  if (isDeleted(row)) return null;
  const by = (field: string, at: number): string => (textOf(row, field) !== me && at > since ? textOf(row, field) : "");
  const done = row.is_completed === true, mine = textOf(row, "assigned_to") === me, made = !old && !textOf(row, "from");
  const news = (deed: Deed, field: string, on: string): [Deed, string, number] | null => (by(field, stamp(row, on)) ? [deed, by(field, stamp(row, on)), stamp(row, on)] : null);
  return (mine && !done && (made || (old && old.assignee !== me)) && news("assigned", "assigned_by", "assigned_to"))
    || (done && !old?.done && news("completed", "completed_by", "is_completed"))
    || (made && !done && news("added", "created_by", "created_at")) || null;
}

/** Whether the change that this device sends is one that others want to hear of */
export function worthTelling(row: Row, me: string, told: number): boolean {
  if (isDeleted(row)) return false;
  const made = !textOf(row, "from"), assignee = textOf(row, "assigned_to");
  return (made && textOf(row, "created_by") === me && stamp(row, "created_at") > told)
    || (row.is_completed === true && textOf(row, "completed_by") === me && stamp(row, "is_completed") > told)
    || (made && textOf(row, "assigned_by") === me && assignee !== "" && assignee !== me && stamp(row, "assigned_to") > told);
}

export function known(db: Database): Known {
  const of = (r: Row): [string, Before] => [textOf(r, "id"), { done: r.is_completed === true, assignee: textOf(r, "assigned_to") }];
  return new Map([...db.shared].filter(([, s]) => s.store.isReady).map(([list, s]) => [list, new Map(s.store.allLive("tasks").map(of))]));
}

/** What has happened since `before`, the oldest first. After a day it is no news any more. */
export function activity(db: Database, before: Known, since: number = db.time() + db.clock - DAY): Activity[] {
  const found: Activity[] = [];
  for (const [list, old] of before) {
    const s = db.shared.get(list);
    if (!s) continue;
    const me = db.member(list), people = db.people(list);
    for (const r of s.store.allLive("tasks")) {
      const news = happened(old.get(textOf(r, "id")) ?? null, r, me, since);
      if (news) found.push({ deed: news[0], who: people.find((p) => p.id === news[1])?.name ?? "", list, task: textOf(r, "id"), title: textOf(r, "title"), at: news[2] });
    }
  }
  return found.sort((a, b) => a.at - b.at || (a.task < b.task ? -1 : 1));
}

const toldOf = (db: Database): Record<string, Json> => (db.settings.told ?? {}) as Record<string, Json>;

/** Whether the phones of the other members should hear of the rows that go to this list */
export function isWorthTelling(db: Database, list: string, sent: [Table, Row][]): boolean {
  const me = db.member(list), told = Number(toldOf(db)[list] ?? 0);
  return sent.some(([t, row]) => t === "tasks" && worthTelling(row, me, told));
}

export function setTold(db: Database, list: string, at: number): void { db.set("told", { ...toldOf(db), [list]: at }); }
