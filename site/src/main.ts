import { type Day, day, parts, today as thisDay, weekday } from "../../web/src/core/day.ts";
import { WEEKDAYS, anchored, every, nextDay } from "../../web/src/core/recurrence.ts";
import { FIRST, LAST, NIGHT, SCENES, clamp, clock, sceneAt } from "./scenes.ts";
import TASKS from "./tasks.json" with { type: "json" };

const still = matchMedia("(prefers-reduced-motion: reduce)"), $ = <E extends HTMLElement>(part: string, root: ParentNode = document): E => root.querySelector<E>(`[data-part="${part}"]`)!;
const today = thisDay(), WEEK = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];
const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const date = (d: Day): string => `${WEEK[weekday(d) - 1]}, ${MONTHS[parts(d).month - 1]} ${parts(d).day}`;
for (const e of document.querySelectorAll(".date")) e.textContent = date(today);

/** Lets the rows slide to where the change has put them. */
function slide(root: Element, change: () => void): void {
  const rows = [...root.querySelectorAll<HTMLElement>(".task, .completed")], was = rows.map((r) => (r.hidden ? null : r.getBoundingClientRect().top));
  change();
  if (still.matches) return;
  rows.forEach((r, i) => {
    if (r.hidden) return;
    const before = was[i], away = before === null ? null : before - r.getBoundingClientRect().top;
    if (away === null) r.animate([{ opacity: 0, transform: "scale(.96)" }, {}], { duration: 220, easing: "ease-out" });
    else if (away) r.animate([{ transform: `translateY(${away}px)` }, {}], { duration: 300, easing: "cubic-bezier(.2, .8, .2, 1)" });
  });
}

/** A list of the app with its completed tasks */
class List {
  readonly root: Element;
  told: (id: string, done: boolean) => void = () => {};
  private readonly order: string[];
  constructor(root: Element) {
    this.root = root;
    this.order = [...root.querySelectorAll<HTMLElement>(".open > li, .closed > li")].map((e) => e.dataset.id!);
    root.addEventListener("click", (e) => {
      const row = (e.target as Element).closest<HTMLElement>(".task");
      if (!row) return;
      const done = !row.classList.contains("done");
      this.set(row.dataset.id!, done);
      this.told(row.dataset.id!, done);
    });
  }

  is(id: string): boolean { return this.root.querySelector(`[data-id="${id}"]`)!.classList.contains("done"); }

  set(id: string, done: boolean): void {
    const { order } = this, row = this.root.querySelector<HTMLElement>(`[data-id="${id}"]`)!, open = this.root.querySelector(".open"), closed = this.root.querySelector(".closed"), focused = row.contains(document.activeElement);
    if (row.classList.contains("done") === done) return;
    slide(this.root, () => {
      row.classList.toggle("done", done);
      row.querySelector(".check")!.setAttribute("aria-pressed", `${done}`);
      if (!open || !closed) return;
      if (done) closed.prepend(row);
      else {
        // Back to its place
        const place = (e: Element): number => order.indexOf((e as HTMLElement).dataset.id!);
        open.insertBefore(row, [...open.children].find((e) => place(e) < place(row)) ?? null);
      }
      const n = closed.children.length, head = this.root.querySelector<HTMLElement>(".completed")!;
      head.hidden = !n;
      head.querySelector("b")!.textContent = `${n}`;
    });
    if (focused) row.querySelector<HTMLElement>(".check")!.focus({ preventScroll: true });
  }
}
const lists = (id: string): List[] => [...document.querySelectorAll(`#${id} .rows`)].map((e) => new List(e));

