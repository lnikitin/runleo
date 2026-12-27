import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { type NoteLine, type Span, editedNote, noteOfPage, readNote, safeAddress } from "../core/marks.ts";
import { tr } from "../words.ts";
import { type IconName, IconButton, useApp } from "./parts.tsx";

const TAGS: Record<string, string> = { b: "b", i: "i", u: "u" }, KEYS: Record<string, string> = { KeyB: "bold", KeyI: "italic", KeyU: "underline" };

function textNode(s: Span): Node {
  // Without this the browser would join the spaces.
  let node: Node = document.createTextNode(s.text.replace(/^ | (?= |$)/g, "\u00a0"));
  const wrap = (name: string): HTMLElement => {
    const e = document.createElement(name);
    e.append(node);
    node = e;
    return e;
  };
  for (const sign of s.style) wrap(TAGS[sign]);
  if (s.link) Object.assign(wrap("a"), { href: s.link, title: s.link, className: s.link === s.text || s.link === `https://${s.text}` && s.text.startsWith("www.") ? "bare" : "" });
  return node;
}

/** The elements that show these lines */
function elements(lines: NoteLine[]): Node[] {
  const out: Node[] = [], lists: { level: number; kind: string; element: HTMLElement }[] = [];
  for (const l of lines) {
    const list = l.kind === "bullet" || l.kind === "number", element = document.createElement(list ? "li" : l.kind === "text" ? "div" : l.kind);
    element.append(...(l.spans.length ? l.spans.map(textNode) : [document.createElement("br")]));
    if (!list) {
      lists.length = 0;
      out.push(element);
      continue;
    }
    while (lists.length && lists.at(-1)!.level > l.level) lists.pop();
    let last = lists.at(-1);
    if (last && last.level === l.level && last.kind !== l.kind) last = (lists.pop(), lists.at(-1));
    if (!last || last.level < l.level || last.kind !== l.kind) {
      const box = document.createElement(l.kind === "number" ? "ol" : "ul"), parent = last?.element.lastElementChild;
      if (l.kind === "number") (box as HTMLOListElement).start = l.number;
      parent && last!.level < l.level ? parent.append(box) : out.push(box);
      lists.push((last = { level: parent ? l.level : 0, kind: l.kind, element: box }));
    }
    last.element.append(element);
  }
  return out;
}

/** What the field has. An address is a link only as long as it is an address, also after it has been changed. */
function linesOf(box: HTMLElement): NoteLine[] {
  const page = box.cloneNode(true) as HTMLElement;
  for (const a of page.querySelectorAll("a.bare")) a.replaceWith(...a.childNodes);
  page.normalize();
  return noteOfPage(page.innerHTML);
}

