import { type ButtonHTMLAttributes, type ComponentChildren, createContext } from "preact";
import { useContext, useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import type { App, Item } from "../app.ts";
import { ICONS } from "../icons.ts";
import type { Person } from "../core/queries.ts";
import { PEOPLE } from "../themes.ts";
import { called, tr } from "../words.ts";

export const AppContext = createContext<App>(null!);
export const useApp = (): App => useContext(AppContext);

export type IconName = keyof typeof ICONS;
/** `title` is for an icon that says something by itself. */
export function Icon({ name, size = 20, title }: { name: IconName; size?: number; title?: string }) {
  return <svg class="icon" viewBox={name === "done" ? "0 0 12 12" : "0 0 20 20"} width={size} height={size} role={title ? "img" : undefined} aria-hidden={title ? undefined : true}>{title && <title>{title}</title>}<path d={ICONS[name]} /></svg>;
}

type ButtonProps = ButtonHTMLAttributes<HTMLButtonElement> & { "data-first"?: boolean };

/** A button that shows only an icon. `title` says what it does. */
export function IconButton({ icon, title, size, ...rest }: ButtonProps & { icon: IconName; title: string; size?: number }) {
  return <button type="button" class="icon-button" aria-label={title} title={title} {...rest}><Icon name={icon} size={size} /></button>;
}

export function Button({ kind = "", icon, children, ...rest }: ButtonProps & { kind?: "" | "main" | "danger" | "link"; icon?: IconName }) {
  return <button type="button" class={`button ${kind}`} {...rest}>{icon && <Icon name={icon} size={18} />}{children}</button>;
}

export const Buttons = ({ children }: { children: ComponentChildren }) => <div class="buttons">{children}</div>;

export function QR({ dark }: { dark: boolean[][] }) {
  const size = dark.length + 6, path = dark.flatMap((row, y) => row.map((on, x) => (on ? `M${x} ${y}h1v1h-1z` : ""))).join("");
  return <svg viewBox={`-3 -3 ${size} ${size}`} width="150" height="150" shape-rendering="crispEdges" role="img" aria-label="QR"><rect x="-3" y="-3" width={size} height={size} fill="white" /><path d={path} fill="black" /></svg>;
}

/** The circle in front of a task or a step */
export function Check({ done, onChange }: { done: boolean; onChange: () => void }) {
  return (
    <button type="button" class={done ? "check done" : "check"} role="checkbox" aria-checked={done} aria-label={done ? tr("Mark as not completed") : tr("Mark as completed")}
      onClick={(e) => (e.stopPropagation(), onChange())}><Icon name="done" size={12} /></button>
  );
}

/** The kind of a file, from its name */
export function FileBadge({ name }: { name: string }) {
  const kind = /\.([\p{L}\d]{1,4})$/u.exec(name)?.[1] ?? "";
  return <span class="badge" aria-hidden="true">{kind ? kind.toUpperCase() : <Icon name="document" size={18} />}</span>;
}

/** A member of a shared list. `title` says what they have to do with the task. */
export function Face({ person, title, small = false }: { person: Person; title?: string; small?: boolean }) {
  return <span class={small ? "face small" : "face"} style={{ backgroundColor: PEOPLE[person.tone] }} title={title} role={title ? "img" : undefined} aria-label={title} aria-hidden={title ? undefined : true}>{[...called(person.name)][0]!.toUpperCase()}</span>;
}

export function Star({ on, onChange }: { on: boolean; onChange: () => void }) {
  const title = on ? tr("Remove importance") : tr("Mark as important");
  return <button type="button" class={on ? "star on" : "star"} aria-pressed={on} aria-label={title} title={title} onClick={(e) => (e.stopPropagation(), onChange())}><Icon name={on ? "star-on" : "star"} /></button>;
}

export function Switch({ on, title, onChange }: { on: boolean; title: string; onChange: (on: boolean) => void }) {
  return <button type="button" class={on ? "switch on" : "switch"} role="switch" aria-checked={on} aria-label={title} onClick={() => onChange(!on)}><i /></button>;
}

/** A panel above everything. The browser keeps the keyboard in it. `stays`: the user has to decide. */
export function Dialog({ title, wide = 440, stays = false, onClose, children }: { title: string; wide?: number; stays?: boolean; onClose?: () => void; children: ComponentChildren }) {
  const dialog = useRef<HTMLDialogElement>(null), app = useApp(), close = onClose ?? (() => app.close());
  useLayoutEffect(() => {
    const d = dialog.current!, back = document.activeElement as HTMLElement | null;
    d.showModal();
    d.querySelector<HTMLElement>("[data-first]")?.focus();
    return () => {
      d.close();
      if (back?.isConnected) back.focus();
    };
  }, []);
  return (
    <dialog ref={dialog} class="panel" aria-label={title} style={{ maxWidth: `${wide}px` }} onCancel={(e) => (e.preventDefault(), stays || close())}
      onPointerDown={(e) => e.target === dialog.current && !stays && close()}>
      <div class="inside">
        <header><h2>{title}</h2>{!stays && <IconButton icon="close" size={16} title={tr("Close")} onClick={close} />}</header>
        <div class="content">{children}</div>
      </div>
    </dialog>
  );
}

export const Problem = () => { const { problem } = useApp().state; return problem ? <p class="problem" role="alert">{problem}</p> : null; };

export function Menu() {
  const app = useApp(), menu = app.state.menu!, box = useRef<HTMLDivElement>(null), [items, open] = useState(menu.items);
  useEffect(() => open(menu.items), [menu]);
  useLayoutEffect(() => {
    // It stays inside the window.
    const b = box.current!, height = b.offsetHeight, width = b.offsetWidth;
    b.style.left = `${Math.max(8, Math.min(menu.right ? menu.x - width : menu.x, innerWidth - width - 8))}px`;
    b.style.top = `${Math.max(8, Math.min(menu.y, innerHeight - height - 8))}px`;
    b.querySelector<HTMLElement>("button:not(:disabled)")?.focus();
  }, [items]);
  useEffect(() => {
    const back = document.activeElement as HTMLElement | null;
    return () => { if (document.activeElement === document.body && back?.isConnected) back.focus(); };
  }, []);
  const close = (): void => app.update({ menu: null });
  const keys = (e: KeyboardEvent): void => {
    const all = [...box.current!.querySelectorAll<HTMLElement>("button:not(:disabled)")], at = all.indexOf(document.activeElement as HTMLElement);
    const to = { ArrowDown: at + 1, ArrowUp: at - 1, Home: 0, End: -1 }[e.key];
    if (e.key === "Escape" || e.key === "Tab") close();
    else if (to !== undefined) all.at(to % all.length)?.focus();
    else return;
    e.preventDefault();
    e.stopPropagation();
  };
  const choose = (x: Item): void => {
    if (x.items) return open(x.items);
    close();
    x.act?.();
  };
  return (
    <div class="veil" onPointerDown={(e) => e.target === e.currentTarget && close()} onContextMenu={(e) => e.preventDefault()}>
      <div class="menu" role="menu" ref={box} onKeyDown={keys}>
        {items.map((x) => (x.line ? <hr /> : (
          <button type="button" role={x.checked === undefined ? "menuitem" : "menuitemradio"} aria-checked={x.checked} disabled={x.disabled} class={x.danger ? "danger" : ""} onClick={() => choose(x)}>
            <span class="mark">{x.checked ? <Icon name="check" size={16} /> : x.icon ? <Icon name={x.icon as IconName} size={18} /> : null}</span>{x.title}{x.items && <Icon name="chevron-right" size={14} />}
          </button>
        )))}
      </div>
    </div>
  );
}

/** A text that is saved while the user is writing. What another device changes in the meantime appears here as well. */
export function LiveText({ id, text, title, prompt, lines = false, className = "", onSave, onEnter }: {
  id: string; text: string; title: string; prompt?: string; lines?: boolean; className?: string; onSave: (text: string, from: string) => void; onEnter?: () => void;
}) {
  const box = useRef<HTMLTextAreaElement>(null), state = useRef({ id, from: text, typed: false, timer: 0, save: onSave });
  const fit = (): void => {
    const b = box.current!;
    b.style.height = "auto";
    b.style.height = `${b.scrollHeight}px`;
  };
  const commit = (): void => {
    const s = state.current, now = box.current?.value ?? "";
    clearTimeout(s.timer);
    if (!s.typed) return;
    s.typed = false;
    if (now !== s.from) s.save(now, s.from);
  };
  useLayoutEffect(() => {
    const s = state.current, b = box.current!;
    if (s.id !== id) commit(); // another task takes the place of this one
    if (s.id !== id || !s.typed) {
      if (b.value !== text) {
        // The rest of the text may have changed around the cursor.
        const [at, before] = [b.selectionStart, b.value];
        b.value = text;
        if (document.activeElement === b) {
          const same = before.slice(0, at), place = text.startsWith(same) ? at : Math.max(0, text.length - (before.length - at));
          b.setSelectionRange(place, place);
        }
      }
      [s.id, s.from] = [id, text];
    }
    s.save = onSave;
    fit();
  });
  useEffect(() => {
    const later = (): void => { if (document.visibilityState === "hidden") commit(); };
    document.addEventListener("visibilitychange", later);
    return () => {
      document.removeEventListener("visibilitychange", later);
      commit();
    };
  }, []);
  return (
    <textarea ref={box} rows={1} class={`live ${className}`} aria-label={title} placeholder={prompt} spellcheck={lines} enterkeyhint={lines ? undefined : "done"}
      onInput={() => {
        const s = state.current;
        s.typed = true;
        clearTimeout(s.timer);
        s.timer = setTimeout(commit, 600) as unknown as number;
        fit();
      }}
      onBlur={commit}
      onKeyDown={(e) => {
        if (e.key !== "Enter" || lines || e.isComposing) return;
        e.preventDefault();
        commit();
        onEnter ? onEnter() : box.current!.blur();
      }} />
  );
}

/** Moves things with the mouse, or with a finger after a moment of holding. The place is found by the elements with
 * data-place; elements with data-list take a task. */
export function useDrag(onMove: (from: number, to: number) => void, onList?: (from: number, list: string) => void) {
  const [state, set] = useState<{ from: number; to: number; list: string } | null>(null), now = useRef(state);
  const change = (next: typeof state): void => {
    now.current = next;
    set(next);
  };
  const start = (e: PointerEvent, from: number): void => {
    if (e.button || (e.target as HTMLElement).closest("button, textarea, input, a")) return;
    const row = e.currentTarget as HTMLElement, all = row.closest("[data-places]")!, [x, y] = [e.clientX, e.clientY], touch = e.pointerType === "touch";
    let moving = false;
    const begin = (): void => {
      moving = true;
      document.body.classList.add("moving");
      change({ from, to: from, list: "" });
    };
    const timer = touch ? setTimeout(begin, 380) : 0;
    const move = (m: PointerEvent): void => {
      const far = Math.hypot(m.clientX - x, m.clientY - y);
      if (!moving) {
        if (touch ? far > 10 : far > 6) touch ? end() : begin();
        return;
      }
      const list = onList ? document.elementFromPoint(m.clientX, m.clientY)?.closest<HTMLElement>("[data-list]")?.dataset.list ?? "" : "";
      const places = [...all.querySelectorAll<HTMLElement>("[data-place]")].map((p) => ({ n: Number(p.dataset.place), box: p.getBoundingClientRect() }));
      const over = places.filter((p) => p.box.top + p.box.height / 2 < m.clientY).length, own = places.findIndex((p) => p.n === from);
      const to = places[Math.max(0, Math.min(places.length - 1, over > own ? over - 1 : over))]?.n ?? from;
      if (to !== now.current?.to || list !== now.current.list) change({ from, to, list });
    };
    const hold = (t: TouchEvent): void => { if (moving) t.preventDefault(); };
    const end = (up?: Event): void => {
      clearTimeout(timer);
      removeEventListener("pointermove", move);
      removeEventListener("pointerup", end);
      removeEventListener("pointercancel", cancel);
      row.removeEventListener("touchmove", hold);
      if (!moving) return;
      document.body.classList.remove("moving");
      // The click that follows does not open the task.
      addEventListener("click", (c) => c.stopPropagation(), { capture: true, once: true });
      setTimeout(() => dispatchEvent(new Event("click")), 0);
      const s = now.current;
      change(null);
      if (up && s?.list) onList!(from, s.list);
      else if (up && s && s.to !== from) onMove(from, s.to);
    };
    const cancel = (): void => end();
    addEventListener("pointermove", move);
    addEventListener("pointerup", end);
    addEventListener("pointercancel", cancel);
    row.addEventListener("touchmove", hold, { passive: false });
  };
  const mark = (n: number): string => (!state || state.list ? "" : n === state.to && n !== state.from ? (state.to > state.from ? " below" : " above") : "") + (state?.from === n ? " dragged" : "");
  return { start, mark, list: state?.list ?? "" };
}
