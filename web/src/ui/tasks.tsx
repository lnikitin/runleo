import { useEffect, useRef, useState } from "preact/hooks";
import type { App, Item } from "../app.ts";
import { categories, categoryTone, isInMyDay, setCategories, setImportant, setMyDay } from "../core/choices.ts";
import { type Day, type Moment, dayAt, nextMonday, timeOn } from "../core/day.ts";
import { type Task, type View, SORTS, listOf } from "../core/entities.ts";
import * as queries from "../core/queries.ts";
import { type Recurrence, WEEKDAYS, every } from "../core/recurrence.ts";
import { PEOPLE, type Theme, themeOf } from "../themes.ts";
import * as words from "../words.ts";
import { listName, tr } from "../words.ts";
import { Button, Check, Face, Icon, type IconName, IconButton, Star, useApp, useDrag } from "./parts.tsx";

/** What a task can be given with one click. `set` gets null to remove it. */
export function dueItems(app: App, due: Day | null, set: (d: Day | null) => void): Item[] {
  const { today } = app.state, next = nextMonday(today);
  return [
    { title: tr("Today"), icon: "calendar", act: () => set(today) }, { title: tr("Tomorrow"), icon: "calendar", act: () => set(today + 1) },
    { title: `${tr("Next week")}, ${words.weekdayName(next)}`, icon: "calendar", act: () => set(next) }, { line: true, title: "" },
    { title: tr("Pick a date"), icon: "calendar", act: () => app.pick({ kind: "due", day: due, at: null, rule: null, done: (d) => set(d as Day) }) },
    ...(due === null ? [] : [{ title: tr("Remove due date"), icon: "delete", danger: true, act: () => set(null) }]),
  ];
}

export function reminderItems(app: App, at: Moment | null, set: (at: Moment | null) => void): Item[] {
  const { today } = app.state, next = nextMonday(today), hour = new Date().getHours() + 3;
  return [
    ...(hour < 24 ? [{ title: `${tr("Later today")}, ${hour}:00`, icon: "later", act: () => set(timeOn(today, hour)) }] : []),
    { title: `${tr("Tomorrow")}, 09:00`, icon: "later", act: () => set(timeOn(today + 1, 9)) }, { title: `${tr("Next week")}, ${words.weekdayName(next)} 09:00`, icon: "later", act: () => set(timeOn(next, 9)) },
    { line: true, title: "" }, { title: tr("Pick a date and time"), icon: "reminder", act: () => app.pick({ kind: "reminder", day: null, at, rule: null, done: (x) => set(x as Moment) }) },
    ...(at === null ? [] : [{ title: tr("Remove reminder"), icon: "delete", danger: true, act: () => set(null) }]),
  ];
}

export function ruleItems(app: App, rule: Recurrence | null, set: (r: Recurrence | null) => void): Item[] {
  const item = (title: string, r: Recurrence): Item => ({ title, icon: "repeat", act: () => set(r) });
  return [
    item(tr("Daily"), every("daily")), item(tr("Weekdays"), WEEKDAYS), item(tr("Weekly"), every("weekly")), item(tr("Monthly"), every("monthly")), item(tr("Yearly"), every("yearly")), { line: true, title: "" },
    { title: tr("Custom"), icon: "repeat", act: () => app.pick({ kind: "repeat", day: null, at: null, rule, done: (r) => set(r as Recurrence) }) },
    ...(rule ? [{ title: tr("Do not repeat"), icon: "delete", danger: true, act: () => set(null) }] : []),
  ];
}

/** `set` gets a member of the shared list, or null to remove the assignment. */
export const assignItems = (app: App, list: string, now: string | null, set: (member: string | null) => void): Item[] => [
  ...app.db.people(list).map((p) => ({ title: p.id === app.db.member(list) ? `${words.called(p.name)} (${words.inPhrase(tr("You"))})` : words.called(p.name), checked: p.id === now, act: () => set(p.id) })),
  ...(now === null ? [] : [{ line: true, title: "" }, { title: tr("Remove assignment"), icon: "delete", danger: true, act: () => set(null) }]),
];

export const listItems = (app: App, t: Task): Item[] =>
  app.db.lists.map((l) => ({ title: listName(l), checked: l.id === t.list, act: () => app.edit((d) => d.edit("tasks", t.id, { list_id: l.id })) }));

