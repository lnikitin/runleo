import { useEffect, useRef, useState } from "preact/hooks";
import type { Item } from "../app.ts";
import { isInMyDay, setCategories, setImportant, setMyDay } from "../core/choices.ts";
import type { Task } from "../core/entities.ts";
import type { Attachment, Upload } from "../core/files.ts";
import * as words from "../words.ts";
import { listName, tr } from "../words.ts";
import { Check, FileBadge, Icon, type IconName, IconButton, LiveText, Star, useApp, useDrag } from "./parts.tsx";
import { assignee, completer } from "../core/queries.ts";
import { NoteField } from "./note.tsx";
import { assignItems, categoryItems, dueItems, listItems, reminderItems, ruleItems } from "./tasks.tsx";

/** Files of the task, those that are still on their way, and the way to add one */
function Files({ task: t }: { task: Task }) {
  const app = useApp(), { db } = app, { progress } = app.syncer.files, waiting = db.uploadsOf(t.id), picker = useRef<HTMLInputElement>(null);
  if (!t.files.length && !waiting.length && !db.allowsFiles) return null;
  const percent = (f: Attachment): number => Math.round((progress.get(f.id) ?? 0) * 100);
  const row = (f: Attachment, about: string, u?: Upload) => (
    <li key={f.id} class={u?.problem ? "file late" : "file"}>
      <button type="button" disabled={!!u && !u.problem} onClick={() => (u ? app.edit((d) => d.retryFile(u.id)) : void app.openFile(f))}>
        <FileBadge name={f.name} /><span><span class="name">{f.name}</span><small>{about}</small></span>{u?.problem && <Icon name="sync" size={16} />}
      </button>
      {progress.has(f.id) && <progress value={progress.get(f.id)} aria-label={about} />}
      <IconButton icon="close" size={12} title={`${tr("Delete file")}: ${f.name}`} onClick={() => app.removeFile(t.id, f, !u)} />
    </li>
  );
  return (
    <section>
      <ul class="files" aria-label={tr("Files")}>
        {t.files.map((f) => row(f, progress.has(f.id) ? tr("Loading: {0}%", percent(f)) : words.size(f.size)))}
        {waiting.map((u) => row(u, u.problem ? `${words.notSent(u.problem)}. ${tr("Try again")}` : progress.has(u.id) ? tr("Sending: {0}%", percent(u)) : tr("Waiting to be sent"), u))}
      </ul>
      {db.allowsFiles && <div class="option"><button type="button" onClick={() => picker.current?.click()}><Icon name="attach" /><span>{tr("Add file")}</span></button></div>}
      <input ref={picker} type="file" multiple hidden onChange={(e) => {
        const files = [...(e.currentTarget.files ?? [])];
        e.currentTarget.value = ""; // the same file can be chosen again
        void app.addFiles(t.id, files);
      }} />
    </section>
  );
}

