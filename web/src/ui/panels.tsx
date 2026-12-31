import { useEffect, useRef, useState } from "preact/hooks";
import { VERSION } from "../app.ts";
import { type Choice, choose, chosen, hide, hides, setMyDay } from "../core/choices.ts";
import { type Day, type Moment, dayAt, day as makeDay, monday, parts, timeOn } from "../core/day.ts";
import type { Task, View } from "../core/entities.ts";
import { qrText } from "../core/keys.ts";
import { suggestions } from "../core/queries.ts";
import { FREQUENCIES, every } from "../core/recurrence.ts";
import { qrCode } from "../qr.ts";
import { THEMES, photoKey, small, themeOf } from "../themes.ts";
import { LANGUAGES, dayName, listName, month, size, time, tr, viewName, weekdays } from "../words.ts";
import { Share } from "./sharing.tsx";
import { Button, Buttons, Dialog, Icon, IconButton, Problem, QR, Switch, useApp } from "./parts.tsx";

export function Panels() {
  const { panel } = useApp().state;
  const all = { settings: Settings, themes: Themes, suggestions: Suggestions, import: Import, code: Code, "enter-code": EnterCode, name: Name, add: Add, ask: Ask, date: Calendar, repeat: Repeat, share: Share };
  const One = panel ? all[panel] : null;
  return One && <One key={panel} />;
}

/** A new task from what another app has shared */
function Add() {
  const app = useApp(), { title: given, note } = app.state.adding!, [title, setTitle] = useState(given), [list, setList] = useState(app.db.defaultList?.id ?? "");
  const add = (e: Event): void => {
    e.preventDefault();
    if (!title.trim()) return;
    const id = app.edit((d) => {
      const id = d.addTask({ title: title.trim(), list });
      if (id && note) d.setNote(id, note, "");
      return id;
    });
    app.close();
    if (id) app.show(`list:${list}`, id);
  };
  return (
    <Dialog title={tr("Add a task")} wide={440}>
      <form onSubmit={add}>
        <input class="field" data-first value={title} aria-label={tr("Task")} maxLength={1000} onInput={(e) => setTitle(e.currentTarget.value)} />
        {note && <p class="small given">{note}</p>}
        <button type="button" class="row" onClick={(e) => app.menu(e.currentTarget, app.db.lists.map((l) => ({ title: listName(l), checked: l.id === list, act: () => setList(l.id) })))}><span>{tr("List")}: {listName(app.db.list(list))}</span><Icon name="chevron" size={16} /></button>
        <Buttons><Button onClick={() => app.close()}>{tr("Cancel")}</Button><Button kind="main" type="submit" disabled={!title.trim()}>{tr("Add")}</Button></Buttons>
      </form>
    </Dialog>
  );
}

function Name() {
  const app = useApp(), n = app.state.naming!, [name, setName] = useState(n.name), most = n.most ?? 200, text = name.trim().slice(0, most);
  const save = (e: Event): void => {
    e.preventDefault();
    if (!text) return;
    app.close();
    n.done(text);
  };
  return (
    <Dialog title={n.title} wide={380}>
      <form onSubmit={save}>
        <input class="field" data-first value={name} aria-label={n.title} maxLength={most} onInput={(e) => setName(e.currentTarget.value)} />
        <Buttons><Button onClick={() => app.close()}>{tr("Cancel")}</Button><Button kind="main" type="submit" disabled={!text}>{tr("Save")}</Button></Buttons>
      </form>
    </Dialog>
  );
}

function Ask() {
  const app = useApp(), q = app.state.asking!;
  return (
    <Dialog title={q.title} wide={420}>
      <p>{q.text}</p>
      <Buttons><Button data-first onClick={() => (app.close(), q.back?.())}>{tr("Cancel")}</Button><Button kind="danger" onClick={() => (app.close(), q.act())}>{q.yes}</Button></Buttons>
    </Dialog>
  );
}