/** What can be done with several tasks at once */
function selectionMenus(app: App, tasks: Task[]) {
  const all = (body: (db: App["db"], id: string) => void) => (): void => app.edit((d) => tasks.forEach((t) => body(d, t.id))), { today } = app.state;
  const inMyDay = tasks.every((t) => isInMyDay(app.db, t, today)), important = tasks.every((t) => t.isImportant), done = tasks.every((t) => t.isDone);
  const buttons: Item[] = [
    { title: done ? tr("Mark as not completed") : tr("Mark as completed"), icon: "completed", act: all((d, id) => d.setDone(id, !done)) },
    { title: inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), icon: "my-day", act: all((d, id) => setMyDay(d, id, !inMyDay)) },
    { title: important ? tr("Remove importance") : tr("Mark as important"), icon: "star", act: () => app.edit((d) => tasks.toReversed().forEach((t) => setImportant(d, t.id, !important))) }, // each goes to the top
    { title: tr("Due date"), icon: "calendar", items: dueItems(app, tasks.find((t) => t.due !== null)?.due ?? null, (due) => all((d, id) => d.setDue(id, due))()) },
    { title: tr("Categories"), icon: "tag", items: categoryItems(app, tasks) },
    { title: tr("Move to…"), icon: "list", items: app.db.lists.map((l) => ({ title: listName(l), checked: tasks.every((t) => t.list === l.id), act: all((d, id) => d.edit("tasks", id, { list_id: l.id })) })) },
  ];
  return [...buttons, { title: tr("Delete"), icon: "delete", danger: true, act: () => app.deleteTasks(tasks.map((t) => t.id)) }];
}

export function categoryItems(app: App, tasks: Task[]): Item[] {
  const set = (name: string, on: boolean): void => app.edit((d) => tasks.forEach((t) => setCategories(d, t.id, on ? [...t.categories, name] : t.categories.filter((c) => c !== name)))), all = categories(app.db);
  const items: Item[] = all.map((c) => ((has) => ({ title: c, checked: has, act: () => set(c, !has) }))(tasks.every((t) => t.categories.includes(c))));
  return [...items, ...(all.length ? [{ line: true, title: "" }] : []), { title: tr("New category"), icon: "add", act: () => app.name(tr("New category"), "", (name) => set(name, true), 100) }];
}

function taskMenu(app: App, t: Task): Item[] {
  const { today } = app.state, inMyDay = isInMyDay(app.db, t, today);
  return [
    { title: inMyDay ? tr("Remove from My Day") : tr("Add to My Day"), icon: "my-day", act: () => app.edit((d) => setMyDay(d, t.id, !inMyDay)) },
    { title: t.isImportant ? tr("Remove importance") : tr("Mark as important"), icon: "star", act: () => app.edit((d) => setImportant(d, t.id, !t.isImportant)) },
    { title: t.isDone ? tr("Mark as not completed") : tr("Mark as completed"), icon: "completed", act: () => app.edit((d) => d.setDone(t.id, !t.isDone)) }, { line: true, title: "" },
    { title: tr("Due today"), icon: "calendar", act: () => app.edit((d) => d.setDue(t.id, today)) }, { title: tr("Due tomorrow"), icon: "calendar", act: () => app.edit((d) => d.setDue(t.id, today + 1)) },
    ...(t.due === null ? [] : [{ title: tr("Remove due date"), icon: "calendar", act: () => app.edit((d) => d.setDue(t.id, null)) }]), { line: true, title: "" },
    ...(app.db.sharedList(t.list) ? [{ title: tr("Assign to"), icon: "person-add", items: assignItems(app, t.list, queries.assignee(app.db, t)?.id ?? null, (m) => app.edit((d) => d.assign(t.id, m))) }] : []),
    { title: tr("Categories"), icon: "tag", items: categoryItems(app, [t]) },
    { title: tr("Move to…"), icon: "list", items: listItems(app, t) },
    { title: tr("Select tasks"), icon: "select", act: () => app.select([t.id], true) },
    { title: tr("Delete task"), icon: "delete", danger: true, act: () => app.deleteTask(t.id) },
  ];
}