export function Details({ task: t }: { task: Task }) {
  const app = useApp(), { db, state: { today } } = app, steps = db.stepsOf(t.id), [step, setStep] = useState(""), inMyDay = isInMyDay(db, t, today), who = assignee(db, t), by = completer(db, t), pane = useRef<HTMLElement>(null), [over, setOver] = useState(false);
  const drag = useDrag((from, to) => app.edit((d) => d.reorder("steps", steps, from, to)));
  const cut = (text: string): string => text.replaceAll("\n", " ").trim().slice(0, 1000);
  useEffect(() => {
    // On a phone the details are a screen of their own.
    if (innerWidth < 1000) pane.current?.focus();
  }, [t.id]);
  const option = (icon: IconName, name: string, value: string, items: () => Item[], remove?: () => void, late = false) => (
    <div class={`option${value ? " set" : ""}${late ? " late" : ""}`}>
      <button type="button" onClick={(e) => app.menu(e.currentTarget, items())} aria-label={value ? `${name}: ${value}` : name}><Icon name={icon} /><span>{value || name}</span></button>
      {value && remove && <IconButton icon="close" size={12} title={tr("Remove")} onClick={remove} />}
    </div>
  );
  return (
    <aside class={over ? "details over" : "details"} ref={pane} tabIndex={-1} aria-label={t.title}
      onDragOver={(e) => {
        if (!db.allowsFiles || !e.dataTransfer?.types.includes("Files")) return;
        e.preventDefault();
        setOver(true);
      }} onDragLeave={(e) => e.currentTarget.contains(e.relatedTarget as Node | null) || setOver(false)} onDrop={(e) => {
        setOver(false);
        if (db.allowsFiles && e.dataTransfer?.files.length) void app.addFiles(t.id, [...e.dataTransfer.files]);
      }} onKeyDown={(e) => e.key === "Escape" && !app.state.menu && app.openTask("")}>
      <header><IconButton icon="close" size={16} title={tr("Close")} onClick={() => app.openTask("")} /></header>
      <div class="scroll">
        <section>
          <div class="head">
            <Check done={t.isDone} onChange={() => app.edit((d) => d.setDone(t.id, !t.isDone))} />
            <LiveText id={t.id} text={t.title} title={tr("Task")} className={t.isDone ? "title is-done" : "title"} onSave={(text) => cut(text) && app.edit((d) => d.edit("tasks", t.id, { title: cut(text) }))} />
            <Star on={t.isImportant} onChange={() => app.edit((d) => setImportant(d, t.id, !t.isImportant))} />
          </div>
          <ul class="steps" data-places>
            {steps.map((s, i) => (
              <li key={s.id} class={`step${drag.mark(i)}`} data-place={i} onPointerDown={(e) => drag.start(e as PointerEvent, i)}>
                <Check done={s.isDone} onChange={() => app.edit((d) => d.edit("steps", s.id, { is_completed: !s.isDone }))} />
                <LiveText id={s.id} text={s.title} title={tr("Step")} className={s.isDone ? "is-done" : ""} onSave={(text) => app.edit((d) => (cut(text) ? d.edit("steps", s.id, { title: cut(text) }) : d.delete("steps", s.id)))} />
                <IconButton icon="more" size={16} title={tr("Step options")} onClick={(e) => app.menu(e.currentTarget, [
                  { title: tr("Create task from step"), icon: "add", act: () => app.edit((d) => { d.addTask({ title: s.title, list: t.list }); d.delete("steps", s.id); }) },
                  { title: tr("Delete step"), icon: "delete", danger: true, act: () => app.edit((d) => d.delete("steps", s.id)) },
                ])} />
              </li>
            ))}
          </ul>
          <form class="new-step" onSubmit={(e) => {
            e.preventDefault();
            if (cut(step)) app.edit((d) => d.addStep(cut(step), t.id));
            setStep("");
          }}><Icon name="add" /><input value={step} placeholder={steps.length ? tr("Next step") : tr("Add step")} aria-label={tr("Add step")} maxLength={1000} autocomplete="off" enterkeyhint="done" onInput={(e) => setStep(e.currentTarget.value)} /></form>
        </section>
        <section>
          <div class={inMyDay ? "option set" : "option"}>
            <button type="button" aria-pressed={inMyDay} onClick={() => app.edit((d) => setMyDay(d, t.id, !inMyDay))}><Icon name="my-day" /><span>{inMyDay ? tr("Added to My Day") : tr("Add to My Day")}</span></button>
          </div>
        </section>
        <section>
          {option("reminder", tr("Reminder"), t.reminder === null ? "" : words.reminder(t.reminder, today), () => reminderItems(app, t.reminder, (at) => app.edit((d) => d.setReminder(t.id, at))), () => app.edit((d) => d.setReminder(t.id, null)))}
          {option("calendar", tr("Due date"), t.due === null ? "" : tr("Due: {0}", words.dayName(t.due, today)), () => dueItems(app, t.due, (due) => app.edit((d) => d.setDue(t.id, due))), () => app.edit((d) => d.setDue(t.id, null)), !t.isDone && t.due !== null && t.due < today)}
          {option("repeat", tr("Repeat"), t.rule ? words.rule(t.rule) : "", () => ruleItems(app, t.rule, (r) => app.edit((d) => d.setRule(t.id, r))), () => app.edit((d) => d.setRule(t.id, null)))}
          {db.sharedList(t.list) && option("person-add", tr("Assign to"), who ? tr("Assigned to {0}", words.called(who.name)) : "", () => assignItems(app, t.list, who?.id ?? null, (m) => app.edit((d) => d.assign(t.id, m))), () => app.edit((d) => d.assign(t.id, null)))}
          {option("tag", tr("Categories"), t.categories.join(", "), () => categoryItems(app, [t]), () => app.edit((d) => setCategories(d, t.id, [])))}
          {option("list", tr("List"), listName(db.list(t.list)), () => listItems(app, t))}
        </section>
        <Files task={t} />
        <section class="note"><NoteField id={t.id} text={t.note} onSave={(text, from) => app.edit((d) => d.setNote(t.id, text, from))} /></section>
      </div>
      <footer><span>{words.footer(t.created, t.isDone ? t.completed : null, today, by ? words.called(by.name) : "")}</span><IconButton icon="delete" title={tr("Delete task")} onClick={() => app.deleteTask(t.id)} /></footer>
    </aside>
  );
}
