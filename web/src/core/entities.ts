import { type Day, type Moment, parseDay } from "./day.ts";
import { type Recurrence, parseRule } from "./recurrence.ts";
import { type Attachment, filesOf } from "./files.ts";
import { type Row, intOf, textOf } from "./rows.ts";

/** What every kind of row has. */
class Entity {
  readonly row: Row;
  constructor(row: Row) { this.row = row; }
  get id(): string { return textOf(this.row, "id"); }
  get position(): number { return typeof this.row.position === "number" ? this.row.position : 0; }
  get created(): Moment { return intOf(this.row, "created_at") ?? 0; }
  protected text(field: string): string | null { return typeof this.row[field] === "string" ? this.row[field] : null; }
}

export class Group extends Entity {
  get name(): string { return textOf(this.row, "name"); }
}

export const SORTS = ["important", "due", "my_day", "title", "created"] as const;
export type Sort = (typeof SORTS)[number];

export class List extends Entity {
  /** The apps show the default list under a translated name. */
  get name(): string { return textOf(this.row, "name"); }
  get group(): string | null { return this.text("group_id"); }
  get color(): string | null { return this.text("color"); }
  get sort(): Sort | null { return SORTS.find((s) => s === this.row.sort_by) ?? null; }
  get showsCompleted(): boolean { return this.row.show_completed !== false; }
  get isDefault(): boolean { return this.row.is_default === true; }
}

export class Task extends Entity {
  #files: Attachment[] | null = null;
  get files(): Attachment[] { return (this.#files ??= filesOf(this.row)); }
  get list(): string { return textOf(this.row, "list_id"); }
  get title(): string { return textOf(this.row, "title"); }
  get note(): string { return textOf(this.row, "note"); }
  get isDone(): boolean { return this.row.is_completed === true; }
  get completed(): Moment { return intOf(this.row, "completed_at") ?? 0; }
  get isImportant(): boolean { return this.row.is_important === true; }
  get myDay(): Day | null { return parseDay(this.row.my_day); }
  get due(): Day | null { return parseDay(this.row.due_date); }
  get reminder(): Moment | null { return intOf(this.row, "reminder_at"); }
  get rule(): Recurrence | null { return parseRule(this.row.recurrence); }
  /** The member of the shared list who should do it. They may have gone, see `assignee`. */
  get assignedTo(): string | null { return this.text("assigned_to"); }
  get categories(): string[] { return Array.isArray(this.row.categories) ? this.row.categories.filter((c) => typeof c === "string") : []; }
  get completedBy(): string | null { return this.text("completed_by"); }
}

export class Step extends Entity {
  get task(): string { return textOf(this.row, "task_id"); }
  get title(): string { return textOf(this.row, "title"); }
  get isDone(): boolean { return this.row.is_completed === true; }
}

/** What a screen shows: a built-in view or "list:ID". The names are the same in the shared data. "assigned": tasks of shared lists that the user should do */
export type View = "myday" | "important" | "planned" | "assigned" | "all" | "completed" | `list:${string}`;
export const listOf = (view: View): string | null => (view.startsWith("list:") ? view.slice(5) : null);