/** What stands under the title of a task */
function About({ task: t, view, steps, inside }: { task: Task; view: View | null; steps?: [number, number]; inside?: string }) {
  const app = useApp(), { db, state: { today } } = app;
  if (inside !== undefined) return <span class="about">{inside}</span>;
  const { due } = t, late = !t.isDone && due !== null && due < today, out: preact.ComponentChildren[] = [];
  if (view !== "myday" && view !== "planned" && isInMyDay(app.db, t, today)) out.push(<><Icon name="my-day" size={13} />{tr("My Day")}</>);
  // Planned tasks already have the day in the title of their section.
  if (due !== null && (view !== "planned" || late)) out.push(<span class={late ? "late" : ""}>{words.dayName(due, today)}</span>);
  if (t.reminder !== null && !t.isDone) out.push(<><Icon name="reminder" size={13} />{words.reminder(t.reminder, view === "planned" ? (due ?? today) : today)}</>);
  if (t.rule) out.push(<><Icon name="repeat" size={13} />{words.rule(t.rule)}</>);
  if (steps) out.push(tr("{0} of {1}", ...steps));
  if (view === null || (listOf(view) === null && view !== "all")) out.push(listName(db.list(t.list)));
  for (const c of t.categories) out.push(<span class="category"><i style={{ backgroundColor: PEOPLE[categoryTone(c)] }} />{c}</span>);
  if (t.files.length) out.push(<Icon name="attach" size={14} title={tr("Files")} />);
  if (t.note) out.push(<Icon name="note" size={14} title={tr("Note")} />);
  return out.length ? <span class="about">{out.map((x, i) => <span key={i}>{x}</span>)}</span> : null;
}

/** Who should do the task or has done it */
function Who({ task: t }: { task: Task }) {
  const { db } = useApp(), by = queries.completer(db, t), person = by ?? queries.assignee(db, t);
  return person && <Face person={person} small title={by ? tr("Completed: {0}", words.called(by.name)) : tr("Assigned to {0}", words.called(person.name))} />;
}

type Line = { title: string; toggle?: boolean } | { task: Task; inside?: string };

