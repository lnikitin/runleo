/**
 * Notes with formatting. A note stays plain text in which a few signs stand for the formatting; server/tools/marks.py explains
 * them, and tests/rules.json checks that all cores agree.
 */

const JOINER = "\u2060", DEEPEST = 5, LONGEST_NAME = 500, LONGEST_ADDRESS = 2000;
const SCHEMES = ["https://", "http://", "mailto:", "tel:"];

/** h1: a heading, h2: a smaller one */
export type LineKind = "text" | "h1" | "h2" | "bullet" | "number";
/** Text that looks the same: `style` has the letters b, i and u in this order, `link` is an address or empty. */
export interface Span { text: string; style: string; link: string }
export interface NoteLine { kind: LineKind; level: number; number: number; spans: Span[] }

const SIGNS: Record<string, string> = { b: "**", i: "*", u: "__" };
const line = (kind: LineKind = "text", spans: Span[] = [], level = 0, number = 0): NoteLine => ({ kind, level, number, spans });
const space = (c: string | undefined): boolean => c === " " || c === "\t" || c === "\r" || c === "\u00a0" || c === "\u3000";
const word = (c: string | undefined): boolean => c !== undefined && /[\p{L}\p{N}]/u.test(c);
const textOfLine = (l: NoteLine): string => l.spans.map((s) => s.text).join("");
/** What stands before the text: a bullet or a number, with spaces for the level */
const prefix = (l: NoteLine): string => "  ".repeat(l.level) + (l.kind === "bullet" ? "• " : l.kind === "number" ? `${l.number}. ` : "");

// Reading

export const readNote = (note: string): NoteLine[] => note.split("\n").map(readLine);

/** What the user sees of a note, for searching, notifications and previews */
export const plainNote = (note: string): string => readNote(note).map((l) => prefix(l) + textOfLine(l)).join("\n");