/* The sun carries the day with it: the landscape, the theme of the phone and what is already done. */
{
  const sky = $("sky"), sun = $("sun"), range = sun.querySelector("input")!, phone = document.querySelector<HTMLElement>("#top .phone")!, back = phone.querySelector(".back")!;
  const [list] = lists("top"), done = new Map<string, boolean>();
  let now = "";

  const show = (where: Element, name: string, shape: (portrait: boolean) => string): void => {
    let picture = where.querySelector<HTMLElement>(`[data-name="${name}"]`);
    if (!picture) {
      picture = document.createElement("picture");
      picture.dataset.name = name;
      const [tall, img] = [document.createElement("source"), new Image()];
      Object.assign(tall, { media: "(orientation: portrait)", srcset: shape(true) });
      Object.assign(img, { alt: "", src: shape(false) });
      picture.append(tall, img);
      where.append(picture);
    }
    // The old one stays below until the new one is there.
    const img = picture.querySelector("img")!;
    void img.decode().catch(() => {}).then(() => name === now && [...where.querySelectorAll<HTMLElement>("picture")].forEach((p) => p.classList.toggle("on", p === picture)));
  };
  const set = (minute: number): void => {
    const name = sceneAt(minute), p = (minute - FIRST) / (LAST - FIRST), night = minute >= NIGHT;
    range.value = `${minute}`;
    range.setAttribute("aria-valuetext", clock(minute));
    $("clock").textContent = clock(minute);
    $("who").textContent = night ? "Drag the moon" : "Drag the sun";
    sun.classList.toggle("moon", night);
    sun.style.setProperty("--p", `${p}`);
    for (const t of TASKS) {
      const is = minute >= t.done;
      if (done.get(t.id) !== is) list.set(t.id, is); // What the visitor ticks off himself stays until the sun passes it.
      done.set(t.id, is);
    }
    if (name === now) return;
    now = phone.dataset.theme = name;
    show(sky, name, (portrait) => `art/${name}_${portrait ? "tall" : "wide"}.webp`);
    show(back, name, () => `art/${name}_tall.webp`);
  };
  range.addEventListener("input", () => set(+range.value));
  // Outside it is as late as where the visitor is. ?at=17:48 shows another time.
  const asked = /^(\d\d?):(\d\d)$/.exec(new URLSearchParams(location.search).get("at") ?? ""), t = new Date();
  set(clamp(asked ? +asked[1] * 60 + +asked[2] : t.getHours() * 60 + t.getMinutes()));
  document.documentElement.classList.add("ready");
  // The other landscapes, once the page has nothing better to do
  const rest = (): void => SCENES.forEach(([, name]) => { new Image().src = `art/${name}_${matchMedia("(orientation: portrait)").matches ? "tall" : "wide"}.webp`; });
  range.addEventListener("pointerenter", rest, { once: true });
  range.addEventListener("focus", rest, { once: true });
}

/* 7:00 */
lists("morning");
{
  const root = document.querySelector("#morning .phone")!, sheet = $("suggestions", root);
  sheet.addEventListener("click", (e) => {
    const item = (e.target as Element).closest("li");
    if (!item) return;
    const next = item.nextElementSibling ?? item.previousElementSibling;
    slide(root, () => {
      item.remove();
      root.querySelector<HTMLElement>(".empty")!.hidden = true;
      root.querySelector<HTMLElement>(`.task[data-id="${item.dataset.id}"]`)!.hidden = false;
      sheet.querySelector<HTMLElement>(".enough")!.hidden = !!next;
    });
    next?.querySelector("button")!.focus({ preventScroll: true });
  });
}

/* 10:40: what Anna does on her phone is news on the other one. */
{
  const [list] = lists("together"), news = $("news"), row = (id: string) => list.root.querySelector<HTMLElement>(`[data-id="${id}"]`)!, title = (id: string) => row(id).querySelector(".title")!.textContent;
  const button = (what: string) => document.querySelector<HTMLElement>(`[data-anna="${what}"]`)!;
  const tell = (body: string): void => {
    const item = news.querySelector("li")!.cloneNode(true) as HTMLElement;
    item.querySelector("p")!.lastChild!.textContent = body;
    news.prepend(item);
    while (news.children.length > 3) news.lastElementChild!.remove();
    if (!still.matches) news.animate([{ transform: "translateY(-18px)", opacity: .3 }, {}], { duration: 260, easing: "ease-out" });
  };
  const press = (what: string, on: boolean): void => button(what).setAttribute("aria-pressed", `${on}`);
  list.told = (id, done) => {
    if (id === "money") press("finish", done);
    if (done) tell(`Completed: ${title(id)}`);
  };
  // Pressed once more, everything is as before; that is no news.
  const acts: Record<string, (on: boolean) => void> = {
    add: (on) => { slide(list.root, () => { row("plov").hidden = !on; }); if (on) tell(`New task: ${title("plov")}`); },
    give: (on) => { row("suitcase").querySelector<HTMLElement>(".face")!.hidden = !on; if (on) tell(`Assigned to you: ${title("suitcase")}`); },
    finish: (on) => { list.set("money", on); if (on) tell(`Completed: ${title("money")}`); },
  };
  for (const [what, act] of Object.entries(acts)) button(what).addEventListener("click", () => {
    const on = button(what).getAttribute("aria-pressed") !== "true";
    press(what, on);
    act(on);
  });
}