export function Tasks({ onDrag }: { onDrag: (list: string) => void }) {
  const app = useApp(), { db, state } = app, { today, search } = state, view = state.view, list = listOf(view) === null ? null : db.list(listOf(view)!);
  const shared = list ? db.sharedList(list.id) : null, query = search.trim(), open = queries.open(db, view, today), done = queries.done(db, view, today), theme = themeOf(view, db), steps = new Map<string, [number, number]>();
  for (const s of db.steps) {
    const [n, all] = steps.get(s.task) ?? [0, 0];
    steps.set(s.task, [n + Number(s.isDone), all + 1]);
  }
  const lines: Line[] = [], sections = view === "planned" || view === "all" || view === "completed";
  let [title, about] = [words.viewName(view, db), ""];
  if (query) {
    const found = queries.search(db, query);
    [title, about] = [tr("Search"), ""];
    if (found.tasks.length) lines.push({ title: tr("Tasks") }, ...found.tasks.map((task) => ({ task })));
    if (found.inside.length) lines.push({ title: tr("In steps and notes") }, ...found.inside.map(([task, inside]) => ({ task, inside })));
  } else {
    if (view === "myday") about = words.fullDate(today);
    else if (list) about = [words.taskCount(open.length), done.length ? words.doneCount(done.length) : "", shared ? tr("Members: {0}", db.people(shared).length) : ""].filter(Boolean).join(" · ");
    let last = "";
    for (const task of view === "completed" ? done : open) {
      const name = view === "planned" ? (task.due! < today ? tr("Overdue") : words.dayName(task.due!, today)) : view === "all" ? listName(db.list(task.list)) : words.dayName(dayAt(task.completed), today);
      if (sections && name !== last) lines.push({ title: (last = name) });
      lines.push({ task });
    }
    if (view !== "completed" && done.length && (list?.showsCompleted ?? true)) {
      const shown = db.settings.done_open !== false;
      lines.push({ title: `${tr("Completed")} ${done.length}`, toggle: shown });
      if (shown) lines.push(...done.map((task) => ({ task })));
    }
  }
  const movable = !query && !sections && !list?.sort;
  const drag = useDrag((from, to) => movable && app.edit((d) => d.reorder("tasks", open, from, to)), (from, to) => app.edit((d) => d.edit("tasks", (query ? lines.filter((l) => "task" in l)[from] : { task: open[from] }).task.id, { list_id: to })));
  useEffect(() => onDrag(drag.list), [drag.list]);
  const pane = useRef<HTMLElement>(null);
  useEffect(() => pane.current?.querySelector(".scroll")?.scrollTo(0, 0), [view, query]);
  // The arrows walk through the tasks.
  const keys = (e: KeyboardEvent): void => {
    if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
    const all = [...pane.current!.querySelectorAll<HTMLElement>(".task .open")], at = all.indexOf(document.activeElement as HTMLElement);
    if (at < 0) return;
    e.preventDefault();
    all[at + (e.key === "ArrowDown" ? 1 : -1)]?.focus();
  };

  // Ctrl adds a task to the chosen ones, Shift all up to it.
  const { selected, selecting } = state, order = lines.flatMap((l) => ("task" in l ? [l.task.id] : [])), chosenTasks = order.filter((id) => selected.includes(id)).map((id) => db.task(id)!), anchor = useRef("");
  const click = (e: MouseEvent, id: string): void => {
    if (e.shiftKey && (selected.length || state.task)) {
      const [a, b] = [order.indexOf(anchor.current || state.task), order.indexOf(id)].sort((x, y) => x - y);
      app.select([...new Set([...(e.ctrlKey || e.metaKey ? selected : []), ...order.slice(Math.max(a, 0), b + 1)])]);
      return;
    }
    anchor.current = id;
    if (e.ctrlKey || e.metaKey || selecting) app.toggle(id);
    else {
      if (selected.length) app.select([]);
      app.openTask(id);
    }
  };

  return (
    <main class="tasks" ref={pane} aria-label={title} onKeyDown={keys}>
      <header>
        <IconButton icon="menu" class="icon-button to-lists" title={tr("Lists")} onClick={() => app.showLists()} />
        <div class="titles">
          <h1>{title}</h1>{about && <p>{about}</p>}
          {list?.sort && !query && <button type="button" class="sorted" title={tr("Clear sorting")} onClick={() => app.edit((d) => d.edit("lists", list.id, { sort_by: null }))}>{words.sortedBy(list.sort)}<Icon name="close" size={12} /></button>}
        </div>
        {view === "myday" && !query && <IconButton icon="suggestions" title={tr("Suggestions")} onClick={() => app.update({ panel: "suggestions" })} />}
        {list && !list.isDefault && !query && <IconButton icon="people" title={shared ? tr("Members") : tr("Share list")} onClick={() => app.openShare(list.id)} />}
        {list && !query && <IconButton icon="sort" title={tr("Sort")} onClick={(e) => app.menu(e.currentTarget, [
          { title: tr("Custom order"), checked: !list.sort, act: () => app.edit((d) => d.edit("lists", list.id, { sort_by: null })) },
          ...SORTS.map((s) => ({ title: tr(words.SORT_NAMES[s]), checked: list.sort === s, act: () => app.edit((d) => d.edit("lists", list.id, { sort_by: s })) })),
        ])} />}
        {!query && <IconButton icon="theme" title={tr("Theme")} onClick={() => app.update({ panel: "themes" })} />}
        {list && !query && <IconButton icon="more" title={tr("List options")} onClick={(e) => app.menu(e.currentTarget, [
          { title: tr("Select tasks"), icon: "select", act: () => app.select([], true) },
          { title: list.showsCompleted ? tr("Hide completed") : tr("Show completed"), icon: "eye", act: () => app.edit((d) => d.edit("lists", list.id, { show_completed: !list.showsCompleted })) },
          ...(list.isDefault ? [] : [
            { title: tr("Rename"), icon: "edit", act: () => app.name(tr("List name"), list.name, (name) => app.edit((d) => d.edit("lists", list.id, { name }))) }, { line: true, title: "" },
            shared && !db.owns(shared) ? { title: tr("Leave list"), icon: "sign-out", danger: true, act: () => app.leaveList(list.id) } : { title: tr("Delete list"), icon: "delete", danger: true, act: () => app.deleteList(list.id) },
          ]),
        ])} />}
      </header>
      {shared && !query && db.shared.get(shared)?.locked && <p class="locked"><Icon name="key" />{tr("This list has a new link. Ask the owner for it. What you change until then stays on this device.")}</p>}
      <div class="scroll">
        {lines.length === 0 && <Empty view={view} searching={!!query} />}
        <ul data-places>
          {lines.map((l, i) => {
            if (!("task" in l)) {
              return <li class="section" key={`s${l.title}`}>{l.toggle === undefined ? <h2>{l.title}</h2>
                : <button type="button" aria-expanded={l.toggle} onClick={() => app.edit((d) => d.set("done_open", !l.toggle))}><Icon name={l.toggle ? "chevron" : "chevron-right"} size={14} />{l.title}</button>}</li>;
            }
            const t = l.task, place = query ? i : open.indexOf(t), own = query ? lines.slice(0, i).filter((x) => "task" in x).length : place;
            return (
              <li key={t.id} class={`task${state.task === t.id ? " chosen" : ""}${selected.includes(t.id) ? " selected" : ""}${drag.mark(own)}`} aria-selected={selected.length || selecting ? selected.includes(t.id) : undefined} data-place={t.isDone ? undefined : own}
                onPointerDown={t.isDone ? undefined : (e) => drag.start(e as PointerEvent, own)} onMouseDown={(e) => e.shiftKey && e.preventDefault()} onClick={(e) => click(e, t.id)} onContextMenu={(e) => (e.preventDefault(), document.body.classList.contains("moving") || app.menu({ x: e.clientX, y: e.clientY }, selected.length > 1 && selected.includes(t.id) ? selectionMenus(app, chosenTasks) : taskMenu(app, t)))}>
                <Check done={t.isDone} onChange={() => app.edit((d) => d.setDone(t.id, !t.isDone))} />
                <span class="open" role="button" tabIndex={0} onKeyDown={(e) => {
                  if (e.key === "Enter") selecting ? app.toggle(t.id) : app.openTask(t.id);
                  else if (e.key === " " && (e.ctrlKey || selecting)) app.toggle(t.id);
                  else if (e.key === " ") app.edit((d) => d.setDone(t.id, !t.isDone));
                  else if (e.key === "Delete") app.deleteTasks(selected.includes(t.id) ? selected : [t.id]);
                  else return;
                  e.preventDefault();
                }}><span class={t.isDone ? "title is-done" : "title"}>{t.title}</span><About task={t} view={query ? null : view} steps={steps.get(t.id)} inside={l.inside} /></span>
                {(view !== "assigned" || query) && <Who task={t} />}
                <Star on={t.isImportant} onChange={() => app.edit((d) => setImportant(d, t.id, !t.isImportant))} />
              </li>
            );
          })}
        </ul>
      </div>
      {selected.length || selecting ? (
        <div class="selection" role="toolbar" aria-label={tr("Selected: {0}", selected.length)}>
          <IconButton icon="close" size={16} title={tr("Cancel")} onClick={() => app.select([], false)} /><strong>{tr("Selected: {0}", selected.length)}</strong>
          <IconButton icon="select" title={tr("Select all")} onClick={() => app.select(order)} />
          {selectionMenus(app, chosenTasks).map((i) => <IconButton key={i.icon} icon={i.icon as IconName} title={i.title} disabled={!selected.length} onClick={(e) => (i.items ? app.menu(e.currentTarget, i.items) : i.act!())} />)}
        </div>
      ) : view !== "completed" && view !== "assigned" && !query && <NewTask view={view} theme={theme} />}
    </main>
  );
}