function Calendar() {
  const app = useApp(), p = app.state.picking!, { today } = app.state, withTime = p.kind === "reminder", start = p.at ?? (Math.floor(Date.now() / 3_600_000) + 1) * 3_600_000;
  const [chosen, choose] = useState<Day>(withTime ? dayAt(start) : (p.day ?? today)), [clock, setClock] = useState(time(start)), [shown, show] = useState(parts(chosen));
  const first = makeDay(shown.year, shown.month, 1), days = Array.from({ length: 42 }, (_, i) => monday(first) + i), grid = useRef<HTMLDivElement>(null);
  const turn = (by: number): void => show(parts(makeDay(shown.year, shown.month + by, 1)));
  const save = (): void => {
    app.close();
    const [hour, minute] = clock.split(":").map(Number);
    p.done(withTime ? (timeOn(chosen, hour || 0, minute || 0) as Moment) : chosen);
  };
  const keys = (e: KeyboardEvent): void => {
    const by = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }[e.key];
    if (!by) return;
    e.preventDefault();
    choose(chosen + by);
    show(parts(chosen + by));
  };
  useEffect(() => { if (grid.current?.contains(document.activeElement)) grid.current.querySelector<HTMLElement>(".chosen")?.focus(); }, [chosen]);
  return (
    <Dialog title={withTime ? tr("Reminder") : tr("Due date")} wide={340}>
      <div class="month"><strong>{month(first)}</strong><IconButton icon="chevron-left" title={tr("Previous month")} onClick={() => turn(-1)} /><IconButton icon="chevron-right" title={tr("Next month")} onClick={() => turn(1)} /></div>
      <div class="calendar" ref={grid} onKeyDown={keys}>
        {weekdays().map((w) => <span key={w}>{w}</span>)}
        {days.map((d) => {
          const x = parts(d), on = d === chosen;
          return <button type="button" key={d} tabIndex={on ? 0 : -1} aria-pressed={on} aria-label={dayName(d, today)} class={`${on ? "chosen" : ""}${d === today ? " today" : ""}${x.month === shown.month ? "" : " outside"}`}
            onClick={() => choose(d)} onDblClick={save}>{x.day}</button>;
        })}
      </div>
      {withTime && <input class="field time" type="time" value={clock} aria-label={tr("Time")} onInput={(e) => setClock(e.currentTarget.value)} />}
      <Buttons><Button onClick={() => app.close()}>{tr("Cancel")}</Button><Button kind="main" onClick={save}>{tr("Save")}</Button></Buttons>
    </Dialog>
  );
}

function Repeat() {
  const app = useApp(), p = app.state.picking!, [rule, set] = useState(p.rule ?? every("weekly")), names = [tr("days"), tr("weeks"), tr("months"), tr("years")];
  const turn = (d: number): void => set({ ...rule, days: rule.days.includes(d) ? rule.days.filter((x) => x !== d) : [...rule.days, d] });
  return (
    <Dialog title={tr("Repeat every")} wide={420}>
      <div class="count">
        <Button disabled={rule.interval < 2} aria-label="−1" onClick={() => set({ ...rule, interval: rule.interval - 1 })}>–</Button><strong aria-live="polite">{rule.interval}</strong>
        <Button disabled={rule.interval > 98} aria-label="+1" onClick={() => set({ ...rule, interval: rule.interval + 1 })}>+</Button>
      </div>
      <div class="several" role="radiogroup">{FREQUENCIES.map((f, i) => <button type="button" key={f} role="radio" aria-checked={rule.frequency === f} onClick={() => set({ ...rule, frequency: f, day: null })}>{names[i]}</button>)}</div>
      {rule.frequency === "weekly" && <div class="weekdays">{weekdays().map((w, i) => <button type="button" key={w} aria-pressed={rule.days.includes(i + 1)} onClick={() => turn(i + 1)}>{w}</button>)}</div>}
      <Buttons><Button onClick={() => app.close()}>{tr("Cancel")}</Button>
        <Button kind="main" onClick={() => (app.close(), p.done({ ...every(rule.frequency, rule.interval, rule.frequency === "weekly" ? rule.days : []), day: rule.day }))}>{tr("Save")}</Button></Buttons>
    </Dialog>
  );
}

