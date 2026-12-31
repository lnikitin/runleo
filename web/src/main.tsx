import { render } from "preact";
import { useEffect, useState } from "preact/hooks";
import { App } from "./app.ts";
import { photo } from "./browser.ts";
import { isInMyDay, setImportant, setMyDay } from "./core/choices.ts";
import { large, photoKey, themeOf } from "./themes.ts";
import { AppContext, Menu } from "./ui/parts.tsx";
import { Code, EnterCode, FirstSync, Panels } from "./ui/panels.tsx";
import { Details } from "./ui/details.tsx";
import { Sidebar, builtIn } from "./ui/sidebar.tsx";
import { Join, Visitor } from "./ui/sharing.tsx";
import { SignIn } from "./ui/signin.tsx";
import { Tasks } from "./ui/tasks.tsx";
import { setLanguage, tr } from "./words.ts";

function Root({ app }: { app: App }) {
  const [, draw] = useState(0), [under, setUnder] = useState("");
  app.draw = () => draw((n) => n + 1);
  const { db, state, stage } = app, view = state.view, theme = stage === "sign-in" ? { picture: true, id: "philippines", tint: "#b4452f", light: undefined } : themeOf(view, db);
  const photoId = stage === "sign-in" ? null : db.settings[photoKey(view)], [own, setOwn] = useState<string | null>(null);
  useEffect(() => { photoId ? void photo(photoKey(view)).then(setOwn) : setOwn(null); }, [photoId, view]);
  const image = state.search ? "" : photoId && own ? own : theme.picture ? large(theme.id) : "", light = !image && !state.search && !!theme.light;
  const back = { "--back": state.search ? "#0f766e" : (theme.light ?? theme.tint), "--tint": state.search ? "#0f766e" : theme.tint, backgroundImage: image ? `url("${image}")` : "none" };
  const task = state.task ? db.task(state.task) : null;
  return (
    <AppContext.Provider value={app}>
      <div class={`app${image ? " pictured" : ""}${light ? " light" : ""}${stage === "ready" || stage === "save-code" ? "" : " single"}${state.lists ? " at-lists" : ""}${task ? " with-task" : ""}`} style={back}>
        {stage === "sign-in" && (state.visiting && !state.visiting.signIn ? <Visitor /> : <SignIn />)}
        {(stage === "first-sync" || stage === "enter-code") && <FirstSync />}
        {(stage === "ready" || stage === "save-code") && <><Sidebar under={under} /><Tasks onDrag={setUnder} />{task && <Details key="details" task={task} />}</>}
      </div>
      {stage === "save-code" && !state.panel && <Code first />}
      {stage === "ready" && !state.panel && state.visiting && <Join />}
      {stage === "enter-code" && !state.panel && <EnterCode first />}
      <Panels />
      {state.menu && <Menu />}
      {state.undo && <div class="undo" role="status">{state.undo.length > 1 ? tr("Tasks deleted: {0}", state.undo.length) : tr("Task deleted")}<button type="button" class="button" onClick={() => app.undoDelete()}>{tr("Undo")}</button></div>}
      {state.notice && <div class="undo" role="alert">{state.notice}<button type="button" class="button" onClick={() => app.say("")}>{tr("Close")}</button></div>}
    </AppContext.Provider>
  );
}

/** Keys that work everywhere. Browsers keep Ctrl+N and the like for themselves, so these are single letters. */
function keys(app: App, e: KeyboardEvent): void {
  const { state, db } = app, typing = (e.target as HTMLElement).closest("input, textarea, dialog, [contenteditable]"), task = state.task ? db.task(state.task) : null;
  if (e.isComposing || app.stage !== "ready" || state.panel || state.menu) return;
  const act = (body: () => void): void => {
    e.preventDefault();
    body();
  };
  if ((e.ctrlKey || e.metaKey) && !e.altKey) {
    if (e.key === "Enter" && task) act(() => app.edit((d) => d.setDone(task.id, !task.isDone)));
    if (e.code === "KeyF" && !typing) act(() => document.getElementById("search")?.focus());
    return;
  }
  if (typing || e.altKey) return;
  const number = Number(e.key), views = builtIn(app.db, state.today);
  if (e.code === "KeyN") act(() => document.getElementById("new-task")?.focus());
  else if (e.key === "/") act(() => document.getElementById("search")?.focus());
  else if (e.code === "KeyL") act(() => app.newList());
  else if (number >= 1 && number <= views.length) act(() => app.show(views[number - 1]![0]));
  else if (e.code === "KeyT" && task) act(() => app.edit((d) => setMyDay(d, task.id, !isInMyDay(app.db, task, state.today))));
  else if (e.code === "KeyI" && task) act(() => app.edit((d) => setImportant(d, task.id, !task.isImportant)));
  else if (e.key === "Escape" && (state.selected.length || state.selecting)) act(() => app.select([], false));
  else if (e.key === "Escape" && task) act(() => app.openTask(""));
}

/** The program is kept in the browser: it opens without a connection, and another version replaces it only as a whole. */
async function worker(app: App): Promise<void> {
  if (!("serviceWorker" in navigator)) return;
  const policy = (globalThis as any).trustedTypes?.createPolicy("asterleo", { createScriptURL: (x: string) => { if (x !== "sw.js") throw new TypeError(x); return x; } });
  const page = await navigator.serviceWorker.register(policy?.createScriptURL("sw.js") ?? "sw.js", { updateViaCache: "none" });
  const offer = (): void => {
    const next = page.waiting;
    if (!next || !navigator.serviceWorker.controller) return;
    app.update({ update: () => {
      navigator.serviceWorker.addEventListener("controllerchange", () => location.reload(), { once: true });
      void app.store.save().then(() => next.postMessage("take over"));
    } });
  };
  offer();
  page.addEventListener("updatefound", () => page.installing?.addEventListener("statechange", offer));
  setInterval(() => void page.update().catch(() => {}), 6 * 3_600_000);
  navigator.serviceWorker.addEventListener("message", (m) => {
    const { open, done, list } = (m.data ?? {}) as { open?: string; done?: string; list?: string };
    if (done) app.edit((d) => d.setDone(done, true));
    else if (list) app.show(`list:${list}`, open);
    else if (open) app.show(app.state.view, open);
  });
}

async function main(): Promise<void> {
  const root = document.getElementById("root")!;
  setLanguage(null);
  if (!isSecureContext) {
    root.textContent = tr("A browser encrypts only on pages with HTTPS. Open this page with https:// or use an app.");
    return;
  }
  if (!navigator.locks || !globalThis.BroadcastChannel || !Map.groupBy || !crypto.subtle) {
    root.textContent = tr("This browser is too old for Asterleo. Please update it.");
    return;
  }
  const app = await App.start();
  addEventListener("keydown", (e: KeyboardEvent) => keys(app, e));
  // Without this the browser would open a file that is dropped here in the place of the program.
  addEventListener("dragover", (e: DragEvent) => {
    if (!e.defaultPrevented && e.dataTransfer) e.dataTransfer.dropEffect = "none";
    e.preventDefault();
  });
  addEventListener("drop", (e) => e.preventDefault());
  addEventListener("beforeinstallprompt", (e) => {
    e.preventDefault();
    app.update({ install: () => void (e as unknown as { prompt(): Promise<unknown> }).prompt().then(() => app.update({ install: null })) });
  });
  render(<Root app={app} />, root);
  void worker(app).catch(() => {});
}

void main();
