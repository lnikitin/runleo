import { type Day, day, parts, weekday } from "./day.ts";

export const FREQUENCIES = ["daily", "weekly", "monthly", "yearly"] as const;
export type Frequency = (typeof FREQUENCIES)[number];

export interface Recurrence {
  frequency: Frequency;
  interval: number;
  /** 1 = Monday. */
  days: number[];
  /** Original day of the month: Jan 31, Feb 28, Mar 31. */
  day: number | null;
}

export function every(frequency: Frequency, interval = 1, days: Iterable<number> = []): Recurrence {
  const known = [...new Set(days)].filter((d) => d >= 1 && d <= 7).sort((a, b) => a - b);
  return { frequency, interval: Math.max(1, Math.trunc(interval)), days: known, day: null };
}
export const WEEKDAYS = every("weekly", 1, [1, 2, 3, 4, 5]);
export const isWeekdays = (r: Recurrence): boolean => r.frequency === "weekly" && r.interval === 1 && r.days.join() === "1,2,3,4,5";

export function parseRule(text: unknown): Recurrence | null {
  if (typeof text !== "string" || !text) return null;
  try {
    const o = JSON.parse(text) as Record<string, unknown>;
    const frequency = FREQUENCIES.find((f) => f === o?.freq);
    if (!frequency) return null;
    const number = (x: unknown): number | null => (typeof x === "number" ? Math.trunc(x) : null);
    const days = Array.isArray(o.days) ? o.days.map(number).filter((d) => d !== null) : [];
    return { ...every(frequency, number(o.interval) ?? 1, days), day: number(o.day) };
  } catch {
    return null;
  }
}

export function encodeRule(r: Recurrence): string {
  const days = r.days.length ? `,"days":[${r.days.join()}]` : "";
  return `{"freq":"${r.frequency}","interval":${r.interval}${days}${r.day === null ? "" : `,"day":${r.day}`}}`;
}

/** Remembers the day of the month if it is not set yet. */
export function anchored(r: Recurrence, due: Day): Recurrence {
  return r.day === null && (r.frequency === "monthly" || r.frequency === "yearly") ? { ...r, day: parts(due).day } : r;
}

function step(r: Recurrence, from: Day): Day {
  if (r.frequency === "daily") return from + r.interval;
  if (r.frequency === "weekly") {
    if (!r.days.length) return from + 7 * r.interval;
    const now = weekday(from), next = r.days.find((d) => d > now);
    return from + (next === undefined ? 7 * r.interval - now + r.days[0] : next - now);
  }
  const p = parts(from), last = parts(day(p.year, p.month + (r.frequency === "yearly" ? 12 : 1) * r.interval + 1, 0));
  return day(last.year, last.month, Math.min(r.day ?? p.day, last.day));
}

/** The next date after `due`, but no earlier than `today`. */
export function nextDay(r: Recurrence, due: Day, today: Day): Day {
  let d = step(r, due);
  while (d < today) d = step(r, d);
  return d;
}
