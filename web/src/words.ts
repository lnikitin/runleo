/** Texts, dates and numbers in the language of the user. */

import type { Activity } from "./core/activity.ts";
import { ApiError } from "./core/api.ts";
import type { Database } from "./core/database.ts";
import { type Day, type Moment, dayAt, parts, weekday } from "./core/day.ts";
import { type List, type Sort, type View, listOf } from "./core/entities.ts";
import { type NoRoom, type Room, sizeText } from "./core/files.ts";
import { ImportError } from "./core/import.ts";
import { type Recurrence, isWeekdays } from "./core/recurrence.ts";
import { TEXTS } from "./texts.ts";

export const LANGUAGES = [["ru", "Русский"], ["en", "English"], ["uz", "O‘zbekcha"]] as const;
export type Language = (typeof LANGUAGES)[number][0];
export let language: Language = "en";

export function setLanguage(wanted: string | null): void {
  const all = [wanted, ...navigator.languages].map((l) => l?.split("-")[0].toLowerCase());
  language = all.map((l) => LANGUAGES.find(([code]) => code === l)?.[0]).find(Boolean) ?? "en";
  if (globalThis.document) document.documentElement.lang = language; // The tests have none.
}

/** Fills in {0} and {1}. */
export function tr(text: string, ...values: (string | number)[]): string {
  const own = language === "en" ? text : (TEXTS[text]?.[language === "ru" ? 0 : 1] ?? text);
  return own.replace(/\{(\d)\}/g, (place, i) => `${values[i] ?? place}`);
}
/** Marks a text that is translated later. */
export const key = (text: string): string => text;

const pick = <T>(en: T, ru: T, uz: T): T => ({ en, ru, uz })[language];
export const capital = (text: string): string => text.charAt(0).toUpperCase() + text.slice(1);
/** Inside a phrase, where Russian and Uzbek need a small letter. */
export const inPhrase = (text: string): string => (language === "en" ? text : text.charAt(0).toLowerCase() + text.slice(1));

/** Russian counts in its own way: one, few, many. */
function plural(n: number, en: [string, string], ru: [string, string, string], uz: string): string {
  const [ten, hundred] = [n % 10, n % 100];
  const russian = ten === 1 && hundred !== 11 ? ru[0] : ten >= 2 && ten <= 4 && !(hundred >= 12 && hundred <= 14) ? ru[1] : ru[2];
  return pick(en[Number(n !== 1)], russian, uz).replace("#", `${n}`);
}
export const taskCount = (n: number): string => plural(n, ["# task", "# tasks"], ["# задача", "# задачи", "# задач"], "# ta vazifa");
export const doneCount = (n: number): string => plural(n, ["# completed", "# completed"], ["# завершена", "# завершены", "# завершено"], "# tasi bajarilgan");