function Themes() {
  const app = useApp(), { db, state } = app, now = themeOf(state.view, db).id, hasPhoto = !!db.settings[photoKey(state.view)], file = useRef<HTMLInputElement>(null);
  const picture = (id: string, name: string, chosen: boolean, act: () => void, content: preact.ComponentChildren) => (
    <button type="button" key={id} class="picture" aria-pressed={chosen} onClick={act}>{content}<span>{name}</span></button>
  );
  return (
    <Dialog title={tr("Theme")} wide={520}>
      <div class="pictures">
        {THEMES.filter((t) => t.picture).map((t) => picture(t.id, tr(t.name), !hasPhoto && now === t.id, () => app.setTheme(t.id), <img src={small(t.id)} alt="" loading="lazy" />))}
        {picture("photo", tr("Your photo"), hasPhoto, () => file.current?.click(), <i><Icon name="image" /></i>)}
        {picture("none", tr("No picture"), !hasPhoto && !now, () => app.setTheme(null), <i><Icon name="close" /></i>)}
      </div>
      <input ref={file} type="file" accept="image/*" hidden onChange={(e) => e.currentTarget.files?.[0] && void app.usePhoto(e.currentTarget.files[0])} />
      <div class="colors">
        {THEMES.filter((t) => !t.picture).map((t) => (
          <button type="button" key={t.id} aria-label={tr(t.name)} title={tr(t.name)} aria-pressed={!hasPhoto && now === t.id} style={{ background: t.light ?? t.tint, color: t.light ? t.tint : "white" }} onClick={() => app.setTheme(t.id)}>
            {!hasPhoto && now === t.id && <Icon name="check" size={16} />}</button>
        ))}
      </div>
      {hasPhoto && <p class="small">{tr("The photo stays on this device. Other devices show the theme chosen before it.")}</p>}
    </Dialog>
  );
}

function Suggestions() {
  const app = useApp(), { db, state: { today } } = app, s = suggestions(db, today);
  const part = (title: string, tasks: Task[]) => tasks.length > 0 && (
    <section key={title}><h3>{title}</h3>
      {tasks.map((t) => (
        <button type="button" key={t.id} class="row" onClick={() => app.edit((d) => setMyDay(d, t.id, true))}>
          <span>{t.title}<small>{[listName(db.list(t.list)), t.due === null ? "" : dayName(t.due, today)].filter(Boolean).join(" · ")}</small></span><Icon name="add" />
        </button>
      ))}
    </section>
  );
  return (
    <Dialog title={tr("Suggestions")}>
      {part(tr("Due today or earlier"), s.due)}{part(tr("Not finished on previous days"), s.earlier)}{part(tr("Recently added"), s.recent)}
      {!s.due.length && !s.earlier.length && !s.recent.length && <p class="small">{tr("No suggestions")}</p>}
    </Dialog>
  );
}

/** `first`: the code has just been made, and the user has to decide */
export function Code({ first = false }: { first?: boolean }) {
  const app = useApp(), { code } = app.syncer, [copied, setCopied] = useState(false);
  if (!code) return <Dialog title={tr("Recovery code")}><p>{tr("The browser keeps the key and gives it to nobody, not even to this page. You will find the code in Asterleo on your phone or computer.")}</p></Dialog>;
  const copy = (): void => void navigator.clipboard.writeText(code).then(() => setCopied(true));
  return (
    <Dialog title={tr("Save your recovery code")} wide={480} stays={first}>
      <Problem />
      <p>{tr("Your tasks are encrypted on this device before they are sent. Nobody else can read them, not even the server.")}</p>
      <div class="code">
        <QR dark={qrCode(qrText(code))} />
        <div><output>{code}</output><Button icon={copied ? "check" : "copy"} onClick={copy}>{copied ? tr("Copied") : tr("Copy")}</Button></div>
      </div>
      <p>{tr("If you lose all your devices, only this code brings your tasks back. Keep it in a password manager or on paper.")}</p>
      <p class="small">{tr("Do not show this code to anyone: it opens all your tasks.")}</p>
      <Buttons>
        {first && <Button onClick={() => app.edit((d) => d.set("code_later", true))}>{tr("Later")}</Button>}
        <Button kind="main" onClick={() => (app.syncer.codeSaved(), app.close())}>{tr("I have saved the code")}</Button>
      </Buttons>
    </Dialog>
  );
}

export function EnterCode({ first = false }: { first?: boolean }) {
  const app = useApp(), { busy } = app.state, [code, setCode] = useState("");
  return (
    <Dialog title={tr("Enter the recovery code")} wide={460} stays={first}>
      <form onSubmit={(e) => (e.preventDefault(), void app.enterCode(code))}>
        <p>{tr("Your tasks are encrypted, and only your devices have the key. On a device where you are already signed in, open Settings → Recovery code.")}</p>
        <input class="field mono" data-first id="recovery-code" value={code} disabled={busy} placeholder="XXXX-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX" aria-label={tr("Recovery code")} autocomplete="off" autocapitalize="characters" spellcheck={false}
          onInput={(e) => setCode(e.currentTarget.value)} />
        <Problem />
        <Buttons>
          <Button disabled={busy} onClick={() => app.startOver()}>{tr("I do not have the code")}</Button>
          {first && <Button disabled={busy} onClick={() => app.leave("here")}>{tr("Sign out")}</Button>}
          <Button kind="main" type="submit" disabled={busy || !code.trim()}>{busy ? tr("Connecting…") : tr("Continue")}</Button>
        </Buttons>
      </form>
    </Dialog>
  );
}

