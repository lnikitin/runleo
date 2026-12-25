//! Joining notes line by line, the same as in the other cores.

use std::collections::HashMap;

/// Lines that are the same in two texts: they start at `a` in one and at `b` in the other.
#[derive(Clone, Copy)]
struct Run {
    a: usize,
    b: usize,
    size: usize,
}

/// The longest common run, then the longest ones before and after it, and so on. The last one is empty, at the end.
fn common_runs(a: &[&str], b: &[&str]) -> Vec<Run> {
    let mut places: HashMap<&str, Vec<usize>> = HashMap::new();
    for (j, line) in b.iter().enumerate() {
        places.entry(line).or_default().push(j);
    }
    let (mut found, mut parts) = (Vec::new(), vec![(0, a.len(), 0, b.len())]);
    while let Some((a1, a2, b1, b2)) = parts.pop() {
        let mut best = Run { a: a1, b: b1, size: 0 };
        // Lengths of the runs that end with the previous line, by the line after their last one in b
        let mut lengths: HashMap<usize, usize> = HashMap::new();
        for (i, line) in a.iter().enumerate().take(a2).skip(a1) {
            let mut next = HashMap::new();
            for &j in places.get(line).into_iter().flatten().filter(|j| (b1..b2).contains(j)) {
                let n = lengths.get(&j).unwrap_or(&0) + 1;
                next.insert(j + 1, n);
                if n > best.size {
                    best = Run { a: i + 1 - n, b: j + 1 - n, size: n };
                }
            }
            lengths = next;
        }
        if best.size > 0 {
            found.push(best);
            parts.push((a1, best.a, b1, best.b));
            parts.push((best.a + best.size, a2, best.b + best.size, b2));
        }
    }
    found.sort_by_key(|r| r.a);
    let mut out: Vec<Run> = Vec::new();
    for r in found {
        match out.last_mut() {
            Some(last) if last.a + last.size == r.a && last.b + last.size == r.b => last.size += r.size,
            _ => out.push(r),
        }
    }
    out.push(Run { a: a.len(), b: b.len(), size: 0 });
    out
}

/// All lines of `part` are in `whole` in the same order: this version has been merged already.
fn is_inside(part: &[&str], whole: &[&str]) -> bool {
    let mut rest = whole.iter();
    !part.is_empty() && part.iter().all(|line| rest.any(|x| x == line))
}

/// Three-way merge by lines. Where both sides changed the same lines, both versions stay, one after the other.
pub fn merge_text(base: &str, ours: &str, theirs: &str) -> String {
    if ours == theirs || theirs == base {
        return ours.into();
    }
    if ours == base {
        return theirs.into();
    }
    let [b, x, y] = [base, ours, theirs].map(|t| t.split('\n').collect::<Vec<_>>());
    let (left, right) = (common_runs(&b, &x), common_runs(&b, &y));
    let (mut out, mut pb, mut px, mut py) = (Vec::<&str>::new(), 0, 0, 0);
    // Lines up to a common run, and then the run itself.
    let mut add = |sb: usize, sx: usize, sy: usize, size: usize| {
        let (old, mine, other) = (&b[pb..sb], &x[px..sx], &y[py..sy]);
        if other == old || is_inside(other, mine) {
            out.extend(mine);
        } else if mine == old || is_inside(mine, other) {
            out.extend(other);
        } else {
            out.extend(mine);
            out.extend(other);
        }
        out.extend(&b[sb..sb + size]);
        (pb, px, py) = (sb + size, sx + size, sy + size);
    };
    let (mut i, mut j) = (0, 0);
    while i < left.len() && j < right.len() {
        let (l, r) = (left[i], right[j]);
        let (start, end) = (l.a.max(r.a), (l.a + l.size).min(r.a + r.size));
        if start < end {
            add(start, l.b + start - l.a, r.b + start - r.a, end - start);
        }
        if l.a + l.size < r.a + r.size { i += 1 } else { j += 1 }
    }
    add(b.len(), x.len(), y.len(), 0);
    out.join("\n")
}

/// Two versions without a known origin: all lines of both.
pub fn join_text(a: &str, b: &str) -> String {
    if a.is_empty() || b.is_empty() {
        return format!("{a}{b}");
    }
    let (x, y) = (a.split('\n').collect::<Vec<_>>(), b.split('\n').collect::<Vec<_>>());
    let (mut out, mut i, mut j) = (Vec::<&str>::new(), 0, 0);
    for r in common_runs(&x, &y) {
        out.extend(&x[i..r.a]);
        out.extend(&y[j..r.b]);
        out.extend(&x[r.a..r.a + r.size]);
        (i, j) = (r.a + r.size, r.b + r.size);
    }
    out.join("\n")
}
