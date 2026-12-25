import type { Database } from "./database.ts";
import type { Day, Moment } from "./day.ts";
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
  const list = listOf(view);
  const tasks = db.tasks.filter((t) => !t.isDone && (list !== null ? t.list === list
    : view === "myday" ? t.myDay === today : view === "important" ? t.isImportant : view === "planned" ? t.due !== null : view === "all"));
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
  const list = listOf(view);
  const tasks = db.tasks.filter((t) => t.isDone && (list !== null ? t.list === list : view === "myday" ? t.myDay === today : view === "all" || view === "completed"));
  return tasks.sort((a, b) => b.completed - a.completed || words(a.id, b.id));
}

/** Tasks that may be worth adding to My Day. */
export function suggestions(db: Database, today: Day): { due: Task[]; earlier: Task[]; recent: Task[] } {
  const tasks = db.tasks.filter((t) => !t.isDone && t.myDay !== today), isDue = (t: Task): boolean => t.due !== null && t.due <= today;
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
    const text = [...(steps.get(t.id) ?? []).map((s) => s.title), ...t.note.split("\n")].find(has);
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
