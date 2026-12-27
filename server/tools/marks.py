"""Notes with formatting. A note stays plain text in which a few signs stand for the formatting, so that it reads well in every
app, is merged by lines and can be searched. The apps show the formatting and not the signs.

    # Heading            ## Smaller heading
    - item               two spaces before it for every level
    1. item              with the number that is shown
    **bold**  *italic*  __underlined__  [text](https://address)

An address alone is a link as well. A character that would mean something but should be shown itself stands after JOINER,
which nobody sees. tests/rules.json checks that all apps agree with this file.
"""

from __future__ import annotations

import re

JOINER = "\u2060"
SPACES = " \t\r\u00a0\u3000"
STEP = 2  # spaces for every level of a list
DEEPEST = 5
LONGEST_NAME, LONGEST_ADDRESS = 500, 2000  # of a link; with a limit even a strange text is read in a moment
SCHEMES = ("https://", "http://", "mailto:", "tel:")
KINDS = ("text", "h1", "h2", "bullet", "number")

# A line is {"kind", "level", "number", "spans"}, a span is {"text", "style", "link"}: the style has the letters b, i and u.
Span = dict
Line = dict


def line(kind: str = "text", spans: list[Span] | None = None, level: int = 0, number: int = 0) -> Line:
    return {"kind": kind, "level": level, "number": number, "spans": spans or []}


def span(text: str, style: str = "", link: str = "") -> Span:
    return {"text": text, "style": style, "link": link}


# ---------- Reading ----------

def read(note: str) -> list[Line]:
    return [_line(x) for x in note.split("\n")]


def plain(note: str) -> str:
    """What the user sees of a note, for searching, notifications and previews"""
    return "\n".join(_shown(x) for x in read(note))


def _shown(x: Line) -> str:
    mark = {"bullet": "• ", "number": f"{x['number']}. "}.get(x["kind"], "")
    return "  " * x["level"] + mark + "".join(s["text"] for s in x["spans"])