/** The note of a task with its formatting. What is typed is saved after a pause and when the user leaves. */
export function NoteField({ id, text, onSave }: { id: string; text: string; onSave: (text: string, from: string) => void }) {
  const app = useApp(), box = useRef<HTMLDivElement>(null), [active, setActive] = useState(false), [on, setOn] = useState("");
  const state = useRef({ id, from: text, typed: false, timer: 0, save: onSave, shown: null as string | null, /** A menu or a dialog of this field is open. */ busy: false });
  const commit = (): void => {
    const s = state.current;
    clearTimeout(s.timer);
    if (!s.typed || !box.current) return;
    s.typed = false;
    const now = editedNote(s.from, linesOf(box.current));
    s.shown = now;
    if (now !== s.from) s.save(now, s.from);
  };
  useLayoutEffect(() => {
    const s = state.current, b = box.current!;
    if (s.id !== id) commit(); // another task takes the place of this one
    if (s.id !== id || !s.typed) {
      if (s.id !== id || s.shown !== text) {
        // Another device has changed the note: the cursor stays where it is, counted from the end that has not changed.
        const selection = getSelection(), inside = s.id === id && selection?.anchorNode && b.contains(selection.anchorNode), before = document.createRange();
        if (inside) (before.setStart(b, 0), before.setEnd(selection.anchorNode!, selection.anchorOffset));
        const old = b.textContent!, start = inside ? before.toString() : "";
        b.replaceChildren(...(text ? elements(readNote(text)) : []));
        let left = !inside ? -1 : b.textContent!.startsWith(start) ? start.length : Math.max(0, b.textContent!.length - (old.length - start.length));
        s.shown = text;
        for (const walker = document.createTreeWalker(b, NodeFilter.SHOW_TEXT); left >= 0 && walker.nextNode();) {
          const node = walker.currentNode as Text;
          if (left <= node.length) selection!.collapse(node, left);
          left -= node.length;
        }
      }
      [s.id, s.from] = [id, text];
    }
    s.save = onSave;
  });
  useEffect(() => {
    const leave = (): void => commit();
    addEventListener("pagehide", leave);
    return () => (removeEventListener("pagehide", leave), commit());
  }, []);

  const typed = (): void => {
    const s = state.current;
    s.typed = true;
    clearTimeout(s.timer);
    s.timer = window.setTimeout(commit, 1500);
  };
  const look = (): void => {
    const is = (what: string): boolean => document.queryCommandState(what), block = document.queryCommandValue("formatBlock").toLowerCase();
    setOn([is("bold") && "bold", is("italic") && "italic", is("underline") && "underline", is("insertUnorderedList") && "bullets", is("insertOrderedList") && "numbers", (block === "h1" || block === "h2") && "style"].filter(Boolean).join(" "));
  };
  const run = (command: string, value?: string): void => {
    box.current!.focus();
    document.execCommand("defaultParagraphSeparator", false, "div");
    document.execCommand(command, false, value);
    typed();
    look();
  };
  const block = (name: string): void => {
    // A heading is no item of a list.
    for (const list of ["insertUnorderedList", "insertOrderedList"]) if (document.queryCommandState(list)) run(list);
    run("formatBlock", `<${name}>`);
  };
  const link = (): void => {
    const selection = getSelection()!, range = selection.rangeCount && box.current!.contains(selection.anchorNode) ? selection.getRangeAt(0).cloneRange() : null;
    const old = (selection.anchorNode instanceof Element ? selection.anchorNode : selection.anchorNode?.parentElement)?.closest<HTMLAnchorElement>("a");
    state.current.busy = true;
    app.name(tr("Address of the link"), old?.getAttribute("href") ?? "https://", (given) => {
      const address = safeAddress(/^[a-z]+:/i.test(given.trim()) ? given : `https://${given.trim()}`);
      // The dialog goes first.
      setTimeout(() => {
        box.current!.focus();
        if (!address) return;
        const s = getSelection()!;
        if (range) (s.removeAllRanges(), s.addRange(range));
        if (old) s.selectAllChildren(old);
        if (s.isCollapsed) document.execCommand("insertText", false, address);
        if (!old && s.isCollapsed) for (let i = 0; i < address.length; i++) s.modify("extend", "backward", "character");
        run("createLink", address);
        s.collapseToEnd();
      });
    }, 2000);
  };
  /** “- ” and “1. ” at the beginning of a line make a list. */
  const list = (): void => {
    const s = getSelection()!, node = s.anchorNode;
    if (!s.isCollapsed || node?.nodeType !== Node.TEXT_NODE || document.queryCommandState("insertUnorderedList") || document.queryCommandState("insertOrderedList")) return;
    const parent = node.parentElement!, before = node.textContent!.slice(0, s.anchorOffset).replaceAll("\u00a0", " "), kind = before === "- " || before === "* " ? "insertUnorderedList" : before === "1. " ? "insertOrderedList" : "";
    if (!kind || node.previousSibling || (parent !== box.current && parent.parentElement !== box.current)) return;
    for (let i = 0; i < before.length; i++) document.execCommand("delete");
    run(kind);
  };
  const paste = (e: ClipboardEvent): void => {
    const page = e.clipboardData?.getData("text/html"), lines = page ? noteOfPage(page) : [];
    e.preventDefault();
    if (!lines.some((l) => l.kind !== "text" || l.spans.some((s) => s.style || s.link))) document.execCommand("insertText", false, e.clipboardData?.getData("text/plain") ?? "");
    else {
      const s = getSelection()!, range = s.getRangeAt(0), nodes = lines.length === 1 && lines[0].kind === "text" ? lines[0].spans.map(textNode) : elements(lines);
      range.deleteContents();
      for (const n of nodes) (range.insertNode(n), range.setStartAfter(n), range.collapse(true));
      s.removeAllRanges();
      s.addRange(range);
    }
    typed();
  };
  const tool = (icon: IconName, title: string, act: (e: MouseEvent) => void) => (
    <IconButton icon={icon} size={18} title={title} class={on.split(" ").includes(icon) ? "icon-button on" : "icon-button"} aria-pressed={on.split(" ").includes(icon)} onPointerDown={(e: Event) => e.preventDefault()} onClick={act} />
  );
  return (
    <div class={active ? "rich active" : "rich"} onFocusIn={() => {
      state.current.busy = false;
      setActive(true);
      look();
    }} onFocusOut={(e) => {
      if (e.currentTarget.contains(e.relatedTarget as Node | null)) return;
      commit();
      setActive(false);
      // What has been typed is shown as it is kept: an address, for example, is a link now.
      const s = state.current;
      if (!s.busy && s.shown !== null) box.current!.replaceChildren(...(s.shown ? elements(readNote(s.shown)) : []));
    }}>
      <div class="tools" role="toolbar" aria-label={tr("Text style")} hidden={!active}>
        {tool("style", tr("Text style"), (e) => {
          const range = getSelection()!.rangeCount ? getSelection()!.getRangeAt(0).cloneRange() : null;
          state.current.busy = true;
          const back = (name: string) => () => setTimeout(() => {
            box.current!.focus();
            if (range) (getSelection()!.removeAllRanges(), getSelection()!.addRange(range));
            block(name);
          });
          app.menu(e.currentTarget as HTMLElement, [{ title: tr("Body text"), act: back("div") }, { title: tr("Heading"), act: back("h1") }, { title: tr("Subheading"), act: back("h2") }]);
        })}
        {tool("bold", tr("Bold"), () => run("bold"))}{tool("italic", tr("Italic"), () => run("italic"))}{tool("underline", tr("Underline"), () => run("underline"))}
        {tool("bullets", tr("Bulleted list"), () => run("insertUnorderedList"))}{tool("numbers", tr("Numbered list"), () => run("insertOrderedList"))}{tool("link", tr("Link"), link)}
      </div>
      <div ref={box} class="text live" role="textbox" aria-multiline aria-label={tr("Note")} contentEditable spellcheck data-prompt={tr("Add note")}
        onInput={() => {
          list();
          typed();
          if (!box.current!.textContent && !box.current!.querySelector("li, h1, h2")) box.current!.replaceChildren(); // so that the prompt can be seen
          look();
        }} onKeyUp={look} onPointerUp={look} onPaste={paste} onDrop={(e) => e.preventDefault()} onClick={(e) => {
          const address = (e.target as Element).closest("a")?.getAttribute("href");
          if (address && getSelection()?.isCollapsed && safeAddress(address)) (e.preventDefault(), window.open(address, "_blank", "noopener,noreferrer"));
        }} onKeyDown={(e) => {
          if (e.key === "Tab" && (document.queryCommandState("insertUnorderedList") || document.queryCommandState("insertOrderedList"))) (e.preventDefault(), run(e.shiftKey ? "outdent" : "indent"));
          else if (e.key === "Escape") (e.preventDefault(), e.stopPropagation(), box.current!.blur());
          else if (!(e.ctrlKey || e.metaKey) || e.altKey || e.shiftKey) return;
          else if (e.code === "KeyK") (e.preventDefault(), e.stopPropagation(), link());
          // Not every browser does this by itself.
          else if (e.code in KEYS) (e.preventDefault(), e.stopPropagation(), run(KEYS[e.code]));
        }} />
    </div>
  );
}