/* 12:30 */
{
  const [laptop, phone] = lists("noon"), plane = $<HTMLInputElement>("airplane"), state = $("state"), waiting = new Map<List, Map<string, boolean>>([[laptop, new Map()], [phone, new Map()]]);
  const say = (): void => {
    const n = [...waiting.values()].reduce((sum, m) => sum + m.size, 0);
    state.textContent = !plane.checked ? "Both devices are in sync." : n ? `${n} ${n === 1 ? "change is" : "changes are"} waiting for a signal.` : "The phone has no signal. Tick something off anyway.";
  };
  const send = (): void => {
    for (const [to, changes] of waiting) {
      for (const [id, done] of changes) to.set(id, done);
      changes.clear();
    }
  };
  for (const [from, to] of [[laptop, phone], [phone, laptop]]) {
    from.told = (id, done) => {
      const changes = waiting.get(to)!;
      if (to.is(id) === done) changes.delete(id);
      else changes.set(id, done);
      if (!plane.checked) setTimeout(send, 90);
      else say();
    };
  }
  plane.addEventListener("change", () => {
    document.querySelector("#noon .phone")!.classList.toggle("offline", plane.checked);
    if (!plane.checked) send();
    say();
  });
}

/* 18:10 */
{
  const rules = { two: [every("weekly", 2), "Every 2 weeks"], weekdays: [WEEKDAYS, "Weekdays"], last: [{ ...every("monthly"), day: 31 }, "Monthly"], year: [every("yearly"), "Yearly"] } as const;
  const show = (): void => {
    const [rule, name] = rules[document.querySelector<HTMLInputElement>("[name=rule]:checked")!.value as keyof typeof rules], fixed = anchored(rule, today), days: Day[] = [];
    // The last day of this month still counts, if it is not over.
    for (let d = rule.day === 31 ? day(parts(today).year, parts(today).month, 0) : today; days.length < 3;) days.push(d = nextDay(fixed, d, today + 1));
    $("rule").textContent = name;
    $("dates").textContent = `Next: ${days.map((d) => `${WEEK[weekday(d) - 1].slice(0, 3)} ${MONTHS[parts(d).month - 1].slice(0, 3)} ${parts(d).day}${name === "Yearly" ? ` ${parts(d).year}` : ""}`).join(", ")}`;
  };
  document.querySelector("#evening fieldset")!.addEventListener("change", show);
  show();
}

/* 23:45 */
lists("night");
document.querySelector("#night fieldset")!.addEventListener("change", (e) => {
  const server = (e.target as HTMLInputElement).value === "server", root = document.querySelector("#night .phone")!;
  $("server").hidden = !server;
  root.querySelector(".screen")!.toggleAttribute("inert", server);
});

// The button for this computer or phone stands out.
const agent = navigator.userAgent, os = /Android/.test(agent) ? "Android" : /iPhone|iPad/.test(agent) ? "iPhone" : /Mac/.test(agent) ? "Mac" : /Windows/.test(agent) ? "Windows" : "";
const own = document.querySelector<HTMLElement>(`[data-os="${os}"]`);
if (own) {
  own.textContent = `Get it for ${os}`;
  own.parentElement!.prepend(own);
}