function Empty({ view, searching }: { view: View; searching: boolean }) {
  const app = useApp();
  const [title, text] = searching ? [tr("Nothing found"), ""] : ({
    myday: [tr("Plan your day"), tr("Add the tasks you want to work on today. Tomorrow the list starts fresh.")], important: [tr("No important tasks"), tr("Star a task and it will appear here.")],
    planned: [tr("Nothing planned"), tr("Tasks with a due date appear here.")], assigned: [tr("Nothing assigned to you"), tr("Tasks from shared lists that are assigned to you appear here.")], completed: [tr("Nothing completed yet"), tr("Completed tasks appear here.")],
  } as Record<string, string[]>)[view] ?? [tr("The list is empty"), tr("Add your first task below.")];
  return (
    <div class="empty"><h2>{title}</h2>{text && <p>{text}</p>}
      {!app.db.tasks.length && !searching && <Button icon="import" onClick={() => app.openImport()}>{tr("Import from Microsoft To Do")}</Button>}
    </div>
  );
}

function NewTask({ view, theme }: { view: View; theme: Theme }) {
  const app = useApp(), { today } = app.state, [title, setTitle] = useState(""), [due, setDue] = useState<Day | null>(null), [at, setAt] = useState<Moment | null>(null), [rule, setRule] = useState<Recurrence | null>(null), field = useRef<HTMLInputElement>(null);
  // In a shared list: “@” and the beginning of a name
  const shared = listOf(view) === null ? null : app.db.sharedList(listOf(view)!), [picked, setWho] = useState<string | null>(null), [marked, mark] = useState(0), [ignored, ignore] = useState("");
  const who = shared ? app.db.people(shared).find((p) => p.id === picked) : undefined; // the members of another list have other ids
  const meant = shared && title !== ignored ? queries.mention(title, app.db.people(shared)) : null, found = meant?.found.slice(0, 6) ?? [], current = Math.max(0, Math.min(marked, found.length - 1));
  const choose = (p: queries.Person): void => {
    setWho(p.id);
    setTitle(meant!.rest && `${meant!.rest} `);
    mark(0);
    field.current?.focus();
  };
  const keys = (e: KeyboardEvent): void => {
    if (!meant) return e.key === "Escape" ? field.current?.blur() : undefined;
    if (e.key === "ArrowDown" || e.key === "ArrowUp") mark((current + (e.key === "ArrowDown" ? 1 : found.length - 1)) % found.length);
    else if (e.key === "Enter" || e.key === "Tab") choose(found[current]!);
    else if (e.key === "Escape") ignore(title);
    else return;
    e.preventDefault();
    e.stopPropagation();
  };
  const add = (): void => {
    const text = title.trim().slice(0, 1000);
    if (!text) return;
    app.edit((d) => d.addTask({ title: text, list: listOf(view), important: view === "important", myDay: view === "myday", due: due ?? (view === "planned" ? today : null), reminder: at, rule, assignee: who?.id ?? null }));
    setTitle("");
    setWho(null);
    setDue(null);
    setAt(null);
    setRule(null);
    field.current?.focus();
  };
  const choice = (icon: IconName, name: string, value: string, items: () => Item[]) => (
    <button type="button" class={value ? "choice set" : "choice"} aria-label={name} title={name} onClick={(e) => app.menu(e.currentTarget, items())}><Icon name={icon} size={18} />{value}</button>
  );
  return (
    <form class={title ? "new typing" : "new"} style={{ "--tint": theme.tint }} onSubmit={(e) => (e.preventDefault(), add())}>
      <Icon name="add" />
      <input id="new-task" ref={field} value={title} placeholder={tr("Add a task")} aria-label={tr("Add a task")} maxLength={1000} autocomplete="off" enterkeyhint="done"
        onInput={(e) => setTitle(e.currentTarget.value)} onKeyDown={keys} role={meant ? "combobox" : undefined} aria-expanded={meant ? true : undefined} aria-controls={meant ? "mentions" : undefined} aria-activedescendant={meant ? `mention-${current}` : undefined} />
      {meant && (
        <ul class="mentions" id="mentions" role="listbox" aria-label={tr("Assign to")}>
          {found.map((p, i) => <li key={p.id} id={`mention-${i}`} role="option" aria-selected={i === current} onPointerDown={(e) => (e.preventDefault(), choose(p))}><Face person={p} small />{words.called(p.name)}</li>)}
        </ul>
      )}
      {(title || who) && (
        <div class="choices">
          {choice("calendar", tr("Due date"), due === null ? "" : words.dayName(due, today), () => dueItems(app, due, setDue))}
          {choice("reminder", tr("Reminder"), at === null ? "" : words.reminder(at, today), () => reminderItems(app, at, setAt))}
          {choice("repeat", tr("Repeat"), rule ? words.rule(rule) : "", () => ruleItems(app, rule, setRule))}
          {shared && choice("person-add", tr("Assign to"), who ? words.called(who.name) : "", () => assignItems(app, shared, who?.id ?? null, setWho))}
          <Button kind="main" type="submit">{tr("Add")}</Button>
        </div>
      )}
    </form>
  );
}
