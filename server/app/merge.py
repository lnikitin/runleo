"""How two versions of a row become one.

Every field has its own time of the last change, a stamp in milliseconds. For each field the later value wins, so two
devices that changed different fields of a task both keep their edits. The result does not depend on the order in which
the versions arrive or on how many times they do, and that is why a repeated or late request can do no harm.

The apps have the same rules: ios/Core, android/app/src/main/kotlin/…/core. tests/rules.json checks that they agree.
"""

from __future__ import annotations

from difflib import SequenceMatcher
from typing import Any

Values = dict[str, Any]
Stamps = dict[str, int]

# A task that was deleted on one device and edited later on another comes back. Moving it in a list is not such an edit.
SILENT = {"deleted", "position", "created_at"}
# The texts of deleted rows do not stay on the server. If such a row comes back, it takes them from the device.
TEXTS = ("title", "name", "note")


def _order(value: Any) -> tuple:
    """Any fixed order will do for two values with the same stamp. An empty text loses to a real one."""
    return (0,) if value is None else (1, value)


def merge(a: tuple[Values, Stamps], b: tuple[Values, Stamps]) -> tuple[Values, Stamps]:
    values, stamps = {}, {}
    for f in a[0]:
        winner = max(a, b, key=lambda v: (v[1][f], _order(v[0][f])))
        values[f], stamps[f] = winner[0][f], winner[1][f]
    edited = max(stamps[f] for f in stamps if f not in SILENT)
    if values["deleted"] and edited > stamps["deleted"]:
        values["deleted"], stamps["deleted"] = 0, edited
    if not values["deleted"]:
        for gone, there in ((a, b), (b, a)):
            for f in TEXTS:
                if gone[0]["deleted"] and f in values and not values[f] and not gone[0][f] and there[0][f]:
                    values[f] = there[0][f]
                    stamps[f] += stamps[f] > there[1][f]
    return values, stamps


def merge_text(base: str, ours: str, theirs: str) -> str:
    """Three-way merge by lines. Where both sides changed the same lines, both versions stay, one after the other."""
    if ours == theirs or theirs == base:
        return ours
    if ours == base:
        return theirs
    b, x, y = base.split("\n"), ours.split("\n"), theirs.split("\n")
    # Runs of lines that are the same in all three texts: (start in base, in ours, in theirs, length).
    common, left, right = [], *(list(SequenceMatcher(None, b, t, False).get_matching_blocks()) for t in (x, y))
    i = j = 0
    while i < len(left) and j < len(right):
        (b1, x1, n1), (b2, y1, n2) = left[i], right[j]
        start, end = max(b1, b2), min(b1 + n1, b2 + n2)
        if start < end:
            common.append((start, x1 + start - b1, y1 + start - b2, end - start))
        if b1 + n1 < b2 + n2:
            i += 1
        else:
            j += 1
    out: list[str] = []
    pb = px = py = 0
    for sb, sx, sy, n in [*common, (len(b), len(x), len(y), 0)]:
        old, mine, other = b[pb:sb], x[px:sx], y[py:sy]
        if other == old or _inside(other, mine):
            out += mine
        elif mine == old or _inside(mine, other):
            out += other
        else:
            out += mine + other
        out += b[sb:sb + n]
        pb, px, py = sb + n, sx + n, sy + n
    return "\n".join(out)


def join_text(a: str, b: str) -> str:
    """Two versions without a common origin: all lines of both."""
    if not a or not b:
        return a or b
    x, y = a.split("\n"), b.split("\n")
    out: list[str] = []
    for _, i1, i2, j1, j2 in SequenceMatcher(None, x, y, False).get_opcodes():
        out += x[i1:i2] + (y[j1:j2] if x[i1:i2] != y[j1:j2] else [])
    return "\n".join(out)


def _inside(part: list[str], whole: list[str]) -> bool:
    """All lines of [part] are in [whole] in the same order: this version has been merged already."""
    rest = iter(whole)
    return bool(part) and all(line in rest for line in part)