export function FirstSync() {
  const app = useApp();
  return (
    <div class="wait" role="status"><span class="spinner" /><p>{tr("Loading your tasks…")}</p>{app.stage === "first-sync" && <Problem />}
      {app.error ? <Buttons><Button onClick={() => app.leave("here")}>{tr("Sign out")}</Button><Button kind="main" onClick={() => app.syncNow()}>{tr("Try again")}</Button></Buttons> : null}
    </div>
  );
}

function Import() {
  const app = useApp(), i = app.state.importing, { busy, problem } = app.state, r = i.result;
  const look = (title: string, ids: string[]) => ids.length > 0 && (
    <section><h3>{title}</h3>{ids.map((id) => app.db.task(id)).filter((t) => t !== null).map((t) => <button type="button" key={t.id} class="row" onClick={() => (app.close(), app.openTask(t.id))}>{t.title}</button>)}</section>
  );
  if (i.stage === "reading") {
    return (
      <Dialog title={tr("Import from Microsoft To Do")} wide={500} stays>
        <p><strong>{tr("Reading your tasks…")}</strong></p><progress value={i.done} max={i.all || 1} />
        <p class="small">{tr("Lists: {0} of {1}", i.done, i.all)}<br />{tr("Tasks: {0}", i.tasks)}</p>
        <Buttons><Button onClick={() => app.stopImport()}>{tr("Cancel")}</Button></Buttons>
      </Dialog>
    );
  }
  if (i.stage === "files") {
    return (
      <Dialog title={tr("Import from Microsoft To Do")} wide={500} stays>
        <p><strong>{tr("Copying the files…")}</strong></p><progress value={i.done} max={i.all || 1} />
        <p class="small">{tr("Tasks with files: {0} of {1}", i.done, i.all)}</p>
        <Buttons><Button disabled={app.skipsFiles} onClick={() => app.skipFiles()}>{tr("Skip the files")}</Button></Buttons>
      </Dialog>
    );
  }
  if (r) {
    return (
      <Dialog title={tr("Import finished")} wide={500}>
        <p class="result"><strong>{tr("Tasks added: {0}", r.added)}</strong>{i.files > 0 && <span>{tr("Files added: {0}", i.files)}</span>}{r.changed > 0 && <span>{tr("Tasks updated: {0}", r.changed)}</span>}{r.same > 0 && <span>{tr("Already up to date: {0}", r.same)}</span>}
          {r.deleted > 0 && <span>{tr("Deleted in Asterleo and not brought back: {0}", r.deleted)} <Button onClick={() => app.bringBack()}>{tr("Bring back")}</Button></span>}</p>
        {look(tr("Check the recurrence of these tasks: Asterleo repeats them in a simpler way."), i.data!.recurrence)}{look(tr("Not all files of these tasks were copied. They are still in Microsoft To Do."), i.data!.attachments)}
        <Buttons><Button kind="main" data-first onClick={() => app.close()}>{tr("Done")}</Button></Buttons>
      </Dialog>
    );
  }
  return (
    <Dialog title={tr("Import from Microsoft To Do")} wide={500}>
      <p>{tr("Lists, tasks, steps, notes, files, due dates, reminders and recurrences are copied. Nothing changes in Microsoft To Do.")}</p>
      <p>{tr("This device gets the tasks directly from Microsoft and encrypts them. The Asterleo server sees neither the tasks nor the permission to read them.")}</p>
      <p>{tr("You can repeat the import at any time: there will be no duplicates, and what you have changed in Asterleo stays.")}</p>
      <p class="small">{tr("Groups of lists, My Day and themes are not copied.")}</p>
      {i.missing && !problem && <p class="problem">{tr("This server is not set up for the import. Its administrator can turn it on.")}</p>}<Problem />
      <Buttons><Button kind="main" disabled={busy || !i.access} onClick={() => app.startImport()}>{tr("Continue with Microsoft")}</Button></Buttons>
    </Dialog>
  );
}

