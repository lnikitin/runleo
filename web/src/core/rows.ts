/** Two versions of a row become one: every field has its own time of the last change, a stamp, and the later value wins; a
 * note is joined line by line. server/tools/asterleo.py describes the fields of a row. */

import { sha256, urlSafe } from "./hash.ts";
import { joinText, mergeText } from "./notes.ts";

export type Json = null | boolean | number | string | Json[] | { [field: string]: Json };
/** A row keeps every field it came with, so that fields added by a newer version survive an edit on this device. A row never
 * changes: an edit makes a new one. */
export type Row = Readonly<Record<string, Json>>;
type Draft = Record<string, Json>;

/** spaces: shared lists with their secrets; own: what the user alone decides about tasks in shared lists; people: members of a
 * shared list */
export const TABLES = ["groups", "lists", "tasks", "steps", "views", "spaces", "own", "people"] as const;
export type Table = (typeof TABLES)[number];
/** Those of an account and those of a shared list */
export const ACCOUNT: readonly Table[] = ["groups", "lists", "tasks", "steps", "views", "spaces", "own"];
export const SHARED: readonly Table[] = ["lists", "tasks", "steps", "people"];

/** They stay on this device. */
const LOCAL = ["rev", "base"];
const SERVICE = new Set(["rev", "base", "id", "updated_at", "stamps", "was"]);
/** Moving a task in its list does not bring it back after it was deleted on another device. */
const SILENT = new Set(["deleted", "position", "created_at"]);
/** Deleted means deleted: nothing of this is kept. */
const TEXTS = new Set(["title", "name", "note", "was", "secret", "private"]);
/** The fields of a task with its files, see files.ts */
export const FILE = "file/";
const MAX_NOTE = 100_000, MAX_WAS = 100;

const isObject = (v: Json | undefined): v is { [field: string]: Json } => typeof v === "object" && v !== null && !Array.isArray(v);

export function same(a: Json | undefined, b: Json | undefined): boolean {
  if (Array.isArray(a)) return Array.isArray(b) && a.length === b.length && a.every((x, i) => same(x, b[i]));
  if (isObject(a)) {
    if (!isObject(b)) return false;
    const names = Object.keys(a);
    return names.length === Object.keys(b).length && names.every((k) => k in b && same(a[k], b[k]));
  }
  return a === b;
}

/** At most so many characters, as every device counts them. */
export function short(text: string, limit: number): string {
  return text.length <= limit ? text : Array.from(text).slice(0, limit).join("");
}
export const shortNote = (text: string): string => short(text, MAX_NOTE);

export const textOf = (r: Row, field: string): string => (typeof r[field] === "string" ? (r[field] as string) : "");
export const intOf = (r: Row, field: string): number | null => (typeof r[field] === "number" ? Math.trunc(r[field] as number) : null);
export const updated = (r: Row): number => intOf(r, "updated_at") ?? 0;
export const revOf = (r: Row): number => intOf(r, "rev") ?? 0;
export const isDeleted = (r: Row): boolean => r.deleted === true;
export const wasOf = (r: Row): string[] => (Array.isArray(r.was) ? r.was.filter((m) => typeof m === "string") : []);
export function stamp(r: Row, field: string): number {
  const own = isObject(r.stamps) ? r.stamps[field] : undefined;
  return typeof own === "number" ? own : updated(r);
}

const mark = (note: string, at: number): string => urlSafe(sha256(`${at}/${note}`).subarray(0, 6));
/** The mark of the note in this row. Two edits never have the same one, even if the text is the same. */
export const version = (r: Row): string => mark(textOf(r, "note"), stamp(r, "note"));
/** What an edit of this note starts from. */
export const noteBase = (r: Row): Json => ({ note: textOf(r, "note"), at: stamp(r, "note") });

/** The row as the others get it. */
export function wire(r: Row): Row {
  const gone = isDeleted(r);
  return Object.fromEntries(Object.entries(r).filter(([f]) => !LOCAL.includes(f) && !(gone && (TEXTS.has(f) || f.startsWith(FILE)))));
}

const fieldsOf = (r: Row): Draft => Object.fromEntries(Object.entries(r).filter(([f]) => !SERVICE.has(f)));
const stampsOf = (r: Row): Record<string, number> => Object.fromEntries(Object.keys(r).filter((f) => !SERVICE.has(f)).map((f) => [f, stamp(r, f)]));

function pack(id: string, values: Draft, stamps: Record<string, number>, was: string[]): Draft {
  const last = Math.max(0, ...Object.values(stamps)), older = Object.entries(stamps).filter(([, at]) => at !== last);
  const row: Draft = { ...values, id, updated_at: last };
  if (older.length) row.stamps = Object.fromEntries(older);
  if (was.length) row.was = was;
  return row;
}

/** The latest marks, each once. */
const newest = (marks: string[]): string[] => [...new Set([...marks].reverse())].slice(0, MAX_WAS).reverse();

/** What only this device knows about the row stays with it. */
function keep(old: Row, row: Draft): Row {
  for (const f of LOCAL) if (f in old) row[f] = old[f];
  return row;
}