def _line(text: str) -> Line:
    indent, start = 0, 0
    while start < len(text) and text[start] in " \t":
        indent += 1 if text[start] == " " else STEP
        start += 1
    rest, level = text[start:], min(indent // STEP, DEEPEST)
    if rest[:2] in ("- ", "* ", "• "):
        return line("bullet", _spans(rest[2:]), level)
    digits = 0
    while digits < 5 and digits < len(rest) and "0" <= rest[digits] <= "9":
        digits += 1
    if 1 <= digits <= 4 and rest[0] != "0" and rest[digits:digits + 2] == ". ":
        return line("number", _spans(rest[digits + 2:]), level, int(rest[:digits]))
    if start == 0:
        signs = 0
        while signs < 7 and signs < len(rest) and rest[signs] == "#":
            signs += 1
        if 1 <= signs <= 6 and rest[signs:signs + 1] == " ":
            return line("h1" if signs == 1 else "h2", _spans(rest[signs + 1:]))
    return line("text", _spans(text))


def _word(c: str) -> bool:
    return bool(c) and ord(c) < 0x10000 and c.isalnum()


def _spans(s: str) -> list[Span]:
    # Pieces: [text] or [None, sign, opens, closes], each with the address of the link it belongs to
    pieces: list[tuple] = []
    i, end, after, address = 0, -1, 0, ""
    while i < len(s):
        if i == end:
            i, end, address = after, -1, ""
            continue
        c = s[i]
        if c == JOINER:
            pieces.append((s[i + 1:i + 2], address))
            i += 2
        elif c in "*_":
            n = 1
            while s[i + n:i + n + 1] == c:
                n += 1
            before, behind = s[i - 1:i] if i else "", s[i + n:i + n + 1]
            signs = {"*": {1: "i", 2: "b", 3: "bi"}, "_": {2: "u"}}[c].get(n, "")
            if not signs:
                pieces.append((s[i:i + n], address))
            for sign in signs:
                opens = behind != "" and behind not in SPACES and (sign == "b" or not _word(before))
                closes = before != "" and before not in SPACES and (sign == "b" or not _word(behind))
                pieces.append((None, address, sign, opens, closes, "__" if sign == "u" else "**" if sign == "b" else "*"))
            i += n
        elif c == "[" and end < 0 and (found := _link(s, i)):
            end, after, address = found
            i += 1
        elif end < 0 and c in "hw" and not _word(s[i - 1:i] if i else "") and (n := _bare(s, i)):
            text = s[i:i + n]
            pieces.append((text, "https://" + text if c == "w" else text))
            i += n
        else:
            pieces.append((c, address))
            i += 1

    last = {p[2]: k for k, p in enumerate(pieces) if p[0] is None and p[4]}  # the last sign of each kind that can close
    on: set[str] = set()
    out: list[Span] = []
    for k, p in enumerate(pieces):
        text = p[0]
        if text is None:
            sign, opens, closes = p[2:5]
            if sign in on and closes:
                on.discard(sign)
                continue
            if sign not in on and opens and k < last.get(sign, -1):
                on.add(sign)
                continue
            text = p[5]
        _add(out, span(text, "".join(x for x in "biu" if x in on), p[1]))
    return out


def _add(out: list[Span], new: Span) -> None:
    if out and out[-1]["style"] == new["style"] and out[-1]["link"] == new["link"]:
        out[-1] = out[-1] | {"text": out[-1]["text"] + new["text"]}
    elif new["text"]:
        out.append(new)


def _link(s: str, i: int) -> tuple[int, int, str] | None:
    """[text](address) at this place: where the text ends, where everything ends, and the address"""
    k = i + 1
    while k < len(s) and k - i <= LONGEST_NAME:
        if s[k] == JOINER:
            k += 2
            continue
        if s[k] == "[":
            return None
        if s[k] == "]" and s[k + 1:k + 2] == "(":
            stop = s.find(")", k + 2, k + 3 + LONGEST_ADDRESS)
            address = s[k + 2:stop] if stop >= 0 else ""
            return (k, stop + 1, address) if k > i + 1 and safe(address) == address != "" else None
        k += 1
    return None


def safe(address: str) -> str:
    """The address as it can stand in a note, or nothing if it is none that an app should open"""
    address = address.strip()
    if not address.lower().startswith(SCHEMES) or len(address) > LONGEST_ADDRESS or any(c in address for c in SPACES + JOINER + "\n") or address[-1] in ":/" and address.lower() in SCHEMES:
        return ""
    return address.replace("(", "%28").replace(")", "%29")


def _bare(s: str, i: int) -> int:
    """The length of an address that starts here, or 0"""
    head = next((h for h in ("https://", "http://", "www.") if s.startswith(h, i)), None)
    if not head or not _word(s[i + len(head):i + len(head) + 1]):
        return 0
    k = i
    while k < len(s) and k - i < LONGEST_ADDRESS and s[k] not in SPACES + JOINER + '\n<>"[]':
        k += 1
    while k > i + len(head) and (s[k - 1] in ".,;:!?'*_»”" or s[k - 1] == ")" and s.count("(", i, k) < s.count(")", i, k)):
        k -= 1
    return k - i


def linked(x: Line) -> Line:
    """The same line, where the addresses that stand in the text are links. For what comes from a page or an editor."""
    out: list[Span] = []
    for s in x["spans"]:
        text, start, i = s["text"], 0, 0
        while not s["link"] and i < len(text):
            n = _bare(text, i) if text[i] in "hw" and not _word(text[i - 1:i] if i else "") else 0
            if n:
                _add(out, s | {"text": text[start:i]})
                _add(out, s | {"text": text[i:i + n], "link": ("https://" if text[i] == "w" else "") + text[i:i + n]})
                start = i + n
            i += n or 1
        _add(out, s | {"text": text[start:]})
    return x | {"spans": out}


def edited(note: str, lines: list[Line]) -> str:
    """The note after it has been edited: these lines, and those that are still the same as they were written before"""
    before = {write(read(x)): x for x in note.split("\n")}
    return "\n".join(before.get(x, x) for x in write(lines).split("\n"))


def received(title: str, text: str, address: str = "") -> tuple[str, str]:
    """A new task from what another app shares: its title, and the rest for the note"""
    title, text, address = (x.replace("\r\n", "\n").strip() for x in (title, text, address))
    lines = text.split("\n")
    first = title.replace("\n", " ") or lines.pop(0).strip() or address
    rest = [x for x in ("\n".join(lines).strip(), "" if address in text else address) if x and x != first]
    if not rest and safe(first):
        rest.append(first)  # an address alone is the title; in the note it can be opened
    return first[:1000], "\n".join(rest)


# ---------- Writing ----------

def write(lines: list[Line]) -> str:
    """The note that shows these lines. Whatever happens to rare formatting, the text always comes out as it is."""
    return "\n".join(_written(tidy(x)) for x in lines)


def tidy(x: Line) -> Line:
    """The same line without what no note can say: formatted spaces at the ends of a part, empty parts, strange addresses"""
    letters = [(c, set(s["style"]), safe(s["link"]) if s["link"] else "") for s in x["spans"] for c in s["text"].replace("\n", " ").replace(JOINER, "")]
    for sign in "biu":
        i = 0
        while i < len(letters):
            k = i
            while k < len(letters) and sign in letters[k][1]:
                k += 1
            for run in (range(i, k), range(k - 1, i - 1, -1)):
                for n in run:
                    if letters[n][0] not in SPACES:
                        break
                    letters[n][1].discard(sign)
            i = max(k, i + 1)
    out: list[Span] = []
    for c, style, link in letters:
        _add(out, span(c, "".join(s for s in "biu" if s in style), link))
    level = min(max(x["level"], 0), DEEPEST) if x["kind"] in ("bullet", "number") else 0
    return line(x["kind"], out, level, min(max(x["number"], 1), 9999) if x["kind"] == "number" else 0)


def _written(x: Line) -> str:
    kind, spans = x["kind"], x["spans"]
    prefix = " " * STEP * x["level"] + {"h1": "# ", "h2": "## ", "bullet": "- ", "number": f"{x['number']}. "}.get(kind, "")
    # From the plainest way to the safest one: the first that is read as it was meant is taken.
    for escape, alone, styles in ((False, True, "biu"), (True, True, "biu"), (True, False, "biu"), (True, False, "bu"), (True, False, "b"), (True, False, "")):
        want = tidy(x | {"spans": [s | {"style": "".join(c for c in s["style"] if c in styles)} for s in spans]})
        text = prefix + _body(want["spans"], escape, alone, kind == "text")
        if _line(text) == want:
            return text
    return prefix + _body([span("".join(s["text"] for s in spans))], True, False, kind == "text")


def _body(spans: list[Span], escape: bool, alone: bool, start: bool) -> str:
    out, on, link, inside = "", "", "", ""  # [inside]: the signs that have begun since the link began
    signs = {"b": "**", "i": "*", "u": "__"}
    for s in [*spans, span("")]:
        ending = "".join(c for c in "uib" if c in on and c not in s["style"])
        begins = "".join(c for c in "biu" if c in s["style"] and c not in on)
        single = alone and s["link"] in (s["text"], "https://" + s["text"])
        if link and s["link"] != link:
            out += "".join(signs[c] for c in ending if c in inside) + f"]({link})"
            ending, inside = "".join(c for c in ending if c not in inside), ""
        out += "".join(signs[c] for c in ending)
        if s["link"] and s["link"] != link and not single:
            out += "".join(signs[c] for c in begins) + "["
        else:
            out += "".join(signs[c] for c in begins)
            inside += begins
        out += _escaped(s["text"], s["link"] != "") if escape and not (s["link"] and single) else s["text"]
        on, link = s["style"], "" if single else s["link"]
    if start and escape:
        k = len(out) - len(out.lstrip(" \t"))
        if out[k:k + 1] != JOINER and _line(out)["kind"] != "text":
            out = out[:k] + JOINER + out[k:]
    return out


def _escaped(text: str, in_link: bool) -> str:
    out = ""
    for i, c in enumerate(text):
        if c in "*_[]" or not in_link and c in "hw" and not _word(text[i - 1:i] if i else "") and text.startswith(("http://", "https://", "www."), i):
            out += JOINER
        out += c
    return out


# ---------- From a page ----------

BLOCKS = {"p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "tr", "table", "blockquote", "pre", "body", "html", "section", "article"}
VOID = {"br", "img", "hr", "meta", "link", "input", "col", "wbr", "base"}
NAMES = {"nbsp": "\u00a0", "lt": "<", "gt": ">", "quot": '"', "apos": "'", "amp": "&", "ndash": "–", "mdash": "—", "hellip": "…", "laquo": "«", "raquo": "»",
         "ldquo": "“", "rdquo": "”", "lsquo": "‘", "rsquo": "’", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "shy": "", "zwnj": "", "zwj": ""}


def from_html(page: str) -> list[Line]:
    """The lines of a formatted note of another app, or of a formatted text that has been pasted"""
    tags = [(m.start(), m.end(), m[1].lower(), m[2].lower(), m[3]) for m in re.finditer(r"(?s)<(/?)([a-zA-Z][a-zA-Z0-9]*)((?:[^<>\"']|\"[^\"]*\"|'[^']*')*)>|<!--.*?-->", page) if m[2]]
    page = re.sub(r"(?s)<!--.*?-->", lambda m: " " * len(m[0]), page)
    keep = not any(name == "br" or name in BLOCKS - {"body", "html"} for _, _, _, name, _ in tags)  # the ends of the lines are all it has
    out: list[Line] = []
    now = line()
    waiting = False  # a new item of a list has no text yet
    # What holds inside an element: (name, style, link, the kind of line)
    stack: list[tuple[str, frozenset, str, str]] = [("", frozenset(), "", "text")]
    lists: list[list] = []  # [name, the next number]

    def flush(always: bool = False) -> None:
        nonlocal now, waiting
        while now["spans"]:  # spaces at the end
            s = now["spans"][-1]
            cut = s["text"].rstrip(" ")
            now["spans"][-1:] = [s | {"text": cut}] if cut else []
            if cut:
                break
        if now["spans"] or always:
            out.append(now)
            waiting = False
            now = line()
        if not waiting:
            now["kind"] = stack[-1][3]

    def say(text: str) -> None:
        nonlocal waiting
        if keep or stack[-1][3] == "pre":
            first, *rest = text.replace("\r\n", "\n").split("\n")
            put(first)
            for x in rest:
                flush(True)
                put(x)
            return
        text = re.sub(r"[ \t\r\n]+", " ", text)
        if text.startswith(" ") and (not now["spans"] or now["spans"][-1]["text"].endswith(" ")):
            text = text[1:]
        put(text)

    def put(text: str) -> None:
        if text:
            _add(now["spans"], span(_decoded(text), "".join(c for c in "biu" if c in stack[-1][1]), stack[-1][2]))

    at, skip = 0, ""
    for start, end, closing, name, attributes in tags:
        if skip:
            if closing and name == skip:
                at, skip = end, ""
            continue
        say(page[at:start])
        at = end
        if name in ("head", "style", "script", "title") and not closing:
            skip = name
        elif name == "br":
            flush(True)
        elif closing:
            if name in BLOCKS:
                flush()
            if name in ("ul", "ol") and lists:
                lists.pop()
            if name == "li":
                waiting = False
            depth = next((k for k in range(len(stack) - 1, 0, -1) if stack[k][0] == name), 0)
            if depth:
                del stack[depth:]
            if not waiting and not now["spans"]:
                now = line(stack[-1][3])
        elif name not in VOID:
            _, style, link, kind = stack[-1]
            if name in BLOCKS:
                flush()
            if name in ("ul", "ol"):
                first = _attribute(attributes, "start")
                lists.append([name, int(first) if first.isdigit() and len(first) < 5 else 1])
            if name in ("b", "strong"):
                style |= {"b"}
            elif name in ("i", "em"):
                style |= {"i"}
            elif name in ("u", "ins"):
                style |= {"u"}
            elif name == "a":
                link = safe(_decoded(_attribute(attributes, "href")))
            elif name[0] == "h" and name in BLOCKS and name != "html":
                kind = "h1" if name == "h1" else "h2"
            elif name == "pre":
                kind = "pre"
            css = re.sub(r"\s", "", _decoded(_attribute(attributes, "style")).lower())
            weight = re.search(r"(?:^|;)font-weight:([a-z0-9]+)", css)
            if weight and kind[0] != "h":
                style = style | {"b"} if weight[1] in ("bold", "bolder", "600", "700", "800", "900") else style - {"b"}
            slant = re.search(r"(?:^|;)font-style:([a-z]+)", css)
            if slant:
                style = style | {"i"} if slant[1] in ("italic", "oblique") else style - {"i"}
            if re.search(r"(?:^|;)text-decoration(?:-line)?:[a-z]*underline", css) and not link:
                style |= {"u"}
            stack.append((name, frozenset(style), link, kind))
            if name == "li":
                ordered = bool(lists) and lists[-1][0] == "ol"
                now = line("number" if ordered else "bullet", level=max(len(lists) - 1, 0), number=lists[-1][1] if ordered else 0)
                if ordered:
                    lists[-1][1] += 1
                waiting = True
            elif not waiting and not now["spans"]:
                now = line(kind)
    if not skip:
        say(page[at:])
    flush()
    out = [linked(tidy(x | {"kind": "text" if x["kind"] == "pre" else x["kind"]})) for x in out]
    while out and not out[-1]["spans"]:
        out.pop()
    while out and not out[0]["spans"]:
        out.pop(0)
    return out


def _attribute(attributes: str, name: str) -> str:
    m = re.search(rf"(?is)(?:^|\s){name}\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s\"'>]+))", attributes)
    return next((x for x in m.groups() if x is not None), "") if m else ""


def _decoded(text: str) -> str:
    def one(m: re.Match) -> str:
        name = m[1]
        if name[0] != "#":
            return NAMES.get(name, m[0])
        try:
            code = int(name[2:], 16) if name[1] in "xX" else int(name[1:])
        except ValueError:
            return m[0]
        return chr(code) if 32 <= code < 0xD800 or 0xE000 <= code < 0x110000 else ""
    return re.sub(r"&(#[xX]?[0-9a-fA-F]{1,7}|[a-z]{2,6});", one, text).replace("\u00a0", " ")
