/** Joining notes line by line, the same as in the other cores. */

/** Lines that are the same in two texts: they start at `a` in one and at `b` in the other. */
interface Run { a: number; b: number; size: number }

/** The longest common run, then the longest ones before and after it, and so on. The last one is empty, at the end. */
function commonRuns(a: string[], b: string[]): Run[] {
  const places = new Map<string, number[]>();
  b.forEach((line, j) => (places.get(line) ?? places.set(line, []).get(line)!).push(j));
  const found: Run[] = [], parts = [[0, a.length, 0, b.length]];
  for (let part = parts.pop(); part; part = parts.pop()) {
    const [a1, a2, b1, b2] = part;
    let best: Run = { a: a1, b: b1, size: 0 };
    // Lengths of the runs that end with the previous line, by the line after their last one in b
    let lengths = new Map<number, number>();
    for (let i = a1; i < a2; i++) {
      const next = new Map<number, number>();
      for (const j of places.get(a[i]) ?? []) {
        if (j < b1 || j >= b2) continue;
        const n = (lengths.get(j) ?? 0) + 1;
        next.set(j + 1, n);
        if (n > best.size) best = { a: i + 1 - n, b: j + 1 - n, size: n };
      }
      lengths = next;
    }
    if (best.size) {
      found.push(best);
      parts.push([a1, best.a, b1, best.b], [best.a + best.size, a2, best.b + best.size, b2]);
    }
  }
  const out: Run[] = [];
  for (const r of found.sort((x, y) => x.a - y.a)) {
    const last = out.at(-1);
    if (last && last.a + last.size === r.a && last.b + last.size === r.b) last.size += r.size;
    else out.push(r);
  }
  return [...out, { a: a.length, b: b.length, size: 0 }];
}

/** All lines of `part` are in `whole` in the same order: this version has been merged already. */
function isInside(part: string[], whole: string[]): boolean {
  let from = 0;
  return part.length > 0 && part.every((line) => (from = whole.indexOf(line, from) + 1) > 0);
}

/** Three-way merge by lines. Where both sides changed the same lines, both versions stay, one after the other. */
export function mergeText(base: string, ours: string, theirs: string): string {
  if (ours === theirs || theirs === base) return ours;
  if (ours === base) return theirs;
  const [b, x, y] = [base, ours, theirs].map((t) => t.split("\n")), left = commonRuns(b, x), right = commonRuns(b, y), out: string[] = [];
  let [pb, px, py] = [0, 0, 0];
  // Lines up to a common run, and then the run itself.
  const add = (sb: number, sx: number, sy: number, size: number): void => {
    const old = b.slice(pb, sb), mine = x.slice(px, sx), other = y.slice(py, sy), same = (p: string[]): boolean => p.length === old.length && p.every((l, i) => l === old[i]);
    if (same(other) || isInside(other, mine)) out.push(...mine);
    else if (same(mine) || isInside(mine, other)) out.push(...other);
    else out.push(...mine, ...other);
    out.push(...b.slice(sb, sb + size));
    [pb, px, py] = [sb + size, sx + size, sy + size];
  };
  for (let i = 0, j = 0; i < left.length && j < right.length; ) {
    const l = left[i], r = right[j], start = Math.max(l.a, r.a), end = Math.min(l.a + l.size, r.a + r.size);
    if (start < end) add(start, l.b + start - l.a, r.b + start - r.a, end - start);
    if (l.a + l.size < r.a + r.size) i++;
    else j++;
  }
  add(b.length, x.length, y.length, 0);
  return out.join("\n");
}

/** Two versions without a known origin: all lines of both. */
export function joinText(a: string, b: string): string {
  if (!a || !b) return a + b;
  const x = a.split("\n"), y = b.split("\n"), out: string[] = [];
  let [i, j] = [0, 0];
  for (const r of commonRuns(x, y)) {
    out.push(...x.slice(i, r.a), ...y.slice(j, r.b), ...x.slice(r.a, r.a + r.size));
    [i, j] = [r.a + r.size, r.b + r.size];
  }
  return out.join("\n");
}
