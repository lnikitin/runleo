//! Notes with formatting. A note stays plain text in which a few signs stand for the formatting; server/tools/marks.py
//! explains them, and tests/rules.json checks that all cores agree.

const JOINER: char = '\u{2060}';
const DEEPEST: usize = 5;
const LONGEST_NAME: usize = 500;
const LONGEST_ADDRESS: usize = 2000;
const SCHEMES: [&str; 4] = ["https://", "http://", "mailto:", "tel:"];

pub const BOLD: u8 = 1;
pub const ITALIC: u8 = 2;
pub const UNDERLINE: u8 = 4;
const SIGNS: [(u8, &str); 3] = [(BOLD, "**"), (ITALIC, "*"), (UNDERLINE, "__")];
/// The order in which signs are closed
const BACK: [(u8, &str); 3] = [(UNDERLINE, "__"), (ITALIC, "*"), (BOLD, "**")];

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum LineKind {
    #[default]
    Text,
    Heading,
    Subheading,
    Bullet,
    Number,
}

/// Text that looks the same: `style` has the bits [`BOLD`], [`ITALIC`] and [`UNDERLINE`], `link` is an address or empty.
#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub struct Span {
    pub text: String,
    pub style: u8,
    pub link: String,
}

#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub struct NoteLine {
    pub kind: LineKind,
    pub level: usize,
    pub number: usize,
    pub spans: Vec<Span>,
}

impl NoteLine {
    pub fn text(&self) -> String {
        self.spans.iter().map(|s| s.text.as_str()).collect()
    }
    /// What stands before the text: a bullet or a number, with spaces for the level
    pub fn prefix(&self) -> String {
        let mark = match self.kind {
            LineKind::Bullet => "• ".into(),
            LineKind::Number => format!("{}. ", self.number),
            _ => String::new(),
        };
        "  ".repeat(self.level) + &mark
    }
}

fn space(c: char) -> bool {
    matches!(c, ' ' | '\t' | '\r' | '\u{a0}' | '\u{3000}')
}

fn word(c: Option<&char>) -> bool {
    c.is_some_and(|c| (*c as u32) < 0x10000 && c.is_alphanumeric())
}

// ---------- Reading ----------

pub fn read_note(note: &str) -> Vec<NoteLine> {
    note.split('\n').map(read_line).collect()
}

/// What the user sees of a note, for searching, notifications and previews
pub fn plain_note(note: &str) -> String {
    let lines: Vec<String> = note.split('\n').map(read_line).map(|l| l.prefix() + &l.text()).collect();
    lines.join("\n")
}

fn read_line(text: &str) -> NoteLine {
    let s: Vec<char> = text.chars().collect();
    let start = s.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
    let indent: usize = s[..start].iter().map(|c| if *c == ' ' { 1 } else { 2 }).sum();
    let (rest, level) = (&s[start..], (indent / 2).min(DEEPEST));
    if rest.len() > 1 && matches!(rest[0], '-' | '*' | '•') && rest[1] == ' ' {
        return NoteLine { kind: LineKind::Bullet, level, number: 0, spans: spans(&rest[2..]) };
    }
    let digits = rest.iter().take(5).take_while(|c| c.is_ascii_digit()).count();
    if (1..=4).contains(&digits) && rest[0] != '0' && rest.get(digits) == Some(&'.') && rest.get(digits + 1) == Some(&' ') {
        let number = rest[..digits].iter().collect::<String>().parse().unwrap_or(1);
        return NoteLine { kind: LineKind::Number, level, number, spans: spans(&rest[digits + 2..]) };
    }
    let signs = rest.iter().take(7).take_while(|c| **c == '#').count();
    if start == 0 && (1..=6).contains(&signs) && rest.get(signs) == Some(&' ') {
        return NoteLine { kind: if signs == 1 { LineKind::Heading } else { LineKind::Subheading }, spans: spans(&rest[signs + 1..]), ..Default::default() };
    }
    NoteLine { spans: spans(&s), ..Default::default() }
}

