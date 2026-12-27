import type { Database } from "./database.ts";
import { type Day, isoDay, today } from "./day.ts";
import type { Task, View } from "./entities.ts";
import { named } from "./hash.ts";
import { done, open } from "./queries.ts";

/** What the user has chosen in the settings, with what holds until then, the same as in Microsoft To Do. It is a row of the
 * account, so that all devices do the same. */
export const CHOICES = {
  /** New tasks go to the end of the list. */
  new_below: false,
  /** A task that becomes important goes to the top. */
  important_first: true,
  ask_before_deleting: true,
  /** My Day has the tasks that are due today without being asked. */
  due_in_my_day: false,
  hide_empty: false,
};
export type Choice = keyof typeof CHOICES;

const about = (db: Database, kind: string) => db.main.live("views", db.viewId(kind));
const setAbout = (db: Database, kind: string, field: string, on: boolean): void => db.write(null, "views", db.viewId(kind), { kind, [field]: on, deleted: false });

export function chosen(db: Database, what: Choice): boolean {
  const v = about(db, "settings")?.[what];
  return typeof v === "boolean" ? v : CHOICES[what];
}
export function choose(db: Database, what: Choice, on: boolean): void {
  if (chosen(db, what) !== on) setAbout(db, "settings", what, on);
}

/** Whether the user has taken this built-in view out of the menu */
export const hides = (db: Database, view: View): boolean => about(db, view)?.hidden === true;
export function hide(db: Database, view: View, on: boolean): void {
  if (hides(db, view) !== on) setAbout(db, view, "hidden", on);
}

/** Whether the menu has this built-in view */
export const shows = (db: Database, view: View, now: Day): boolean => view === "myday"
  || (!hides(db, view) && (!chosen(db, "hide_empty") || (view === "completed" ? done(db, view, now) : open(db, view, now)).length > 0));

const away = (day: Day): string => `-${isoDay(day)}`;

/** My Day has the task because the user wants so, or because it is due and the user has not sent it away for this day. */
export const inMyDay = (t: Task, now: Day, byItself: boolean): boolean => t.myDay === now || (byItself && t.due === now && t.row.my_day !== away(now));

export const isInMyDay = (db: Database, t: Task, now: Day): boolean => inMyDay(t, now, chosen(db, "due_in_my_day"));

export function setMyDay(db: Database, id: string, on: boolean, now: Day = today()): void {
  const byItself = chosen(db, "due_in_my_day") && db.task(id)?.due === now;
  db.edit("tasks", id, { my_day: on ? isoDay(now) : byItself ? away(now) : null });
}

export function setImportant(db: Database, id: string, on: boolean): void {
  const t = db.task(id);
  if (t && t.isImportant !== on) db.edit("tasks", id, { is_important: on, ...(on && !t.isDone && chosen(db, "important_first") ? { position: db.top } : {}) });
}

/** All categories that tasks have, by name */
export function categories(db: Database): string[] {
  const key = (c: string): string => `${c.toLowerCase()}\n${c}`;
  return [...new Set(db.tasks.flatMap((t) => t.categories))].sort((a, b) => (key(a) < key(b) ? -1 : 1));
}
export function setCategories(db: Database, id: string, names: string[]): void {
  const t = db.task(id), wanted = [...new Set(names.map((c) => c.trim()).filter(Boolean))];
  if (t && wanted.join("\n") !== t.categories.join("\n")) db.edit("tasks", id, { categories: wanted });
}

/** The color of a category, from 0 to 7, the same on all devices */
export const categoryTone = (name: string): number => Number.parseInt(named(`category/${name}`).slice(0, 2), 16) % 8;