function readLine(text: string): NoteLine {
  const start = /^[ \t]*/.exec(text)![0], rest = text.slice(start.length);
  const level = Math.min(Math.trunc([...start].reduce((n, c) => n + (c === " " ? 1 : 2), 0) / 2), DEEPEST);
  if (/^[-*•] /.test(rest)) return line("bullet", spansOf(rest.slice(2)), level);
  const number = /^([1-9]\d{0,3})\. /.exec(rest);
  if (number) return line("number", spansOf(rest.slice(number[0].length)), level, Number(number[1]));
  const heading = start ? null : /^(#{1,6}) /.exec(rest);
  if (heading) return line(heading[1].length === 1 ? "h1" : "h2", spansOf(rest.slice(heading[0].length)));
  return line("text", spansOf(text));
}

interface Piece { text: string; link: string; sign?: string; opens?: boolean; closes?: boolean }

function spansOf(s: string): Span[] {
  const pieces: Piece[] = [];
  let i = 0, end = -1, after = 0, address = "";
  while (i < s.length) {
    if (i === end) {
      [i, end, address] = [after, -1, ""];
      continue;
    }
    const c = s[i], before = s[i - 1];
    if (c === JOINER) {
      const next = i + 1 < s.length ? String.fromCodePoint(s.codePointAt(i + 1)!) : "";
      pieces.push({ text: next, link: address });
      i += 1 + Math.max(next.length, 1);
      continue;
    }
    if (c === "*" || c === "_") {
      let n = 1;
      while (s[i + n] === c) n++;
      const behind = s[i + n], signs = c === "_" ? (n === 2 ? "u" : "") : ["", "i", "b", "bi"][n] ?? "";
      if (!signs) pieces.push({ text: s.slice(i, i + n), link: address });
      for (const sign of signs) {
        pieces.push({
          text: SIGNS[sign], link: address, sign,
          opens: behind !== undefined && !space(behind) && (sign === "b" || !word(before)), closes: before !== undefined && !space(before) && (sign === "b" || !word(behind)),
        });
      }
      i += n;
      continue;
    }
    const found = c === "[" && end < 0 ? linkAt(s, i) : null;
    if (found) {
      [end, after, address] = found;
      i++;
      continue;
    }
    const alone = end < 0 && (c === "h" || c === "w") && !word(before) ? addressAt(s, i) : 0;
    if (alone) {
      const text = s.slice(i, i + alone);
      pieces.push({ text, link: c === "w" ? `https://${text}` : text });
      i += alone;
      continue;
    }
    const from = i++;
    while (i < s.length && i !== end && !`${JOINER}*_[hw`.includes(s[i])) i++;
    pieces.push({ text: s.slice(from, i), link: address });
  }
  // The last sign of each kind that can close
  const last = Object.fromEntries([..."biu"].map((sign) => [sign, pieces.findLastIndex((p) => p.sign === sign && p.closes)]));
  const on = new Set<string>(), out: Span[] = [];
  pieces.forEach((p, k) => {
    if (p.sign && (on.has(p.sign) ? p.closes : p.opens && k < last[p.sign])) {
      if (!on.delete(p.sign)) on.add(p.sign);
      return;
    }
    put(out, { text: p.text, style: styleOf(on), link: p.link });
  });
  return out;
}

const styleOf = (on: { has(sign: string): boolean }): string => [..."biu"].filter((c) => on.has(c)).join("");

function put(out: Span[], s: Span): void {
  const last = out.at(-1);
  if (last && last.style === s.style && last.link === s.link) out[out.length - 1] = { ...last, text: last.text + s.text };
  else if (s.text) out.push(s);
}

/** `[text](address)` at this place: where the text ends, where everything ends, and the address */
function linkAt(s: string, i: number): [number, number, string] | null {
  for (let k = i + 1; k < s.length && k - i <= LONGEST_NAME; k++) {
    if (s[k] === JOINER) k++;
    else if (s[k] === "[") return null;
    else if (s[k] === "]" && s[k + 1] === "(") {
      const stop = s.slice(k + 2, k + 3 + LONGEST_ADDRESS).indexOf(")"), address = stop < 0 ? "" : s.slice(k + 2, k + 2 + stop);
      return k > i + 1 && address && safeAddress(address) === address ? [k, k + 3 + stop, address] : null;
    }
  }
  return null;
}

/** The address as it can stand in a note, or nothing if it is none that an app should open */
export function safeAddress(address: string): string {
  const a = address.trim(), lower = a.toLowerCase();
  if (!SCHEMES.some((s) => lower.startsWith(s) && lower.length > s.length) || a.length > LONGEST_ADDRESS || [...a].some((c) => space(c) || c === JOINER || c === "\n")) return "";
  return a.replaceAll("(", "%28").replaceAll(")", "%29");
}

/** The length of an address that starts here, or 0 */
function addressAt(s: string, i: number): number {
  const head = ["https://", "http://", "www."].find((h) => s.startsWith(h, i))?.length;
  if (!head || !word(s[i + head])) return 0;
  let n = 0;
  while (i + n < s.length && n < LONGEST_ADDRESS && !space(s[i + n]) && !`\n${JOINER}<>"[]`.includes(s[i + n])) n++;
  const count = (c: string): number => s.slice(i, i + n).split(c).length;
  while (n > head && (".,;:!?'*_»”".includes(s[i + n - 1]) || (s[i + n - 1] === ")" && count("(") < count(")")))) n--;
  return n;
}

/** The same line, where the addresses that stand in the text are links. For what comes from a page or an editor. */
export function withLinks(l: NoteLine): NoteLine {
  const spans: Span[] = [];
  for (const s of l.spans) {
    let start = 0;
    for (let i = 0, n = 0; !s.link && i < s.text.length; i += Math.max(n, 1)) {
      n = (s.text[i] === "h" || s.text[i] === "w") && !word(s.text[i - 1]) ? addressAt(s.text, i) : 0;
      if (!n) continue;
      const text = s.text.slice(i, i + n);
      put(spans, { ...s, text: s.text.slice(start, i) });
      put(spans, { ...s, text, link: text[0] === "w" ? `https://${text}` : text });
      start = i + n;
    }
    put(spans, { ...s, text: s.text.slice(start) });
  }
  return { ...l, spans };
}

/** The note after it has been edited: these lines, and those that are still the same as they were written before */
export function editedNote(note: string, lines: NoteLine[]): string {
  const before = new Map(note.split("\n").map((x) => [writeNote([readLine(x)]), x]));
  return lines.map((l) => writeNote([l])).map((x) => before.get(x) ?? x).join("\n");
}

/** A new task from what another app shares: its title, and the rest for the note */
export function received(title: string, text: string, address = ""): { title: string; note: string } {
  const [name, body, link] = [title, text, address].map((s) => s.replaceAll("\r\n", "\n").trim()), lines = body.split("\n");
  const first = name.split("\n").join(" ") || lines.shift()!.trim() || link, rest = [lines.join("\n").trim(), body.includes(link) ? "" : link].filter((x) => x && x !== first);
  // An address alone is the title. In the note it can be opened.
  if (!rest.length && safeAddress(first)) rest.push(first);
  return { title: first.slice(0, 1000), note: rest.join("\n") };
}

// Writing

/** The note that shows these lines. Whatever happens to rare formatting, the text always comes out as it is. */
export const writeNote = (lines: NoteLine[]): string => lines.map((l) => written(tidy(l))).join("\n");

/** The same line without what no note can say: formatted spaces at the ends of a part, empty parts, strange addresses */
export function tidy(l: NoteLine): NoteLine {
  const letters = l.spans.flatMap((s) => {
    const link = s.link && safeAddress(s.link);
    return [...s.text.replaceAll("\n", " ").replaceAll(JOINER, "")].map((c) => ({ c, on: new Set(s.style), link }));
  });
  for (const sign of "biu") {
    for (let i = 0, k = 0; i < letters.length; i = Math.max(k, i + 1)) {
      for (k = i; k < letters.length && letters[k].on.has(sign);) k++;
      for (let n = i; n < k && space(letters[n].c); n++) letters[n].on.delete(sign);
      for (let n = k - 1; n >= i && space(letters[n].c); n--) letters[n].on.delete(sign);
    }
  }
  const spans: Span[] = [];
  let now: Span | null = null;
  for (const x of letters) {
    const style = styleOf(x.on);
    if (now && now.style === style && now.link === x.link) now.text += x.c;
    else spans.push((now = { text: x.c, style, link: x.link }));
  }
  const list = l.kind === "bullet" || l.kind === "number", within = (n: number, a: number, b: number): number => Math.min(Math.max(n, a), b);
  return line(l.kind, spans, list ? within(l.level, 0, DEEPEST) : 0, l.kind === "number" ? within(l.number, 1, 9999) : 0);
}

const equal = (a: NoteLine, b: NoteLine): boolean => a.kind === b.kind && a.level === b.level && a.number === b.number && a.spans.length === b.spans.length
  && a.spans.every((s, i) => s.text === b.spans[i].text && s.style === b.spans[i].style && s.link === b.spans[i].link);

function written(l: NoteLine): string {
  const start = l.kind === "text", before = "  ".repeat(l.level) + { text: "", h1: "# ", h2: "## ", bullet: "- ", number: `${l.number}. ` }[l.kind];
  // From the plainest way to the safest one: the first that is read as it was meant is taken.
  for (const [escape, alone, styles] of [[false, true, "biu"], [true, true, "biu"], [true, false, "biu"], [true, false, "bu"], [true, false, "b"], [true, false, ""]] as const) {
    const want = tidy({ ...l, spans: l.spans.map((s) => ({ ...s, style: [...s.style].filter((c) => styles.includes(c)).join("") })) });
    const text = before + body(want.spans, escape, alone, start);
    if (equal(readLine(text), want)) return text;
  }
  return before + body([{ text: textOfLine(l), style: "", link: "" }], true, false, start);
}

function body(spans: Span[], escape: boolean, alone: boolean, start: boolean): string {
  const signs = (which: string[]): string => which.map((c) => SIGNS[c]).join("");
  let out = "", on = "", link = "", inside = ""; // inside: the signs that have begun since the link began
  for (const s of [...spans, { text: "", style: "", link: "" }]) {
    let ending = [..."uib"].filter((c) => on.includes(c) && !s.style.includes(c));
    const begins = [...s.style].filter((c) => !on.includes(c)), single = alone && (s.link === s.text || s.link === `https://${s.text}`);
    if (link && s.link !== link) {
      out += `${signs(ending.filter((c) => inside.includes(c)))}](${link})`;
      ending = ending.filter((c) => !inside.includes(c));
      inside = "";
    }
    out += signs(ending) + signs(begins);
    if (s.link && s.link !== link && !single) out += "[";
    else inside += begins.join("");
    out += escape && !(s.link && single) ? escaped(s.text, s.link !== "") : s.text;
    [on, link] = [s.style, single ? "" : s.link];
  }
  const k = /^[ \t]*/.exec(out)![0].length;
  return start && escape && out[k] !== JOINER && readLine(out).kind !== "text" ? out.slice(0, k) + JOINER + out.slice(k) : out;
}

const escaped = (text: string, inLink: boolean): string => Array.from({ length: text.length }, (_, i) => {
  const c = text[i], address = !inLink && (c === "h" || c === "w") && !word(text[i - 1]) && ["http://", "https://", "www."].some((h) => text.startsWith(h, i));
  return "*_[]".includes(c) || address ? JOINER + c : c;
}).join("");

// From a page

const BLOCKS = new Set(["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "tr", "table", "blockquote", "pre", "body", "html", "section", "article"]);
const VOID = new Set(["br", "img", "hr", "meta", "link", "input", "col", "wbr", "base"]);
const NAMES: Record<string, string> = {
  nbsp: " ", lt: "<", gt: ">", quot: '"', apos: "'", amp: "&", ndash: "–", mdash: "—", hellip: "…", laquo: "«", raquo: "»", ldquo: "“", rdquo: "”", lsquo: "‘", rsquo: "’",
  bull: "•", middot: "·", copy: "©", reg: "®", trade: "™", euro: "€", shy: "", zwnj: "", zwj: "",
};

interface Inside { name: string; on: Set<string>; link: string; kind: LineKind; /** Spaces and ends of lines stay. */ exact: boolean }

/** The lines of a formatted note of another app, or of the field in which a note is edited */
export function noteOfPage(page: string): NoteLine[] {
  const parts: { text: string; name?: string; attributes?: string; closing?: boolean }[] = [];
  let text = "", at = 0;
  for (const m of page.matchAll(/<(\/?)([a-z][a-z0-9]*)((?:[^<>"']|"[^"]*"|'[^']*')*)>|<!--[^]*?-->/gi)) {
    text += page.slice(at, m.index);
    at = m.index + m[0].length;
    if (m[2] === undefined) text += " ".repeat(m[0].length); // a remark; spaces are joined later
    else {
      parts.push({ text }, { text: "", name: m[2].toLowerCase(), attributes: m[3], closing: m[1] === "/" });
      text = "";
    }
  }
  parts.push({ text: text + page.slice(at) });
  // If a page has no ends of lines of its own, those of its text are all it has.
  const exact = !parts.some(({ name }) => name === "br" || (name !== undefined && BLOCKS.has(name) && name !== "body" && name !== "html"));
  const stack: Inside[] = [{ name: "", on: new Set(), link: "", kind: "text", exact }], lists: { numbers: boolean; next: number }[] = [], out: NoteLine[] = [];
  let now = line(), waiting = false; // waiting: a new item of a list has no text yet
  const inside = (): Inside => stack.at(-1)!;

  const flush = (always = false): void => {
    while (now.spans.length) { // spaces at the end
      const last = now.spans.pop()!, cut = last.text.replace(/ +$/, "");
      if (cut) {
        now.spans.push({ ...last, text: cut });
        break;
      }
    }
    if (now.spans.length || always) {
      out.push(now);
      [now, waiting] = [line(), false];
    }
    if (!waiting) now.kind = inside().kind;
  };
  const add = (text: string): void => put(now.spans, { text: decoded(text), style: styleOf(inside().on), link: inside().link });
  const say = (text: string): void => {
    if (inside().exact) {
      text.replaceAll("\r\n", "\n").split("\n").forEach((x, n) => {
        if (n) flush(true);
        add(x);
      });
      return;
    }
    const joined = text.replace(/[ \t\r\n]+/g, " ");
    add(joined.startsWith(" ") && (now.spans.at(-1)?.text.endsWith(" ") ?? true) ? joined.slice(1) : joined);
  };

  let skip = "";
  for (const { text, name, attributes = "", closing } of parts) {
    if (skip) {
      if (closing && name === skip) skip = "";
    } else if (name === undefined) say(text);
    else if (!closing && ["head", "style", "script", "title"].includes(name)) skip = name;
    else if (name === "br") flush(true);
    else if (closing) {
      if (BLOCKS.has(name)) flush();
      if (name === "ul" || name === "ol") lists.pop();
      if (name === "li") waiting = false;
      const depth = stack.findLastIndex((x) => x.name === name);
      if (depth > 0) stack.length = depth;
      if (!waiting && !now.spans.length) now = line(inside().kind);
    } else if (!VOID.has(name)) {
      const x: Inside = { ...inside(), name, on: new Set(inside().on) }, set = (sign: string, on: boolean): unknown => (on ? x.on.add(sign) : x.on.delete(sign));
      if (BLOCKS.has(name)) flush();
      if (name === "ul") lists.push({ numbers: false, next: 1 });
      else if (name === "ol") lists.push({ numbers: true, next: /^\d{1,4}$/.test(attribute(attributes, "start")) ? Number(attribute(attributes, "start")) : 1 });
      else if (name === "b" || name === "strong") set("b", true);
      else if (name === "i" || name === "em") set("i", true);
      else if (name === "u" || name === "ins") set("u", true);
      else if (name === "a") x.link = safeAddress(decoded(attribute(attributes, "href")));
      else if (/^h[1-6]$/.test(name)) [x.kind, x.exact] = [name === "h1" ? "h1" : "h2", false];
      else if (name === "pre") [x.kind, x.exact] = ["text", true];
      for (const rule of decoded(attribute(attributes, "style")).toLowerCase().replace(/\s/g, "").split(";")) {
        const [, what, value] = /^([^:]*):([a-z0-9]+)/.exec(rule) ?? [];
        if (what === "font-weight" && x.kind === "text") set("b", ["bold", "bolder", "600", "700", "800", "900"].includes(value));
        else if (what === "font-style") set("i", value === "italic" || value === "oblique");
        else if ((what === "text-decoration" || what === "text-decoration-line") && value.includes("underline") && !x.link) set("u", true);
      }
      stack.push(x);
      if (name === "li") {
        const list = lists.at(-1);
        now = list?.numbers ? line("number", [], lists.length - 1, list.next++) : line("bullet", [], Math.max(lists.length - 1, 0));
        waiting = true;
      } else if (!waiting && !now.spans.length) now = line(x.kind);
    }
  }
  flush();
  const lines = out.map(tidy).map(withLinks), full = (l: NoteLine): boolean => l.spans.length > 0, first = lines.findIndex(full);
  return first < 0 ? [] : lines.slice(first, lines.findLastIndex(full) + 1);
}

function attribute(attributes: string, name: string): string {
  const m = new RegExp(`(?:^|\\s)${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s"'>]+))`, "i").exec(attributes);
  return m?.[1] ?? m?.[2] ?? m?.[3] ?? "";
}

const decoded = (text: string): string => text.replace(/&(#[xX]?[0-9a-fA-F]{1,7}|[a-z]{2,6});/g, (whole, name: string) => {
  if (name[0] !== "#") return NAMES[name] ?? whole;
  const hex = /^#x/i.test(name), digits = name.slice(hex ? 2 : 1);
  if (!digits || (!hex && !/^\d+$/.test(digits))) return whole;
  const code = Number.parseInt(digits, hex ? 16 : 10);
  return code < 32 || code > 0x10ffff || (code >= 0xd800 && code < 0xe000) ? "" : String.fromCodePoint(code);
}).replaceAll("\u00a0", " ");
