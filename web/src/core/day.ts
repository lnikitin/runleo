/** A calendar date without time or time zone, as the number of days since 1 January 1970. Written as 2026-12-25. */
export type Day = number;
/** Milliseconds since 1970, UTC. */
export type Moment = number;

const LENGTH = 86_400_000;
const utc = (d: Day): Date => new Date(d * LENGTH);

/** Months outside 1..12 move the year, and day 0 is the last day of the month before. */
export function day(year: number, month: number, date: number): Day {
  const d = new Date(0);
  d.setUTCFullYear(year, month - 1, date);
  return d.getTime() / LENGTH;
}

export function parseDay(iso: unknown): Day | null {
  const m = typeof iso === "string" ? /^(\d{4})-(\d\d?)-(\d\d?)(?:$|T| )/.exec(iso) : null;
  if (!m || +m[2] < 1 || +m[2] > 12 || +m[3] < 1 || +m[3] > 31) return null;
  return day(+m[1], +m[2], +m[3]);
}

export const isoDay = (d: Day): string => utc(d).toISOString().slice(0, 10);
export const parts = (d: Day): { year: number; month: number; day: number } => ({ year: utc(d).getUTCFullYear(), month: utc(d).getUTCMonth() + 1, day: utc(d).getUTCDate() });
/** 1 = Monday. */
export const weekday = (d: Day): number => ((((d + 3) % 7) + 7) % 7) + 1;
export const monday = (d: Day): Day => d - weekday(d) + 1;
export const nextMonday = (d: Day): Day => d + 8 - weekday(d);

/** The day at this moment here. */
export function dayAt(time: Moment): Day {
  const t = new Date(time);
  return day(t.getFullYear(), t.getMonth() + 1, t.getDate());
}
export const today = (): Day => dayAt(Date.now());

/** This time of the day here. When the clock is put forward, an hour is missing: then it is the time an hour later. */
export function timeOn(d: Day, hour = 0, minute = 0): Moment {
  const p = parts(d), t = new Date(2000, 0, 1, hour, minute);
  t.setFullYear(p.year, p.month - 1, p.day);
  t.setHours(hour, minute, 0, 0);
  return t.getTime();
}

/** The same clock time some days later, whatever daylight saving does in between. */
export function later(time: Moment, days: number): Moment {
  const t = new Date(time);
  t.setDate(t.getDate() + days);
  return t.getTime();
}
