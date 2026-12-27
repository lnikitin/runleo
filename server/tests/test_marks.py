"""Notes with formatting: whatever is written is read again as it was meant, and no text is ever lost."""

import random
import time

import marks
from marks import JOINER, from_html, line, plain, read, span, tidy, write


def texts(note: str) -> list[tuple]:
    return [(x["kind"], x["level"], [(s["text"], s["style"], s["link"]) for s in x["spans"]]) for x in read(note)]


def test_reading():
    one = lambda note: texts(note)[0]
    assert one("**a** *b* __c__ ***d***")[2] == [("a", "b", ""), (" ", "", ""), ("b", "i", ""), (" ", "", ""), ("c", "u", ""), (" ", "", ""), ("d", "bi", "")]
    # What people write without thinking of formatting stays as it is.
    for same in ("2*3*4", "a * b * c", "**", "****", "Password: ****", "Name: ____", "snake_case_name", "a __x", r"dir C:\*.txt \\server\share", "*", "#5", "-5", "1.5 kg", "5) five", "0. zero",
                 "12345. long", "[x]", "[x](y)", "[x](javascript:alert(1))", "[](x.y)", "http://", "https:// x", "www. x", "xhttps://a.b", "a_b_c", "**a", "a**", "** a**", "", " ", "  x"):
        assert one(same) == ("text", 0, [(same, "", "")] if same else []), same
    assert one("[a](https://b.c/d) x")[2] == [("a", "", "https://b.c/d"), (" x", "", "")]
    assert one("**[a *b*](https://c.d)**")[2] == [("a ", "b", "https://c.d"), ("b", "bi", "https://c.d")]
    assert one("See https://a.b/c_(d). Or (www.e.f/g).")[2] == [("See ", "", ""), ("https://a.b/c_(d)", "", "https://a.b/c_(d)"), (". Or (", "", ""), ("www.e.f/g", "", "https://www.e.f/g"), (").", "", "")]
    assert one("**https://a.b/__c__**")[2] == [("https://a.b/__c", "b", "https://a.b/__c"), ("__", "b", "")]
    assert [x[:2] for x in texts("# a\n### b\n- c\n  * d\n\t\t• e\n   3. f\n #g\n # h")] == [
        ("h1", 0), ("h2", 0), ("bullet", 0), ("bullet", 1), ("bullet", 2), ("number", 1), ("text", 0), ("text", 0)]
    assert one(f"{JOINER}# a {JOINER}*b{JOINER}*")[2] == [("# a *b*", "", "")]
    assert plain("# A\n  - **b** [c](https://d.e)\n2. x") == "A\n  • b c\n2. x"


def test_writing():
    say = lambda *spans, **how: write([line(how.pop("kind", "text"), [span(*s) for s in spans], **how)])
    assert say(("bold ", "b"), ("x",)) == "**bold** x"
    assert say(("https://a.b", "", "https://a.b")) == "https://a.b"
    assert say(("a", "", "https://b.c/(d)")) == "[a](https://b.c/%28d%29)"
    assert say(("a", "", "javascript:x")) == "a"
    assert say(("# a",)) == f"{JOINER}# a" and say(("- a",), kind="bullet") == "- - a" and say(("  1. a",)) == f"  {JOINER}1. a"
    assert say(("*a*",)) == f"{JOINER}*a{JOINER}*"
    assert say(("2*3*4",)) == "2*3*4"
    assert say(("https://a.b",)) == f"{JOINER}https://a.b"
    assert say(("x",), kind="number", level=1, number=7) == "  7. x"


ALPHABET = ["a", "б", "1", " ", " ", "*", "**", "_", "__", "[", "]", "(", ")", "](", "# ", "- ", "1. ", "https://a.b", "www.a.b", "http", ".", ":", "\\", "🙂", "中", "\t", "•", JOINER, "\u00a0"]


def test_anything():
    r = random.Random(5)
    kept = whole = 0
    for _ in range(20000):
        spans = [span("".join(r.choices(ALPHABET, k=r.randint(0, 5))), "".join(c for c in "biu" if r.random() < .25), r.choice(["", "", "", "https://a.b", "mailto:x@y.z", "https://c.d/(e)*f_"])) for _ in range(r.randint(0, 4))]
        x = line(r.choice(marks.KINDS), spans, r.randint(0, 6), r.randint(0, 12000))
        want, note = tidy(x), write([x])
        got = read(note)
        assert len(got) == 1 and "".join(s["text"] for s in got[0]["spans"]) == "".join(s["text"] for s in want["spans"]), (x, note)
        assert (got[0]["kind"], got[0]["level"], got[0]["number"]) == (want["kind"], want["level"], want["number"]), (x, note)
        whole += 1
        kept += got[0] == want
        assert write(got) == note or read(write(got)) == got  # writing again changes nothing
        # A note as somebody types it: reading and writing keeps what is seen
        typed = "".join(r.choices(ALPHABET, k=r.randint(0, 12)))
        assert plain(write(read(typed))) == plain(typed).replace(JOINER, ""), typed
    assert kept > whole * .8  # some rare formatting inside of words cannot be said


