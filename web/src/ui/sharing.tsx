import { useEffect, useState } from "preact/hooks";
import type { Task } from "../core/entities.ts";
import { linkText } from "../core/links.ts";
import { qrLink } from "../qr.ts";
import * as words from "../words.ts";
import { called, listName, tr } from "../words.ts";
import { Button, Buttons, Dialog, Face, FileBadge, Icon, IconButton, Problem, QR, Switch, useApp } from "./parts.tsx";


function NameField({ name, set }: { name: string; set: (name: string) => void }) {
  return (
    <label class="own-name">{tr("Your name")}
      <input class="field" data-first value={name} maxLength={60} autocomplete="name" onInput={(e) => set(e.currentTarget.value)} />
      <small>{tr("Only the members see it. For the server it is encrypted, like the whole list.")}</small>
    </label>
  );
}

/** Shares a list, or shows who has it and how to invite others */
export function Share() {
  const app = useApp(), { db, state } = app, { list, members, link } = state.sharing!, { busy } = state, [name, setName] = useState(app.ownName), [copied, setCopied] = useState(false), title = listName(db.list(list)), here = db.people(list).map((p) => p.id).join();
  useEffect(() => { if (members && members.people.map((p) => p.id).sort().join() !== here.split(",").sort().join()) app.refreshShare(list); }, [here]); // somebody has joined at this moment
  const gone = !db.list(list);
  useEffect(() => { if (gone) app.close(); }, [gone]);
  if (gone) return null;
  if (!db.sharedList(list)) {
    return (
      <Dialog title={tr("Share list")} wide={480}>
        <form onSubmit={(e) => (e.preventDefault(), name.trim() && app.share(list, name.trim()))}>
          <p>{tr("Everybody who has the link can see this list, even without an account. Whoever signs in and joins can also change it.")}</p>
          <p class="small">{tr("Tasks, steps, notes and due dates are shared. My Day, stars, reminders and the theme stay your own.")}</p>
          <NameField name={name} set={setName} />
          <Problem />
          <Buttons><Button onClick={() => app.close()}>{tr("Cancel")}</Button><Button kind="main" type="submit" disabled={busy || !name.trim()}>{busy ? tr("Connecting…") : tr("Create link")}</Button></Buttons>
        </form>
      </Dialog>
    );
  }
  const owner = db.owns(list), me = db.member(list), people = members?.people ?? db.people(list).map((p) => ({ ...p, isOwner: false, isMe: p.id === me })), code = link ? qrLink(link) : null;
  const known = new Map(db.people(list).map((p) => [p.id, p]));
  return (
    <Dialog title={title} wide={480}>
      <Problem />
      {link && (
        <div class="code">
          {code && <QR dark={code} />}
          <div>
            <input class="field" readOnly value={link} aria-label={tr("Link to the list")} onFocus={(e) => e.currentTarget.select()} />
            <Button kind="main" icon={copied ? "check" : "copy"} onClick={() => void navigator.clipboard.writeText(link).then(() => setCopied(true))}>{copied ? tr("Copied") : tr("Copy link")}</Button>
            {"share" in navigator && <Button icon="share" onClick={() => void navigator.share({ title, url: link }).catch(() => {})}>{tr("Send link")}</Button>}
          </div>
        </div>
      )}
      {owner && members && (
        <section class="box">
          <div class="setting"><div><span>{tr("The link works")}</span><small>{tr("Switch it off when everybody has joined. The members stay.")}</small></div>
            <Switch title={tr("The link works")} on={members.open} onChange={(on) => app.setOpen(list, on)} /></div>
        </section>
      )}
      <section>
        <h3>{tr("Members")}</h3>
        <ul class="people">
          {people.map((p) => {
            const shown = called(known.get(p.id)?.name ?? p.name);
            return (
              <li key={p.id}><Face person={{ id: p.id, name: shown, tone: known.get(p.id)?.tone ?? 0 }} />
                <span class="name">{shown}{(p.isOwner || p.isMe) && <small>{p.isMe && p.isOwner ? `${tr("You")}, ${words.inPhrase(tr("Owner"))}` : p.isMe ? tr("You") : tr("Owner")}</small>}</span>
                {p.isMe ? <IconButton icon="edit" title={tr("Your name")} onClick={() => app.renameMe(list)} /> : owner && members && <IconButton icon="close" size={16} title={`${tr("Remove from list")}: ${shown}`} onClick={() => app.removeMember(list, p.id, shown)} />}
              </li>
            );
          })}
        </ul>
        {busy && !members && <span class="spinner" role="status" aria-label={tr("Connecting…")} />}
      </section>
      <Buttons>
        {owner ? <><Button disabled={busy} onClick={() => app.newLink(list)}>{tr("New link")}</Button><Button kind="danger" disabled={busy} onClick={() => app.stopSharing(list)}>{tr("Stop sharing")}</Button></>
          : <Button kind="danger" disabled={busy} onClick={() => app.leaveList(list)}>{tr("Leave list")}</Button>}
      </Buttons>
    </Dialog>
  );
}