/** Monday first. */
export const weekdays = (): string[] => pick(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"], ["Du", "Se", "Cho", "Pa", "Ju", "Sha", "Ya"]);
const longWeekdays = (): string[] => pick(
  ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
  ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"],
  ["Dushanba", "Seshanba", "Chorshanba", "Payshanba", "Juma", "Shanba", "Yakshanba"]);
const RUSSIAN = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"];
const RUSSIAN_ALONE = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"];
const UZBEK = ["yanvar", "fevral", "mart", "aprel", "may", "iyun", "iyul", "avgust", "sentabr", "oktabr", "noyabr", "dekabr"];
const ENGLISH = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

/** December 2026 */
export function month(d: Day): string {
  const p = parts(d), m = p.month - 1;
  return `${pick(ENGLISH[m], RUSSIAN_ALONE[m], capital(UZBEK[m]))} ${p.year}`;
}
/** 25 December */
export function date(d: Day): string {
  const p = parts(d), m = p.month - 1;
  return pick(`${p.day} ${ENGLISH[m]}`, `${p.day} ${RUSSIAN[m]}`, `${p.day}-${UZBEK[m]}`);
}
/** Friday, 25 December */
export const fullDate = (d: Day): string => `${longWeekdays()[weekday(d) - 1]}, ${date(d)}`;
export const weekdayName = (d: Day): string => weekdays()[weekday(d) - 1];

/** Today, Tomorrow or a date. */
export function dayName(d: Day, today: Day): string {
  const near: Record<number, string> = { 0: tr("Today"), 1: tr("Tomorrow"), [-1]: tr("Yesterday") }, year = parts(d).year;
  return near[d - today] ?? `${weekdayName(d)}, ${date(d)}${year === parts(today).year ? "" : ` ${year}`}`;
}
export function time(at: Moment): string {
  const t = new Date(at), two = (n: number): string => `${n}`.padStart(2, "0");
  return `${two(t.getHours())}:${two(t.getMinutes())}`;
}
/** The time alone today, otherwise with the date. */
export const reminder = (at: Moment, today: Day): string => (dayAt(at) === today ? time(at) : `${dayName(dayAt(at), today)}, ${time(at)}`);

export function rule(r: Recurrence): string {
  if (isWeekdays(r)) return tr("Weekdays");
  const one = { daily: tr("Daily"), weekly: tr("Weekly"), monthly: tr("Monthly"), yearly: tr("Yearly") };
  const many = { daily: key("Every {0} days"), weekly: key("Every {0} weeks"), monthly: key("Every {0} months"), yearly: key("Every {0} years") };
  const base = r.interval === 1 ? one[r.frequency] : tr(many[r.frequency], r.interval);
  return r.days.length ? `${base}: ${r.days.map((d) => weekdays()[d - 1].toLowerCase()).join(", ")}` : base;
}

/** The default list cannot be renamed, so its name follows the language. */
export const listName = (l: List | null): string => (!l ? "" : l.isDefault ? tr("Tasks") : l.name);
export function viewName(view: View, db: Database): string {
  const id = listOf(view);
  if (id !== null) return listName(db.list(id));
  return { myday: tr("My Day"), important: tr("Important"), planned: tr("Planned"), assigned: tr("Assigned to me"), all: tr("All"), completed: tr("Completed") }[view as "myday"];
}

export function size(bytes: number): string {
  const [n, large] = sizeText(bytes), text = language === "en" ? n : n.replace(".", ",");
  return large ? tr("{0} MB", text) : tr("{0} KB", text);
}

/** Why a file cannot be added to a task */
export function noRoom(why: NoRoom, name: string, room: Room): string {
  return {
    large: tr("“{0}” is too large. A file can take up to {1}.", name, size(room.file)), task: tr("The files of one task can take up to {0} together.", size(room.task)),
    full: tr("There is no more room for files: {0} of {1} are taken. Delete files you no longer need.", size(room.used), size(room.limit)), unreadable: tr("“{0}” cannot be read.", name),
  }[why];
}
/** The same in short, for a file that is on its way */
export const notSent = (why: NoRoom): string => ({ large: tr("The file is too large"), task: tr("No room for this file"), full: tr("No room for this file"), unreadable: tr("The file cannot be read") })[why];

export const fileProblem = (e: unknown): string => (e instanceof ApiError && e.problem === "server" && e.detail === "404" ? tr("The file is not on the server any more") : problem(e));

/** The name of a member; not everybody gives one. */
export const called = (name: string): string => name || tr("Without a name");

/** What the others have done, as notices: one for each task, or one for the list if much has happened. The newest is the last. */
export type Notice = { title: string; body: string; list: string; task: string };
export function notices(all: Activity[], db: Database): Notice[] {
  const texts = { added: key("New task: {0}"), completed: key("Completed: {0}"), assigned: key("Assigned to you: {0}") };
  return [...new Set(all.map((a) => a.list))].flatMap((list) => {
    const own = all.filter((a) => a.list === list), name = listName(db.list(list));
    if (own.length > 3) return [{ title: name, body: tr("Changes: {0}", own.length), list, task: "" }];
    return own.map((a) => ({ title: [a.who, name].filter(Boolean).join(" · "), body: tr(texts[a.deed], a.title), list, task: a.task }));
  });
}

export const SORT_NAMES: Record<Sort, string> = { important: key("By importance"), due: key("By due date"), my_day: key("Added to My Day"), title: key("Alphabetically"), created: key("By creation date") };
export const sortedBy = (sort: Sort): string => tr("Sorted: {0}", inPhrase(tr(SORT_NAMES[sort])));

export const footer = (created: Moment, completed: Moment | null, today: Day, by = ""): string => (completed === null
  ? tr("Created: {0}", `${date(dayAt(created))} ${parts(dayAt(created)).year}`) : tr("Completed: {0}", [inPhrase(dayName(dayAt(completed), today)), by].filter(Boolean).join(", ")));

/** The same for what the user does with a shared list */
export function sharingProblem(e: unknown): string {
  const known: Record<string, string> = {
    403: tr("The link is switched off. Ask the owner of the list for a new one."), 404: tr("This list is not shared any more"), 410: tr("This list is not shared any more"),
    507: tr("There is no more room: a list can have 50 members, and an account 200 shared lists."),
  };
  return (e instanceof ApiError && e.problem === "server" && known[e.detail]) || problem(e);
}

/** What a server says about its new address: an address, or a line that only apps with another server can read. */
export const isAddress = (text: string): boolean => /^https?:\/\/[^\s?#@]+$/.test(text);

export function problem(e: unknown): string {
  if (e instanceof ImportError) {
    return {
      offline: tr("Cannot reach Microsoft"), cancelled: tr("Sign-in was cancelled"),
      refused: tr("Microsoft did not allow access to the tasks. A work or school account may need the permission of its administrator."),
      failed: tr("Microsoft answered with an error: {0}. Please try again later.", "—"),
    }[e.problem];
  }
  if (!(e instanceof ApiError)) return tr("Error {0}", e instanceof Error ? e.message : `${e}`);
  const refused: Record<string, string> = {
    cancelled: tr("Sign-in was cancelled"), not_allowed: tr("This account has no access. Ask the server administrator to add it."),
    no_email: tr("The provider did not confirm the email address of this account"), disabled: tr("Your access has been turned off by the server administrator"),
  };
  const failed = tr("Sign-in failed. Please try again.");
  return {
    offline: tr("Cannot reach the server"), notAsterleo: tr("There is no Asterleo server at this address"), oldServer: tr("The server needs an update to sync with this version of the app"),
    oldApp: tr("Update the app to keep syncing"), needsKey: tr("The data is encrypted with a new key. Enter the recovery code."), wrongPassword: tr("Wrong username or password"),
    unauthorized: tr("Sign-in required"), limitReached: tr("Your account has reached its limit. Delete tasks you no longer need."), tooManyAttempts: tr("Too many attempts, try again in 15 minutes"),
    tooManyRequests: tr("Too many requests. Try again later."), damaged: tr("The file is damaged"), moved: isAddress(e.detail) ? tr("The server is now at another address: {0}", e.detail) : tr("Update the app to keep syncing"), server: tr("Error {0}", e.detail), refused: refused[e.detail] ?? failed, signInFailed: failed,
  }[e.problem];
}