def test_speed():
    for part in ("*a ", "**a", "[", "[a](", "http://a", "_", "__a ", "- ", JOINER, "[a]", "(", "https://a.b/)))) "):
        start = time.monotonic()
        read(part * (100_000 // len(part)))
        assert time.monotonic() - start < 4, part


def test_pages():
    see = lambda page: write(from_html(page))
    assert see("<html><head><meta charset=x>\r\n<style>b{}</style></head>\r\n<body>\r\n<div>One &amp; two</div>\r\n<div><br></div>\r\n<div><b>Bold</b> and&nbsp;<i>more</i></div></body></html>") == "One & two\n\n**Bold** and *more*"
    assert see("<h1>A</h1><h2>B</h2><p>c</p><ul><li>d<ul><li>e</li></ul></li><li><p>f</p></li></ul><ol start=\"3\"><li>g</li><li>h</li></ol>") == "# A\n## B\nc\n- d\n  - e\n- f\n3. g\n4. h"
    assert see('<p>See <a href="https://x.y/?a=1&amp;b=2">the page</a>, <a href="https://x.y">https://x.y</a> <a href="javascript:x">z</a></p>') == "See [the page](https://x.y/?a=1&b=2), https://x.y z"
    assert see('<span style="font-weight: 700">a <span style="font-weight:normal">b</span></span> <span style="font-style:italic;text-decoration: underline">c</span>') == "**a** b __*c*__".replace("__*c*__", "*__c__*")
    assert see("line one\r\nline two") == "line one\nline two" and see("<html><body>one\r\ntwo\r\n</body></html>") == "one\ntwo"
    assert see("a <b>x</b><script>alert(1)</script><!-- <b> -->\n  c<br>d < e &lt;b&gt; &#1078;&#x1F642;&bad;") == "a **x** c\nd < e <b> ж🙂&bad;"
    assert see("<pre>a\n  b</pre>") == "a\n  b" and see("<div>a</div><div>b<br></div><div>c</div>") == "a\nb\nc"
    assert see("<div># no heading</div><div>2 * 3 *4*</div>") == f"{JOINER}# no heading\n2 {JOINER}* 3 {JOINER}*4{JOINER}*"
    assert see("") == "" and see("<div><br></div>") == "" and see("<b") == "<b" and see("<ul><li>a</li><li><br></li><li>b</li></ul>") == "- a\n- \n- b"


def test_editing():
    assert see_links("See https://a.b/c, www.d.e and xhttps://f") == [("See ", ""), ("https://a.b/c", "https://a.b/c"), (", ", ""), ("www.d.e", "https://www.d.e"), (" and xhttps://f", "")]
    old = "* a\n\t- b\n**c**  \nd"
    assert marks.edited(old, read(old)) == old
    assert marks.edited(old, [*read(old), line("bullet", [span("e")])]) == old + "\n- e"


def see_links(text: str) -> list[tuple]:
    return [(s["text"], s["link"]) for s in marks.linked(line("text", [span(text)]))["spans"]]


def test_pages_of_anything():
    r = random.Random(6)
    parts = ["<b>", "</b>", "<y", "<i>", "</i>", "<u>", "</u>", "<a href='https://a.b'>", "</a>", "<ul>", "</ul>", "<ol>", "</ol>", "<li>", "</li>", "<p>", "</p>", "<div>", "</div>", "<br>", "<h1>", "</h1>", "x", "y ", " ", "*", "&amp;", "<", ">", "\n", "<pre>", "</pre>", "<span style='font-weight:bold'>", "</span>", "<!--", "-->", "- "]
    for _ in range(20000):
        page = "".join(r.choices(parts, k=r.randint(1, 14)))
        lines = from_html(page) or [line()]
        assert read(write(lines)) == lines or [x["kind"] for x in read(write(lines))] == [x["kind"] for x in lines], page
        for letter in "xy":
            if "<!--" not in page and "<x" not in page and "<y" not in page:
                assert plain(write(lines)).count(letter) == page.replace("style", "").count(letter), page