enum Piece {
    Text(String, String),
    Sign { sign: u8, opens: bool, closes: bool, text: &'static str, link: String },
}

fn spans(s: &[char]) -> Vec<Span> {
    let mut pieces: Vec<Piece> = Vec::new();
    let (mut i, mut end, mut after, mut address) = (0, usize::MAX, 0, String::new());
    while i < s.len() {
        if i == end {
            (i, end, address) = (after, usize::MAX, String::new());
            continue;
        }
        let (c, before) = (s[i], if i > 0 { s.get(i - 1) } else { None });
        if c == JOINER {
            pieces.push(Piece::Text(s.get(i + 1).into_iter().collect(), address.clone()));
            i += 2;
        } else if c == '*' || c == '_' {
            let n = s[i..].iter().take_while(|x| **x == c).count();
            let behind = s.get(i + n);
            let signs: &[u8] = match (c, n) {
                ('*', 1) => &[ITALIC],
                ('*', 2) => &[BOLD],
                ('*', 3) => &[BOLD, ITALIC],
                ('_', 2) => &[UNDERLINE],
                _ => &[],
            };
            if signs.is_empty() {
                pieces.push(Piece::Text(s[i..i + n].iter().collect(), address.clone()));
            }
            for &sign in signs {
                let opens = behind.is_some_and(|x| !space(*x)) && (sign == BOLD || !word(before));
                let closes = before.is_some_and(|x| !space(*x)) && (sign == BOLD || !word(behind));
                let text = SIGNS.iter().find(|x| x.0 == sign).map_or("", |x| x.1);
                pieces.push(Piece::Sign { sign, opens, closes, text, link: address.clone() });
            }
            i += n;
        } else if let Some(found) = (c == '[' && end == usize::MAX).then(|| link(s, i)).flatten() {
            (end, after, address) = found;
            i += 1;
        } else if let Some(n) = (end == usize::MAX && (c == 'h' || c == 'w') && !word(before)).then(|| bare(s, i)).flatten() {
            let text: String = s[i..i + n].iter().collect();
            let to = if c == 'w' { format!("https://{text}") } else { text.clone() };
            pieces.push(Piece::Text(text, to));
            i += n;
        } else {
            match pieces.last_mut() {
                Some(Piece::Text(text, to)) if *to == address => text.push(c),
                _ => pieces.push(Piece::Text(c.into(), address.clone())),
            }
            i += 1;
        }
    }

    // The last sign of each kind that can close
    let last = |sign: u8| pieces.iter().rposition(|p| matches!(p, Piece::Sign { sign: s, closes: true, .. } if *s == sign));
    let last = [last(BOLD), last(ITALIC), last(UNDERLINE)];
    let (mut on, mut out) = (0, Vec::new());
    for (k, p) in pieces.into_iter().enumerate() {
        let (text, link) = match p {
            Piece::Text(text, link) => (text, link),
            Piece::Sign { sign, opens, closes, text, link } => {
                if on & sign != 0 && closes || on & sign == 0 && opens && last[sign.trailing_zeros() as usize].is_some_and(|l| k < l) {
                    on ^= sign;
                    continue;
                }
                (text.into(), link)
            }
        };
        add(&mut out, &text, on, &link);
    }
    out
}

fn add(out: &mut Vec<Span>, text: &str, style: u8, link: &str) {
    match out.last_mut() {
        Some(last) if last.style == style && last.link == link => last.text += text,
        _ if text.is_empty() => {}
        _ => out.push(Span { text: text.into(), style, link: link.into() }),
    }
}

/// `[text](address)` at this place: where the text ends, where everything ends, and the address
fn link(s: &[char], i: usize) -> Option<(usize, usize, String)> {
    let mut k = i + 1;
    while k < s.len() && k - i <= LONGEST_NAME {
        match s[k] {
            JOINER => k += 1,
            '[' => return None,
            ']' if s.get(k + 1) == Some(&'(') => {
                let stop = k + 2 + s[k + 2..].iter().take(LONGEST_ADDRESS + 1).position(|c| *c == ')')?;
                let address: String = s[k + 2..stop].iter().collect();
                return (k > i + 1 && !address.is_empty() && safe_address(&address) == address).then_some((k, stop + 1, address));
            }
            _ => {}
        }
        k += 1;
    }
    None
}

/// The address as it can stand in a note, or nothing if it is none that an app should open
pub fn safe_address(address: &str) -> String {
    let address = address.trim();
    let lower = address.to_ascii_lowercase();
    if !SCHEMES.iter().any(|s| lower.starts_with(s) && lower.len() > s.len()) || address.chars().count() > LONGEST_ADDRESS || address.chars().any(|c| space(c) || c == JOINER || c == '\n') {
        return String::new();
    }
    address.replace('(', "%28").replace(')', "%29")
}

/// The length of an address that starts here
fn bare(s: &[char], i: usize) -> Option<usize> {
    let head = ["https://", "http://", "www."].iter().find(|h| s[i..].iter().take(h.len()).copied().eq(h.chars()))?.len();
    if !word(s.get(i + head)) {
        return None;
    }
    let mut n = s[i..].iter().take(LONGEST_ADDRESS).take_while(|c| !space(**c) && !matches!(**c, '\n' | JOINER | '<' | '>' | '"' | '[' | ']')).count();
    let count = |n: usize, c: char| s[i..i + n].iter().filter(|x| **x == c).count();
    while n > head && (matches!(s[i + n - 1], '.' | ',' | ';' | ':' | '!' | '?' | '\'' | '*' | '_' | '»' | '”') || s[i + n - 1] == ')' && count(n, '(') < count(n, ')')) {
        n -= 1;
    }
    Some(n)
}

/// The length of an address that begins here and not in the middle of a word
pub(crate) fn bare_address(s: &[char], i: usize) -> Option<usize> {
    let begins = matches!(s[i], 'h' | 'w') && !word(if i > 0 { s.get(i - 1) } else { None });
    begins.then(|| bare(s, i)).flatten()
}

/// The same line, where the addresses that stand in the text are links. For what comes from a page or an editor.
pub fn with_links(line: NoteLine) -> NoteLine {
    let mut out = Vec::new();
    for s in &line.spans {
        let (text, mut start, mut i): (Vec<char>, _, _) = (s.text.chars().collect(), 0, 0);
        while s.link.is_empty() && i < text.len() {
            let n = bare_address(&text, i).unwrap_or(0);
            if n > 0 {
                let address: String = text[i..i + n].iter().collect();
                add(&mut out, &text[start..i].iter().collect::<String>(), s.style, "");
                add(&mut out, &address, s.style, &if text[i] == 'w' { format!("https://{address}") } else { address.clone() });
                start = i + n;
            }
            i += n.max(1);
        }
        add(&mut out, &text[start..].iter().collect::<String>(), s.style, &s.link);
    }
    NoteLine { spans: out, ..line }
}

/// The note after it has been edited: these lines, and those that are still the same as they were written before
pub fn edited_note(note: &str, lines: &[NoteLine]) -> String {
    let before: std::collections::HashMap<String, &str> = note.split('\n').map(|l| (write_note(&[read_line(l)]), l)).collect();
    let lines: Vec<String> = lines.iter().map(|l| write_note(std::slice::from_ref(l))).map(|l| before.get(&l).map_or(l.clone(), |x| x.to_string())).collect();
    lines.join("\n")
}

// ---------- Writing ----------

/// The note that shows these lines. Whatever happens to rare formatting, the text always comes out as it is.
pub fn write_note(lines: &[NoteLine]) -> String {
    let lines: Vec<String> = lines.iter().map(|l| written(&tidy(l))).collect();
    lines.join("\n")
}

/// The same line without what no note can say: formatted spaces at the ends of a part, empty parts, strange addresses
pub fn tidy(line: &NoteLine) -> NoteLine {
    let mut letters: Vec<(char, u8, usize)> = Vec::new();
    let links: Vec<String> = line.spans.iter().map(|s| safe_address(&s.link)).collect();
    for (n, s) in line.spans.iter().enumerate() {
        letters.extend(s.text.chars().filter(|c| *c != JOINER).map(|c| (if c == '\n' { ' ' } else { c }, s.style, n)));
    }
    for (sign, _) in SIGNS {
        let mut i = 0;
        while i < letters.len() {
            let k = i + letters[i..].iter().take_while(|l| l.1 & sign != 0).count();
            letters[i..k].iter_mut().take_while(|l| space(l.0)).for_each(|l| l.1 &= !sign);
            letters[i..k].iter_mut().rev().take_while(|l| space(l.0)).for_each(|l| l.1 &= !sign);
            i = k.max(i + 1);
        }
    }
    let mut spans = Vec::new();
    for (c, style, n) in letters {
        add(&mut spans, c.encode_utf8(&mut [0; 4]), style, &links[n]);
    }
    let (list, number) = (matches!(line.kind, LineKind::Bullet | LineKind::Number), line.kind == LineKind::Number);
    NoteLine { kind: line.kind, level: if list { line.level.min(DEEPEST) } else { 0 }, number: if number { line.number.clamp(1, 9999) } else { 0 }, spans }
}

fn written(line: &NoteLine) -> String {
    let prefix = "  ".repeat(line.level) + &match line.kind {
        LineKind::Text => String::new(),
        LineKind::Heading => "# ".into(),
        LineKind::Subheading => "## ".into(),
        LineKind::Bullet => "- ".into(),
        LineKind::Number => format!("{}. ", line.number),
    };
    let start = line.kind == LineKind::Text;
    // From the plainest way to the safest one: the first that is read as it was meant is taken.
    let all = BOLD | ITALIC | UNDERLINE;
    for (escape, alone, styles) in [(false, true, all), (true, true, all), (true, false, all), (true, false, BOLD | UNDERLINE), (true, false, BOLD), (true, false, 0)] {
        let want = tidy(&NoteLine { spans: line.spans.iter().map(|s| Span { style: s.style & styles, ..s.clone() }).collect(), ..line.clone() });
        let text = prefix.clone() + &body(&want.spans, escape, alone, start);
        if read_line(&text) == want {
            return text;
        }
    }
    prefix + &body(&[Span { text: line.text(), ..Default::default() }], true, false, start)
}

fn body(spans: &[Span], escape: bool, alone: bool, start: bool) -> String {
    let signs = |order: &[(u8, &str)], which: u8| order.iter().filter(|s| which & s.0 != 0).map(|s| s.1).collect::<String>();
    // `inside`: the signs that have begun since the link began
    let (mut out, mut on, mut link, mut inside) = (String::new(), 0, "", 0);
    let end = Span::default();
    for s in spans.iter().chain([&end]) {
        let (mut ending, begins) = (on & !s.style, s.style & !on);
        let single = alone && (s.link == s.text || s.link.strip_prefix("https://") == Some(&s.text));
        if !link.is_empty() && s.link != link {
            out += &format!("{}]({link})", signs(&BACK, ending & inside));
            (ending, inside) = (ending & !inside, 0);
        }
        out += &signs(&BACK, ending);
        out += &signs(&SIGNS, begins);
        if !s.link.is_empty() && s.link != link && !single {
            out.push('[');
        } else {
            inside |= begins;
        }
        if escape && (s.link.is_empty() || !single) { escaped(&mut out, &s.text, !s.link.is_empty()) } else { out += &s.text }
        (on, link) = (s.style, if single { "" } else { &s.link });
    }
    if start && escape {
        let k = out.len() - out.trim_start_matches([' ', '\t']).len();
        if !out[k..].starts_with(JOINER) && read_line(&out).kind != LineKind::Text {
            out.insert(k, JOINER);
        }
    }
    out
}

fn escaped(out: &mut String, text: &str, in_link: bool) {
    let mut before = None;
    for (i, c) in text.char_indices() {
        if matches!(c, '*' | '_' | '[' | ']') || !in_link && !word(before.as_ref()) && ["http://", "https://", "www."].iter().any(|h| text[i..].starts_with(h)) {
            out.push(JOINER);
        }
        out.push(c);
        before = Some(c);
    }
}

// ---------- From a page ----------

const BLOCKS: [&str; 20] = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "tr", "table", "blockquote", "pre", "body", "html", "section", "article", "br"];
const VOID: [&str; 9] = ["br", "img", "hr", "meta", "link", "input", "col", "wbr", "base"];
const NAMES: [(&str, &str); 25] = [
    ("nbsp", " "), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"), ("amp", "&"), ("ndash", "–"), ("mdash", "—"), ("hellip", "…"), ("laquo", "«"), ("raquo", "»"), ("ldquo", "“"),
    ("rdquo", "”"), ("lsquo", "‘"), ("rsquo", "’"), ("bull", "•"), ("middot", "·"), ("copy", "©"), ("reg", "®"), ("trade", "™"), ("euro", "€"), ("shy", ""), ("zwnj", ""), ("zwj", ""), ("", ""),
];

