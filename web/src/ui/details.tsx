import { useEffect, useRef, useState } from "preact/hooks";
import type { Item } from "../app.ts";
import type { Task } from "../core/entities.ts";
import * as words from "../words.ts";
import { listName, tr } from "../words.ts";
import { Check, Icon, type IconName, IconButton, LiveText, Star, useApp, useDrag } from "./parts.tsx";
import { assignee, completer } from "../core/queries.ts";
import { assignItems, dueItems, listItems, reminderItems, ruleItems } from "./tasks.tsx";

export function Details({ task: t }: { task: Task }) {
  const app = useApp(), { db, state: { today } } = app, steps = db.stepsOf(t.id), [step, setStep] = useState(""), inMyDay = t.myDay === today, who = assignee(db, t), by = completer(db, t), pane = useRef<HTMLElement>(null);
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
    <aside class="details" ref={pane} tabIndex={-1} aria-label={t.title} onKeyDown={(e) => e.key === "Escape" && !app.state.menu && app.openTask("")}>
      <header><IconButton icon="close" size={16} title={tr("Close")} onClick={() => app.openTask("")} /></header>
      <div class="scroll">
        <section>
          <div class="head">
            <Check done={t.isDone} onChange={() => app.edit((d) => d.setDone(t.id, !t.isDone))} />
            <LiveText id={t.id} text={t.title} title={tr("Task")} className={t.isDone ? "title is-done" : "title"} onSave={(text) => cut(text) && app.edit((d) => d.edit("tasks", t.id, { title: cut(text) }))} />
            <Star on={t.isImportant} onChange={() => app.edit((d) => d.edit("tasks", t.id, { is_important: !t.isImportant }))} />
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
            <button type="button" aria-pressed={inMyDay} onClick={() => app.edit((d) => d.setMyDay(t.id, !inMyDay))}><Icon name="my-day" /><span>{inMyDay ? tr("Added to My Day") : tr("Add to My Day")}</span></button>
          </div>
        </section>
        <section>
          {option("reminder", tr("Reminder"), t.reminder === null ? "" : words.reminder(t.reminder, today), () => reminderItems(app, t.reminder, (at) => app.edit((d) => d.setReminder(t.id, at))), () => app.edit((d) => d.setReminder(t.id, null)))}
          {option("calendar", tr("Due date"), t.due === null ? "" : tr("Due: {0}", words.dayName(t.due, today)), () => dueItems(app, t.due, (due) => app.edit((d) => d.setDue(t.id, due))), () => app.edit((d) => d.setDue(t.id, null)), !t.isDone && t.due !== null && t.due < today)}
          {option("repeat", tr("Repeat"), t.rule ? words.rule(t.rule) : "", () => ruleItems(app, t.rule, (r) => app.edit((d) => d.setRule(t.id, r))), () => app.edit((d) => d.setRule(t.id, null)))}
          {db.sharedList(t.list) && option("person-add", tr("Assign to"), who ? tr("Assigned to {0}", words.called(who.name)) : "", () => assignItems(app, t.list, who?.id ?? null, (m) => app.edit((d) => d.assign(t.id, m))), () => app.edit((d) => d.assign(t.id, null)))}
          {option("list", tr("List"), listName(db.list(t.list)), () => listItems(app, t))}
        </section>
        <section class="note"><LiveText id={t.id} text={t.note} title={tr("Note")} prompt={tr("Add note")} lines onSave={(text, from) => app.edit((d) => d.setNote(t.id, text, from))} /></section>
      </div>
      <footer><span>{words.footer(t.created, t.isDone ? t.completed : null, today, by ? words.called(by.name) : "")}</span><IconButton icon="delete" title={tr("Delete task")} onClick={() => app.deleteTask(t.id)} /></footer>
    </aside>
  );
}
