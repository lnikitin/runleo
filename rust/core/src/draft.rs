//! A note while it is edited: the text as the user sees it, with bullets and numbers, and how its characters look.
//! The same as NoteDraft.kt. Places are counted in UTF-16 units, as the text fields of Windows do.

use crate::marks::bare_address;
use crate::{BOLD, ITALIC, LineKind, NoteLine, Span, UNDERLINE, edited_note, read_note, with_links};
use std::ops::Range;

/// How a character looks. `kind` is that of its whole line: text or a heading.
#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub struct Ink {
    pub style: u8,
    pub link: String,
    pub kind: LineKind,
}

#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub struct NoteDraft {
    units: Vec<u16>,
    inks: Vec<Ink>,
    /// The selection
    pub from: usize,
    pub to: usize,
}

const END: u16 = 10;
const BLANK: u16 = 32;
const BULLET: u16 = 0x2022;

/// The bullet or the number at the beginning of a line. The number of a bullet is 0.
struct Prefix {
    length: usize,
    level: usize,
    number: usize,
}

fn string(units: &[u16]) -> String {
    String::from_utf16_lossy(units)
}

fn units(text: &str) -> Vec<u16> {
    text.encode_utf16().collect()
}

impl NoteDraft {
    pub fn new(note: &str) -> NoteDraft {
        let mut d = NoteDraft::default();
        for (i, line) in read_note(note).into_iter().enumerate() {
            let kind = if matches!(line.kind, LineKind::Heading | LineKind::Subheading) { line.kind } else { LineKind::Text };
            if i > 0 {
                d.put("\n", &Ink::default());
            }
            d.put(&line.prefix(), &Ink::default());
            for s in line.spans {
                // It is a link as long as it is an address.
                let bare = s.link == s.text || s.text.starts_with("www.") && s.link == format!("https://{}", s.text);
                d.put(&s.text, &Ink { style: s.style, link: if bare { String::new() } else { s.link }, kind });
            }
        }
        (d.from, d.to) = (d.units.len(), d.units.len());
        d.settle();
        d
    }

    fn put(&mut self, text: &str, ink: &Ink) {
        self.units.extend(text.encode_utf16());
        self.inks.resize(self.units.len(), ink.clone());
    }

    pub fn text(&self) -> String {
        string(&self.units)
    }

    pub fn len(&self) -> usize {
        self.units.len()
    }

    pub fn is_empty(&self) -> bool {
        self.units.is_empty()
    }

    /// Characters that look the same, with their places
    pub fn stretches(&self) -> Vec<(Range<usize>, &Ink)> {
        let mut out: Vec<(Range<usize>, &Ink)> = Vec::new();
        for (i, ink) in self.inks.iter().enumerate() {
            match out.last_mut() {
                Some((range, last)) if *last == ink => range.end = i + 1,
                _ => out.push((i..i + 1, ink)),
            }
        }
        out
    }

    /// Where addresses stand in the text: they are links by themselves.
    pub fn addresses(&self) -> Vec<Range<usize>> {
        let (chars, mut out, mut i, mut at): (Vec<char>, _, _, _) = (self.text().chars().collect(), Vec::new(), 0, 0);
        while i < chars.len() {
            let n = bare_address(&chars, i).unwrap_or(0);
            let width: usize = chars[i..i + n.max(1)].iter().map(|c| c.len_utf16()).sum();
            if n > 0 {
                out.push(at..at + width);
            }
            (i, at) = (i + n.max(1), at + width);
        }
        out
    }

    fn line_start(&self, i: usize) -> usize {
        self.units[..i].iter().rposition(|u| *u == END).map_or(0, |x| x + 1)
    }

    fn line_end(&self, i: usize) -> usize {
        self.units[i..].iter().position(|u| *u == END).map_or(self.len(), |x| i + x)
    }

    /// The beginnings of the lines that are at least partly chosen
    fn chosen(&self) -> Vec<usize> {
        let (mut out, mut i) = (Vec::new(), self.line_start(self.from));
        loop {
            out.push(i);
            i = self.line_end(i) + 1;
            if i > self.from.max(self.to.saturating_sub(1)) {
                return out;
            }
        }
    }

    fn prefix(&self, start: usize, end: usize) -> Option<Prefix> {
        let line = &self.units[start..end];
        let spaces = line.iter().take_while(|u| **u == BLANK).count();
        let rest = &line[spaces..];
        if spaces % 2 != 0 || spaces > 10 {
            return None;
        }
        if rest.first() == Some(&BULLET) {
            return (rest.get(1) == Some(&BLANK)).then_some(Prefix { length: spaces + 2, level: spaces / 2, number: 0 });
        }
        let digits = rest.iter().take(4).take_while(|u| (48..58).contains(*u)).count();
        let number = rest[..digits].iter().fold(0, |n, u| n * 10 + usize::from(*u) - 48);
        let good = digits > 0 && rest[0] != 48 && rest.get(digits) == Some(&46) && rest.get(digits + 1) == Some(&BLANK);
        good.then_some(Prefix { length: spaces + digits + 2, level: spaces / 2, number })
    }