/// What a page consists of: text, or a tag with its name, its attributes and whether it closes something
enum Part<'a> {
    Text(String),
    Tag(String, &'a str, bool),
}

/// The end of a tag that starts here, or nothing if this is no tag
fn tag(page: &str) -> Option<(usize, Part<'_>)> {
    let closing = page[1..].starts_with('/');
    let from = 1 + usize::from(closing);
    let name: String = page[from..].chars().take_while(char::is_ascii_alphanumeric).collect();
    if !name.starts_with(|c: char| c.is_ascii_alphabetic()) {
        return None;
    }
    let (start, mut quote) = (from + name.len(), None);
    for (i, c) in page[start..].char_indices() {
        match (quote, c) {
            (Some(q), _) if q == c => quote = None,
            (Some(_), _) => {}
            (None, '"' | '\'') => quote = Some(c),
            (None, '<') => return None,
            (None, '>') => return Some((start + i + 1, Part::Tag(name.to_ascii_lowercase(), &page[start..start + i], closing))),
            _ => {}
        }
    }
    None
}

fn parts(page: &str) -> Vec<Part<'_>> {
    let (mut out, mut text, mut rest) = (Vec::new(), String::new(), page);
    while let Some(start) = rest.find('<') {
        text += &rest[..start];
        rest = &rest[start..];
        if let Some(end) = rest.starts_with("<!--").then(|| rest[4..].find("-->")).flatten() {
            text.extend(rest[..end + 7].chars().map(|_| ' ')); // spaces are joined later
            rest = &rest[end + 7..];
        } else if let Some((end, part)) = tag(rest) {
            out.extend([Part::Text(std::mem::take(&mut text)), part]);
            rest = &rest[end..];
        } else {
            text.push('<');
            rest = &rest[1..];
        }
    }
    out.push(Part::Text(text + rest));
    out
}