/** The user is signed in and has opened a link. */
export function Join() {
  const app = useApp(), { busy, visiting } = app.state, { look, problem } = visiting!, [name, setName] = useState(app.ownName);
  return (
    <Dialog title={look ? tr("Join the list?") : tr("Shared list")} wide={440} onClose={() => app.endVisit()}>
      {look && (
        <form onSubmit={(e) => (e.preventDefault(), name.trim() && void app.join(name.trim()))}>
          <div class="row still"><span><strong>{look.name}</strong><small>{[words.taskCount(look.tasks.filter((t) => !t.isDone).length), look.people.map(called).join(", ")].join(" · ")}</small></span><Icon name="people" /></div>
          <p>{tr("The list appears on all your devices, and you can change it together with the others.")}</p>
          <NameField name={name} set={setName} />
          <Problem />
          <Buttons><Button disabled={busy} onClick={() => app.endVisit()}>{tr("Not now")}</Button><Button kind="main" type="submit" disabled={busy || !name.trim()}>{busy ? tr("Connecting…") : tr("Join")}</Button></Buttons>
        </form>
      )}
      {!look && (problem ? <p class="problem" role="alert">{problem}</p> : <span class="spinner" role="status" aria-label={tr("Connecting…")} />)}
      {!look && problem && <Buttons><Button onClick={() => app.endVisit()}>{tr("Close")}</Button><Button kind="main" onClick={() => app.lookAgain()}>{tr("Try again")}</Button></Buttons>}
    </Dialog>
  );
}

/** What somebody sees who has a link and no account here: the list as it is at this moment, and nothing can be changed. */
export function Visitor() {
  const app = useApp(), { visiting, today } = app.state, { link, look, problem } = visiting!, [open, setOpen] = useState("");
  const row = (t: Task) => {
    const steps = look!.steps.filter((s) => s.task === t.id), more = steps.length > 0 || !!t.note || t.files.length > 0, about: preact.ComponentChildren[] = [];
    if (t.due !== null) about.push(<span class={!t.isDone && t.due < today ? "late" : ""}>{words.dayName(t.due, today)}</span>);
    if (t.rule) about.push(<><Icon name="repeat" size={13} />{words.rule(t.rule)}</>);
    if (steps.length) about.push(tr("{0} of {1}", steps.filter((s) => s.isDone).length, steps.length));
    if (t.files.length) about.push(<Icon name="attach" size={14} title={tr("Files")} />);
    if (t.note) about.push(<Icon name="note" size={14} title={tr("Note")} />);
    const title = <><span class={t.isDone ? "title is-done" : "title"}>{t.title}</span>{about.length > 0 && <span class="about">{about.map((x, i) => <span key={i}>{x}</span>)}</span>}</>;
    return (
      <li key={t.id} class="task still">
        <span class={t.isDone ? "check done" : "check"} role="img" aria-label={t.isDone ? tr("Completed") : ""}><Icon name="done" size={12} /></span>
        {more ? <button type="button" class="open" aria-expanded={open === t.id} onClick={() => setOpen(open === t.id ? "" : t.id)}>{title}</button> : <span class="open">{title}</span>}
        {more && <Icon name={open === t.id ? "chevron" : "chevron-right"} size={14} />}
        {open === t.id && <div class="inner">{steps.length > 0 && <ul>{steps.map((s) => <li key={s.id} class={s.isDone ? "title is-done" : ""}>{s.title}</li>)}</ul>}{t.files.length > 0 && <><ul class="files">{t.files.map((f) => <li key={f.id} class="file"><FileBadge name={f.name} /><span><span class="name">{f.name}</span><small>{words.size(f.size)}</small></span></li>)}</ul><small>{tr("To open the files, join the list.")}</small></>}{t.note && <p>{t.note}</p>}</div>}
      </li>
    );
  };
  const tasks = look?.tasks ?? [], done = tasks.filter((t) => t.isDone);
  return (
    <main class="tasks visitor">
      {look && <header><div class="titles"><h1>{look.name}</h1><p>{tr("Shared list")} · {look.people.map(called).join(", ")}</p></div></header>}
      <div class="scroll">
        {!look && <div class="empty"><h2>{tr("Shared list")}</h2>{problem ? <><p role="alert">{problem}</p>{link && <Button onClick={() => app.lookAgain()}>{tr("Try again")}</Button>}</> : <span class="spinner" role="status" aria-label={tr("Connecting…")} />}</div>}
        {look && !tasks.length && <div class="empty"><h2>{tr("The list is empty")}</h2></div>}
        <ul>{tasks.filter((t) => !t.isDone).map(row)}{done.length > 0 && <li class="section" key="done"><h2>{tr("Completed")} {done.length}</h2></li>}{done.map(row)}</ul>
      </div>
      <footer class="invite">
        {look && <p>{tr("You can look, but not change anything. Sign in and join to add tasks and tick them off.")}</p>}
        <Buttons>
          {link && look && <a class="button" href={linkText(link, "")}><Icon name="open" size={18} />{tr("Open in the app")}</a>}
          <Button kind="main" onClick={() => app.update({ visiting: { ...visiting!, signIn: true } })}>{look ? tr("Sign in and join") : tr("Sign in")}</Button>
        </Buttons>
      </footer>
    </main>
  );
}