    // What the user types

    /// The field has `new` in it. What is typed looks like the text before it, or as `typing` says.
    pub fn type_text(&mut self, new: &str, from: usize, to: usize, typing: Option<u8>) {
        let new = units(new);
        let old = self.clone();
        (self.from, self.to) = (from.min(new.len()), to.min(new.len()));
        if new == self.units {
            return;
        }
        // The end of what has changed is where the cursor is.
        let tail = (new.len() - self.to).min(old.len());
        let after = new.iter().rev().zip(old.units.iter().rev()).take(tail).take_while(|(a, b)| a == b).count();
        let before = new.iter().zip(&old.units).take(new.len().min(old.len()) - after).take_while(|(a, b)| a == b).count();
        let (added, gone) = (new[before..new.len() - after].to_vec(), old.len() - after - before);
        let left = (before > 0 && old.units[before - 1] != END).then(|| old.inks[before - 1].clone());
        let right = old.inks.get(before + gone).cloned();
        let mut ink = left.clone().or_else(|| right.clone()).unwrap_or_default();
        ink.style = typing.unwrap_or(left.as_ref().map_or(0, |x| x.style));
        ink.link = left.as_ref().filter(|x| right.as_ref().is_some_and(|y| x.link == y.link)).map(|x| x.link.clone()).unwrap_or_default();
        self.units = new;
        self.inks.splice(before..before + gone, vec![ink; added.len()]);
        if added == [END] && gone == 0 {
            self.go_on(before);
        } else if gone == 1 && added.is_empty() {
            // Deleting the space after a bullet deletes the bullet.
            let start = self.line_start(before);
            if old.prefix(start, old.line_end(start)).is_some_and(|p| before == start + p.length - 1) {
                self.replace(start..before, "");
            }
        } else if added == [BLANK] && gone == 0 {
            let line = string(&self.units[self.line_start(before)..before]);
            if matches!(line.trim_matches(' '), "-" | "*") {
                self.replace(before - 1..before, "•");
            }
        }
        self.settle();
    }

    /// After the end of an item comes the next one, and after an empty one the list is over.
    fn go_on(&mut self, at: usize) {
        let start = self.line_start(at);
        let Some(prefix) = self.prefix(start, at) else { return };
        if prefix.length == at - start {
            return self.replace(start..at + 1, "");
        }
        let sign = if prefix.number == 0 { "• ".into() } else { format!("{}. ", prefix.number + 1) };
        self.replace(at + 1..at + 1, &("  ".repeat(prefix.level) + &sign));
    }

    fn replace(&mut self, range: Range<usize>, new: &str) {
        let ink = Ink { kind: self.inks.get(range.start).map_or(LineKind::Text, |x| x.kind), ..Ink::default() };
        let new = units(new);
        let moved = |i: usize| if i >= range.end { i + new.len() - range.len() } else { i.min(range.start + new.len()) };
        (self.from, self.to) = (moved(self.from), moved(self.to));
        self.inks.splice(range.clone(), vec![ink; new.len()]);
        self.units.splice(range, new);
    }

    /// The place is in the middle of a character of two units, like an emoji.
    fn is_inside(&self, i: usize) -> bool {
        i > 0 && i < self.len() && (0xDC00..0xE000).contains(&self.units[i]) && (0xD800..0xDC00).contains(&self.units[i - 1])
    }

    /// A line is a heading as a whole, and there are neither headings in lists nor formatted bullets.
    fn settle(&mut self) {
        let mut start = 0;
        while start < self.len() {
            let end = self.line_end(start);
            let prefix = self.prefix(start, end).map_or(0, |p| p.length);
            let kind = if prefix > 0 || start == end { LineKind::Text } else { self.inks[start].kind };
            for i in start..(end + 1).min(self.len()) {
                if self.is_inside(i) {
                    self.inks[i] = self.inks[i - 1].clone();
                } else if i < start + prefix || i == end {
                    self.inks[i] = Ink { kind, ..Ink::default() };
                } else {
                    self.inks[i].kind = kind;
                }
            }
            start = end + 1;
        }
    }

    // The buttons

    /// All that is chosen has this style.
    pub fn has(&self, style: u8) -> bool {
        self.from < self.to && (self.from..self.to).all(|i| self.units[i] == END || self.inks[i].style & style != 0)
    }

    /// How what is typed here will look, if nothing else is said
    pub fn style(&self) -> u8 {
        if self.from < self.to {
            return [BOLD, ITALIC, UNDERLINE].into_iter().filter(|x| self.has(*x)).sum();
        }
        if self.from > 0 && self.units[self.from - 1] != END { self.inks[self.from - 1].style } else { 0 }
    }

    pub fn kind(&self) -> LineKind {
        let start = self.line_start(self.from);
        if self.from >= self.len() || self.line_end(self.from) == start { LineKind::Text } else { self.inks[start].kind }
    }

    /// The kind of list where the cursor is
    pub fn list(&self) -> Option<LineKind> {
        let start = self.line_start(self.from);
        self.prefix(start, self.line_end(start)).map(|p| if p.number == 0 { LineKind::Bullet } else { LineKind::Number })
    }

