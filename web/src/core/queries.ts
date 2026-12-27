import type { Database } from "./database.ts";
import { chosen, inMyDay } from "./choices.ts";
import type { Day, Moment } from "./day.ts";
import { plainNote } from "./marks.ts";
import { type Task, type View, listOf } from "./entities.ts";

type Order = (a: Task, b: Task) => number;
/** Nothing comes last. */
const last = (a: number | null, b: number | null): number => (a === b ? 0 : a === null ? 1 : b === null ? -1 : a - b);
const words = (a: string, b: string): number => (a < b ? -1 : a > b ? 1 : 0);
const ORDERS: Record<string, Order> = {
  important: (a, b) => Number(b.isImportant) - Number(a.isImportant),
  due: (a, b) => last(a.due, b.due),
  my_day: (a, b) => last(b.myDay, a.myDay),
  title: (a, b) => words(a.title.toLowerCase(), b.title.toLowerCase()),
  created: (a, b) => b.created - a.created,
};

/** Unfinished tasks of a view in the order in which it shows them. All sorting keeps the order of equals. */
export function open(db: Database, view: View, today: Day): Task[] {
  const list = listOf(view), due = chosen(db, "due_in_my_day");
  const tasks = db.tasks.filter((t) => !t.isDone && (list !== null ? t.list === list
    : view === "myday" ? inMyDay(t, today, due) : view === "important" ? t.isImportant : view === "planned" ? t.due !== null : view === "assigned" ? isMine(db, t) : view === "all"));
  if (view === "planned") return tasks.sort((a, b) => a.due! - b.due!);
  if (view === "all") {
    const order = new Map(db.lists.map((l, i) => [l.id, i]));
    return tasks.sort((a, b) => (order.get(a.list) ?? 0) - (order.get(b.list) ?? 0));
  }
  const sort = list === null ? null : db.list(list)?.sort;
  return sort ? tasks.sort(ORDERS[sort]) : tasks;
}

/** Finished tasks of a view, the latest first. */
export function done(db: Database, view: View, today: Day): Task[] {
  const list = listOf(view), due = chosen(db, "due_in_my_day");
  const tasks = db.tasks.filter((t) => t.isDone && (list !== null ? t.list === list : view === "myday" ? inMyDay(t, today, due) : view === "all" || view === "completed"));
  return tasks.sort((a, b) => b.completed - a.completed || words(a.id, b.id));
}

/** Anybody who shares a list */
/** `tone`: the color of their circle, see [tones] */
export interface Person { id: string; name: string; tone: number }

/** The colors of the members of a list, from 0 to 7. They follow from the ids, so that all devices show the same ones; up to
 * eight members have different ones. */
export function tones(members: string[]): number[] {
  const out: number[] = [], sorted = [...members].sort();
  for (const [i, m] of sorted.entries()) {
    let tone = (/^[0-9a-f]{1,2}/.test(m) ? Number.parseInt(m.slice(0, 2), 16) : 0) % 8;
    while (out.slice(i - (i % 8)).includes(tone)) tone = (tone + 1) % 8;
    out.push(tone);
  }
  return members.map((m) => out[sorted.indexOf(m)]!);
}

/** Who should do a task of a shared list. Null also if they have gone. */
export const assignee = (db: Database, t: Task): Person | null => member(db, t, t.assignedTo);
export const completer = (db: Database, t: Task): Person | null => (t.isDone ? member(db, t, t.completedBy) : null);
function member(db: Database, t: Task, id: string | null): Person | null {
  const list = id === null ? null : db.sharedList(t.list);
  return list === null ? null : db.people(list).find((p) => p.id === id) ?? null;
}

/** Whether the user should do it */
export function isMine(db: Database, t: Task): boolean {
  const list = t.assignedTo === null ? null : db.sharedList(t.list);
  return list !== null && db.member(list) === t.assignedTo;
}

/** What a new task says about the member who should do it: “Buy paint @an” is “Buy paint” for Anna. The members that fit, in
 * their order, with the text without them; null if nobody is meant. */
export function mention(text: string, people: Person[]): { rest: string; found: Person[] } | null {
  const at = text.lastIndexOf("@");
  if (at < 0 || (at > 0 && !/\s/.test(text[at - 1]!))) return null; // an address of a mail
  const wanted = text.slice(at + 1).toLowerCase();
  const found = people.filter((p) => ((name) => name.startsWith(wanted) || (wanted !== "" && name.includes(` ${wanted}`)))(p.name.toLowerCase()));
  return found.length ? { rest: text.slice(0, at).trimEnd(), found } : null;
}

/** Tasks that may be worth adding to My Day. */
export function suggestions(db: Database, today: Day): { due: Task[]; earlier: Task[]; recent: Task[] } {
  const byItself = chosen(db, "due_in_my_day"), tasks = db.tasks.filter((t) => !t.isDone && !inMyDay(t, today, byItself)), isDue = (t: Task): boolean => t.due !== null && t.due <= today;
  return {
    due: tasks.filter(isDue),
    earlier: tasks.filter((t) => !isDue(t) && t.myDay !== null).sort((a, b) => b.myDay! - a.myDay!).slice(0, 10),
    recent: tasks.filter((t) => !isDue(t) && t.myDay === null).sort((a, b) => b.created - a.created).slice(0, 10),
  };
}

/** `inside`: tasks where only a step or the note matches, with the matching text */
export function search(db: Database, query: string): { tasks: Task[]; inside: [Task, string][] } {
  const needle = query.trim().toLowerCase(), tasks: Task[] = [], inside: [Task, string][] = [];
  if (!needle) return { tasks, inside };
  const steps = Map.groupBy(db.steps, (s) => s.task), has = (text: string): boolean => text.toLowerCase().includes(needle);
  for (const t of [...db.tasks].sort((a, b) => Number(a.isDone) - Number(b.isDone))) {
    if (has(t.title)) {
      tasks.push(t);
      continue;
    }
    const text = [...(steps.get(t.id) ?? []).map((s) => s.title), ...plainNote(t.note).split("\n"), ...t.categories].find(has);
    if (text !== undefined) inside.push([t, text.trim()]);
  }
  return { tasks, inside };
}

export interface Reminder { task: string; title: string; list: string; at: Moment }

/** Reminders of unfinished tasks after `now`, the nearest first. */
export function reminders(db: Database, now: Moment, limit = 200): Reminder[] {
  const found = db.tasks.filter((t) => !t.isDone && (t.reminder ?? 0) > now).map((t) => ({ task: t.id, title: t.title, list: t.list, at: t.reminder! }));
  return found.sort((a, b) => a.at - b.at || words(a.task, b.task)).slice(0, limit);
}