function Settings() {
  const app = useApp(), { db, state } = app, { lang, mode, terms } = db.settings, has = "Notification" in globalThis;
  const name = db.username.endsWith("@privaterelay.appleid.com") ? tr("Apple account") : db.username;
  const setting = (title: string, about: string, control: preact.ComponentChildren) => <div class="setting"><div><span>{title}</span>{about && <small>{about}</small>}</div>{control}</div>;
  const several = (title: string, names: string[], chosen: number, act: (i: number) => void) => (
    <div class="several" role="radiogroup" aria-label={title}>{names.map((n, i) => <button type="button" key={n} role="radio" aria-checked={chosen === i} onClick={() => act(i)}>{n}</button>)}</div>
  );
  const set = (key: string, value: string | number | null): void => {
    app.edit((d) => d.set(key, value));
    app.applySettings();
  };
  return (
    <Dialog title={tr("Settings")} wide={620}>
      <Problem />
      <section class="box">
        {setting(name, new URL(db.server).host, <Button onClick={() => app.leave("here")}>{tr("Sign out")}</Button>)}
        {setting(tr("Recovery code"), tr("Needed to connect a new device"), <Button onClick={() => app.update({ panel: "code", problem: "" })}>{tr("Show")}</Button>)}
        {db.allowsFiles && setting(tr("Space for files"), tr("{0} of {1} are taken", size(db.room!.used), size(db.room!.limit)), <progress class="short" value={db.room!.used / db.room!.limit} aria-hidden="true" />)}
        {setting(tr("Import from Microsoft To Do"), "", <Button onClick={() => app.openImport()}>{tr("Import")}</Button>)}
      </section>
      <h3>{tr("Tasks")}</h3>
      <section class="box" aria-label={tr("Tasks")}>
        {([["new_below", tr("Add new tasks on top"), true], ["important_first", tr("Move important tasks to the top")], ["ask_before_deleting", tr("Confirm before deleting")], ["due_in_my_day", tr("Show tasks due today in My Day")]] as [Choice, string, boolean?][]).map(([key, title, not]) =>
          setting(title, "", <Switch title={title} on={chosen(db, key) !== !!not} onChange={(on) => app.edit((d) => choose(d, key, on !== !!not))} />))}
      </section>
      <h3>{tr("Smart lists")}</h3>
      <section class="box" aria-label={tr("Smart lists")}>
        {(["important", "planned", "completed", "all", ...(db.shared.size ? ["assigned"] : [])] as View[]).map((v) =>
          setting(viewName(v, db), "", <Switch title={viewName(v, db)} on={!hides(db, v)} onChange={(on) => app.edit((d) => hide(d, v, !on))} />))}
        {setting(tr("Hide empty smart lists"), "", <Switch title={tr("Hide empty smart lists")} on={chosen(db, "hide_empty")} onChange={(on) => app.edit((d) => choose(d, "hide_empty", on))} />)}
      </section>
      <section class="box">
        {setting(tr("Language"), "", several(tr("Language"), [tr("System"), ...LANGUAGES.map((l) => l[1])], LANGUAGES.findIndex((l) => l[0] === lang) + 1, (i) => set("lang", i ? LANGUAGES[i - 1][0] : null)))}
        {setting(tr("Appearance"), "", several(tr("Appearance"), [tr("System"), tr("Light"), tr("Dark")], typeof mode === "number" ? mode : 0, (i) => set("mode", i || null)))}
        {has && setting(tr("Reminders"), tr("They appear while Asterleo is open in this browser."), <Switch title={tr("Reminders")} on={!!db.settings.reminders && Notification.permission === "granted"} onChange={(on) => void app.allowReminders(on)} />)}
        {has && db.shared.size > 0 && setting(tr("Shared list activity"), tr("When others add or complete a task or assign one to you"), <Switch title={tr("Shared list activity")} on={app.tellsActivity} onChange={(on) => void app.allowActivity(on)} />)}
        {state.install && setting(tr("Install the app"), tr("Asterleo opens in its own window and works without a connection."), <Button kind="main" onClick={state.install}>{tr("Install")}</Button>)}
      </section>
      <div class="links">
        {terms === true && <><a href={`${db.server}/privacy`} target="_blank" rel="noreferrer">{tr("Privacy policy")}</a><a href={`${db.server}/terms`} target="_blank" rel="noreferrer">{tr("Terms of service")}</a></>}
        <a href="https://github.com/lnikitin/runleo" target="_blank" rel="noreferrer">{tr("Source code")}</a>
      </div>
      <Buttons><Button onClick={() => app.leave("everywhere")}>{tr("Sign out on all devices")}</Button><Button kind="danger" onClick={() => app.leave("delete")}>{tr("Delete account")}</Button></Buttons>
      <p class="small">Asterleo {VERSION}</p>
    </Dialog>
  );
}