    pub fn toggle(&mut self, style: u8) {
        let on = self.has(style);
        for ink in &mut self.inks[self.from..self.to] {
            ink.style = if on { ink.style & !style } else { ink.style | style };
        }
        self.settle();
    }

    /// The link where the cursor is: its place and its address
    fn around(&self) -> Option<(Range<usize>, String)> {
        let linked = |i: usize| self.inks.get(i).is_some_and(|x| !x.link.is_empty());
        let Some(at) = [Some(self.from), self.from.checked_sub(1)].into_iter().flatten().find(|i| linked(*i)) else {
            return self.addresses().into_iter().find(|r| r.start <= self.from && self.from <= r.end).map(|r| (r.clone(), string(&self.units[r])));
        };
        let link = &self.inks[at].link;
        let start = self.inks[..at].iter().rposition(|x| x.link != *link).map_or(0, |x| x + 1);
        let end = self.inks[at..].iter().position(|x| x.link != *link).map_or(self.len(), |x| at + x);
        Some((start..end, link.clone()))
    }

    pub fn link(&self) -> String {
        if self.from < self.to { self.inks[self.from].link.clone() } else { self.around().map(|x| x.1).unwrap_or_default() }
    }

    /// What is chosen, or the link where the cursor is, gets this address. If there is neither, the address itself is written.
    pub fn set_link(&mut self, address: &str) {
        let range = if self.from < self.to { Some(self.from..self.to) } else { self.around().map(|x| x.0) };
        let Some(range) = range else {
            let (left, right, at) = (string(&self.units[..self.from]), string(&self.units[self.from..]), self.from + units(address).len());
            return self.type_text(&(left + address + &right), at, at, None);
        };
        for ink in &mut self.inks[range] {
            ink.link = address.into();
        }
        self.settle();
    }

    /// Text, a heading or a smaller one
    pub fn become_kind(&mut self, kind: LineKind) {
        if kind != LineKind::Text {
            self.toggle_list(None);
        }
        for start in self.chosen() {
            let end = (self.line_end(start) + 1).min(self.len());
            for ink in &mut self.inks[start..end] {
                ink.kind = kind;
            }
        }
        self.settle();
    }

    /// Makes a list of the chosen lines, or none if they are such a list already.
    pub fn toggle_list(&mut self, kind: Option<LineKind>) {
        let new = kind.filter(|_| kind != self.list());
        for (n, start) in self.chosen().into_iter().enumerate().rev() {
            let prefix = self.prefix(start, self.line_end(start));
            let (length, level) = prefix.map_or((0, 0), |p| (p.length, p.level));
            let sign = match new {
                Some(LineKind::Bullet) => "  ".repeat(level) + "• ",
                Some(LineKind::Number) => "  ".repeat(level) + &format!("{}. ", n + 1),
                _ => String::new(),
            };
            self.replace(start..start + length, &sign);
        }
        self.settle();
    }

    // The note

    /// The same draft of a note that has become `note` on another device. The cursor stays where it is.
    pub fn follow(&mut self, note: &str) {
        let mut new = NoteDraft::new(note);
        let same = self.units.iter().zip(&new.units).take_while(|(a, b)| a == b).count();
        let tail = self.units.iter().rev().zip(new.units.iter().rev()).take_while(|(a, b)| a == b).count();
        let moved = |i: usize| {
            let i = if i <= same { i } else if self.len() - i <= tail { (new.len() - (self.len() - i)).max(same) } else { same.min(new.len()) };
            if new.is_inside(i) { i - 1 } else { i }
        };
        let from = moved(self.from);
        (new.from, new.to) = (from, from.max(moved(self.to)));
        *self = new;
    }

    pub fn lines(&self) -> Vec<NoteLine> {
        let (mut out, mut start) = (Vec::new(), 0);
        while start <= self.len() {
            let end = self.line_end(start);
            let prefix = self.prefix(start, end);
            let (mut spans, mut i) = (Vec::new(), start + prefix.as_ref().map_or(0, |p| p.length));
            while i < end {
                let ink = &self.inks[i];
                let next = self.inks[i..end].iter().position(|x| x != ink).map_or(end, |x| i + x);
                spans.push(Span { text: string(&self.units[i..next]), style: ink.style, link: ink.link.clone() });
                i = next;
            }
            let mut line = NoteLine { kind: if start == end { LineKind::Text } else { self.inks[start].kind }, spans, ..NoteLine::default() };
            if let Some(p) = prefix {
                (line.kind, line.level, line.number) = (if p.number == 0 { LineKind::Bullet } else { LineKind::Number }, p.level, p.number);
            }
            out.push(with_links(line));
            start = end + 1;
        }
        out
    }

    /// The note that this draft of `note` has become. A note that nobody has touched stays exactly as it was.
    pub fn note(&self, note: &str) -> String {
        let old = NoteDraft::new(note);
        if self.units == old.units && self.inks == old.inks { note.into() } else { edited_note(note, &self.lines()) }
    }
}