#[derive(Clone)]
struct Inside {
    name: String,
    style: u8,
    link: String,
    kind: LineKind,
    /// Spaces and ends of lines stay
    exact: bool,
}

#[derive(Default)]
struct Page {
    out: Vec<NoteLine>,
    now: NoteLine,
    /// A new item of a list has no text yet.
    waiting: bool,
}

impl Page {
    fn flush(&mut self, always: bool, kind: LineKind) {
        while let Some(last) = self.now.spans.last_mut() {
            last.text.truncate(last.text.trim_end_matches(' ').len());
            if !last.text.is_empty() {
                break;
            }
            self.now.spans.pop();
        }
        if always || !self.now.spans.is_empty() {
            self.out.push(std::mem::take(&mut self.now));
            self.waiting = false;
        }
        if !self.waiting {
            self.now.kind = kind;
        }
    }

    fn say(&mut self, text: &str, inside: &Inside) {
        if inside.exact {
            for (n, line) in text.replace("\r\n", "\n").split('\n').enumerate() {
                if n > 0 {
                    self.flush(true, inside.kind);
                }
                add(&mut self.now.spans, &decoded(line), inside.style, &inside.link);
            }
            return;
        }
        let mut joined = String::new();
        for c in text.chars() {
            let c = if matches!(c, ' ' | '\t' | '\r' | '\n') { ' ' } else { c };
            if c != ' ' || !joined.ends_with(' ') {
                joined.push(c);
            }
        }
        let skip = joined.starts_with(' ') && self.now.spans.last().is_none_or(|s| s.text.ends_with(' '));
        add(&mut self.now.spans, &decoded(&joined[usize::from(skip)..]), inside.style, &inside.link);
    }
}