export function withField(r: Row, field: string, value: Json, at: number): Row {
  return keep(r, pack(textOf(r, "id"), { ...fieldsOf(r), [field]: value }, { ...stampsOf(r), [field]: at }, wasOf(r)));
}

/** The row after an edit made at `at`, which is later than all its stamps. `new` may be a copy of a whole row. */
export function edited(old: Row, id: string, change: Row, at: number): Row {
  const fresh = fieldsOf(change), noted = "note" in fresh && "note" in old;
  const stamps = { ...stampsOf(old), ...Object.fromEntries(Object.keys(fresh).map((f) => [f, at])) };
  const row = pack(id, { ...fieldsOf(old), ...fresh }, stamps, noted ? newest([...wasOf(old), version(old)]) : wasOf(old));
  if (noted) row.base = noteBase(old);
  return keep(old, row);
}

/** The row with the stamps that it had, but not with these fields and not with what is only known on this device */
export function without(r: Row, ...names: readonly string[]): Row {
  const { stamps, ...rest } = Object.fromEntries(Object.entries(r).filter(([f]) => !LOCAL.includes(f) && !names.includes(f)));
  const kept = isObject(stamps) ? Object.entries(stamps).filter(([f]) => !names.includes(f)) : [];
  return kept.length ? { ...rest, stamps: Object.fromEntries(kept) } : rest;
}

export function only(r: Row, ...names: readonly string[]): Row {
  const known = names.filter((f) => f in r);
  return pack(textOf(r, "id"), Object.fromEntries(known.map((f) => [f, r[f]])), Object.fromEntries(known.map((f) => [f, stamp(r, f)])), []);
}

/** The note goes on from another row: the two have a common past. */
export function continues(r: Row, before: Row): Row {
  return pack(textOf(r, "id"), fieldsOf(r), { ...stampsOf(r), note: stamp(before, "note") }, wasOf(before));
}

interface Note { text: string; at: number; was: string[] }

const noteOf = (r: Row): Note | null => (typeof r.note === "string" ? { text: r.note, at: stamp(r, "note"), was: wasOf(r) } : null);

/** For `linear` and `copied` see merge. */
function mergeNotes(local: Row, remote: Row, linear: boolean, copied: boolean): Note | null {
  const ours = noteOf(local), theirs = noteOf(remote);
  if (!ours || !theirs) return ours ?? theirs;
  const later = ours.at > theirs.at ? ours : theirs;
  if (ours.text === theirs.text) return later;
  if (ours.was.includes(version(remote))) return ours;
  if (theirs.was.includes(version(local))) return theirs;
  const start = isObject(local.base) ? { text: textOf(local.base, "note"), at: intOf(local.base, "at") ?? 0 } : null;
  let text: string;
  if (start && (linear || theirs.was.includes(mark(start.text, start.at)) || (copied && start.at < theirs.at))) text = mergeText(start.text, theirs.text, ours.text);
  else if (linear) return theirs; // it has not been edited here
  else if (copied) return later;
  else text = joinText(theirs.text, ours.text);
  text = shortNote(text);
  let at = Math.max(ours.at, theirs.at);
  if ((text !== ours.text && text !== theirs.text) || (text === ours.text && at === theirs.at)) at++; // a new text is a new version
  if (text === theirs.text && at === theirs.at) return theirs;
  return { text, at, was: newest([...theirs.was, ...ours.was, version(remote), version(local)]) };
}

/** Adds unsent local edits to the version of the server.
 * - `linear`: the version of the server comes after the one that this device started from
 * - `copied`: the server was restored from a copy, and the row has not changed there since then. The device has seen a later
 *   version of it or an earlier one. If neither is true, nobody knows what the two have in common. */
export function merge(local: Row, remote: Row, linear: boolean, copied: boolean): Row {
  const values: Draft = {}, stamps: Record<string, number> = {};
  for (const f of new Set([...Object.keys(local), ...Object.keys(remote)])) {
    if (SERVICE.has(f) || f === "note") continue;
    const source = f in local && (!(f in remote) || stamp(local, f) > stamp(remote, f)) ? local : remote;
    values[f] = source[f];
    stamps[f] = stamp(source, f);
  }
  const note = mergeNotes(local, remote, linear, copied);
  if (note) {
    values.note = note.text;
    stamps.note = note.at;
  }
  const last = Math.max(0, ...Object.entries(stamps).filter(([f]) => !SILENT.has(f)).map(([, at]) => at)), deleted = stamps.deleted ?? 0;
  // An edit brings a task back, but a shared list that the user has left stays away until they join it again.
  if (values.deleted === true && ((last > deleted && !("done" in values)) || values.is_default === true)) {
    values.deleted = false;
    stamps.deleted = Math.max(last, deleted);
  }
  const row = pack(textOf(remote, "id"), values, stamps, note?.was ?? []);
  if ("rev" in remote) row.rev = remote.rev;
  if (note && (note.text !== remote.note || note.at !== stamp(remote, "note"))) row.base = noteBase(remote);
  return row;
}