/// The lines of a formatted note of another app
pub fn note_of_page(page: &str) -> Vec<NoteLine> {
    let parts = parts(page);
    // If a page has no ends of lines of its own, those of its text are all it has.
    let exact = !parts.iter().any(|p| matches!(p, Part::Tag(name, ..) if BLOCKS.contains(&name.as_str()) && name != "body" && name != "html"));
    let mut p = Page::default();
    let mut stack = vec![Inside { name: String::new(), style: 0, link: String::new(), kind: LineKind::Text, exact }];
    let mut lists: Vec<(bool, usize)> = Vec::new(); // whether it has numbers, and the next one
    let mut skip: Option<String> = None;
    for part in parts {
        let inside = stack[stack.len() - 1].clone();
        let (name, attributes, closing) = match part {
            Part::Text(text) => {
                if skip.is_none() {
                    p.say(&text, &inside);
                }
                continue;
            }
            Part::Tag(name, attributes, closing) => (name, attributes, closing),
        };
        if let Some(what) = &skip {
            if closing && name == *what {
                skip = None;
            }
            continue;
        }
        let block = BLOCKS.contains(&name.as_str()) && name != "br";
        if !closing && ["head", "style", "script", "title"].contains(&name.as_str()) {
            skip = Some(name);
        } else if name == "br" {
            p.flush(true, inside.kind);
        } else if closing {
            if block {
                p.flush(false, inside.kind);
            }
            if name == "ul" || name == "ol" {
                lists.pop();
            }
            if name == "li" {
                p.waiting = false;
            }
            if let Some(depth) = stack.iter().rposition(|x| x.name == name) {
                stack.truncate(depth);
            }
            if !p.waiting && p.now.spans.is_empty() {
                p.now = NoteLine { kind: stack[stack.len() - 1].kind, ..Default::default() };
            }
        } else if !VOID.contains(&name.as_str()) {
            let mut new = inside.clone();
            if block {
                p.flush(false, inside.kind);
            }
            match name.as_str() {
                "ul" => lists.push((false, 1)),
                "ol" => {
                    let first = attribute(attributes, "start");
                    lists.push((true, if first.len() < 5 { first.parse().unwrap_or(1) } else { 1 }));
                }
                "b" | "strong" => new.style |= BOLD,
                "i" | "em" => new.style |= ITALIC,
                "u" | "ins" => new.style |= UNDERLINE,
                "a" => new.link = safe_address(&decoded(attribute(attributes, "href"))),
                "h1" => (new.kind, new.exact) = (LineKind::Heading, false),
                "h2" | "h3" | "h4" | "h5" | "h6" => (new.kind, new.exact) = (LineKind::Subheading, false),
                "pre" => (new.kind, new.exact) = (LineKind::Text, true),
                _ => {}
            }
            let css: String = decoded(attribute(attributes, "style")).to_lowercase().chars().filter(|c| !c.is_whitespace()).collect();
            for (what, value) in css.split(';').filter_map(|x| x.split_once(':')) {
                let value: String = value.chars().take_while(|c| c.is_ascii_lowercase() || c.is_ascii_digit()).collect();
                let mut set = |sign: u8, on: bool| new.style = if on { new.style | sign } else { new.style & !sign };
                match what {
                    "font-weight" if new.kind == LineKind::Text && !value.is_empty() => set(BOLD, ["bold", "bolder", "600", "700", "800", "900"].contains(&value.as_str())),
                    "font-style" if !value.is_empty() => set(ITALIC, value == "italic" || value == "oblique"),
                    "text-decoration" | "text-decoration-line" if value.contains("underline") && new.link.is_empty() => set(UNDERLINE, true),
                    _ => {}
                }
            }
            new.name = name;
            let kind = new.kind;
            if new.name == "li" {
                p.now = NoteLine { kind: LineKind::Bullet, level: lists.len().saturating_sub(1), ..Default::default() };
                if let Some((true, next)) = lists.last_mut() {
                    (p.now.kind, p.now.number) = (LineKind::Number, *next);
                    *next += 1;
                }
                p.waiting = true;
            } else if !p.waiting && p.now.spans.is_empty() {
                p.now = NoteLine { kind, ..Default::default() };
            }
            stack.push(new);
        }
    }
    p.flush(false, LineKind::Text);
    let mut out: Vec<NoteLine> = p.out.iter().map(tidy).map(with_links).collect();
    let full = |l: &NoteLine| !l.spans.is_empty();
    out.truncate(out.iter().rposition(full).map_or(0, |n| n + 1));
    out.drain(..out.iter().position(full).unwrap_or(0));
    out
}

fn attribute<'a>(attributes: &'a str, name: &str) -> &'a str {
    let lower = attributes.to_ascii_lowercase();
    let mut from = 0;
    while let Some(at) = lower[from..].find(name).map(|n| n + from) {
        from = at + name.len();
        let rest = attributes[from..].trim_start();
        if at > 0 && !lower[..at].ends_with(|c: char| c.is_whitespace()) || !rest.starts_with('=') {
            continue;
        }
        let value = rest[1..].trim_start();
        return match value.chars().next() {
            Some(q @ ('"' | '\'')) => value[1..].split(q).next().unwrap_or(""),
            _ => value.split(|c: char| c.is_whitespace() || matches!(c, '"' | '\'' | '>')).next().unwrap_or(""),
        };
    }
    ""
}

fn decoded(text: &str) -> String {
    let (mut out, mut rest) = (String::new(), text);
    while let Some(start) = rest.find('&') {
        out += &rest[..start];
        rest = &rest[start..];
        let found = rest[1..].find(';').filter(|n| *n <= 9).and_then(|n| {
            let name = &rest[1..n + 1];
            let sign = match name.strip_prefix('#') {
                Some(code) => {
                    let code = match code.strip_prefix(['x', 'X']) {
                        Some(hex) if (1..=7).contains(&hex.len()) => u32::from_str_radix(hex, 16).ok()?,
                        None if (1..=7).contains(&code.len()) && code.bytes().all(|b| b.is_ascii_digit()) => code.parse().ok()?,
                        _ => return None,
                    };
                    char::from_u32(code).filter(|c| *c >= ' ').map(String::from).unwrap_or_default()
                }
                None => NAMES.iter().find(|x| !name.is_empty() && x.0 == name)?.1.into(),
            };
            Some((n + 2, sign))
        });
        match found {
            Some((n, sign)) => {
                out += &sign;
                rest = &rest[n..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    (out + rest).replace('\u{a0}', " ")
}
