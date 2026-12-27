/** The landing page as HTML. It is complete without scripts; main.ts makes the lists and the sun work. */

import SEALED from "./sealed.json" with { type: "json" };
import { art, icon, laptop, list, phone, task, tasks, text } from "./parts.ts";

export interface Links { site: string; web: string; server: string; source: string; windows: string; android: string; mac: string; iphone: string }

const by = (...ids: string[]) => ids.map((id) => tasks.find((t) => t.id === id)!);
const NAMES = [["mountains", "Mountains"], ["ocean", "Ocean"], ["forest", "Forest"], ["autumn", "Autumn"], ["desert", "Desert"], ["space", "Space"], ["uzbekistan", "Uzbekistan"], ["philippines", "Philippines"]];

const scene = (id: string, theme: string, time: string, title: string, words: string, tool: string, picture: string): string => `
<section class="scene ${id}" id="${id}">
<div class="sky">${art(theme)}</div>
<div class="wide row">
<div class="words"><p class="time"><time>${time}</time></p><h2>${title}</h2><p>${words}</p>${tool}</div>
<div class="things">${picture}</div>
</div>
</section>`;

const suggestions = `<div class="sheet" data-part="suggestions"><strong>Suggestions</strong><ul>${by("tickets", "rent", "slides", "parents").map((t) => `<li data-id="${t.id}">
<button type="button" class="take"><span>${text(t.title)}<small>${text(t.id === "tickets" ? "Trip to Tashkent" : t.id === "parents" ? "Tasks" : t.about.at(-1) === "note:" ? "Home, today" : "Work, today")}</small></span>${icon("add")}</button></li>`).join("")}</ul>
<p class="enough" hidden>That is plenty for one day.</p></div>`;
const morning = `<div class="empty"><strong>Plan your day</strong><span>Add the tasks you want to work on today. Tomorrow the list starts fresh.</span></div>
<ul class="open">${by("tickets", "rent", "slides", "parents").map((t) => task(t, false, true)).join("")}</ul>`;

const steps: [string, boolean][] = [["The ficus in the kitchen", true], ["Balcony, before the sun gets there", false], ["Turn the orchid towards the light", false]];
const details = `<div class="details">
<div class="head"><span class="ring"></span><strong>Water the plants</strong>${icon("star-on")}</div>
<ul>${steps.map(([s, done]) => `<li class="${done ? "done" : ""}"><span class="ring">${icon("done", 12)}</span><span>${s}</span></li>`).join("")}</ul>
<p class="next">${icon("add")}Next step</p>
<div class="options"><p>${icon("my-day")}Added to My Day</p></div>
<div class="options"><p>${icon("reminder")}18:10</p><p>${icon("calendar")}Due: Today</p><p>${icon("repeat")}<span data-part="rule">Every 2 weeks</span></p><p class="plain">${icon("list")}Home</p></div>
<p class="note">Half a glass each. The cactus gets nothing until spring.</p><p class="foot">Created yesterday${icon("delete")}</p></div>`;
const RULES = [["two", "Every second week"], ["weekdays", "On weekdays"], ["last", "On the last day of the month"], ["year", "Once a year"]];
const repeat = `<fieldset class="chips"><legend>When should this one come back?</legend>${RULES.map(([id, name], i) => `<label><input type="radio" name="rule" value="${id}"${i ? "" : " checked"}><span>${name}</span></label>`).join("")}</fieldset>
<p class="answer" data-part="dates" aria-live="polite"></p>`;

const night = by("slides", "parents", "rent", "tickets", "doctor", "plants"), row = (id: string) => SEALED.rows[tasks.findIndex((t) => t.id === id)];
const server = `<div class="server" data-part="server" hidden><p>What the server has of this list</p><ol>${night.map((t) => `<li><b>${row(t.id).id}</b><span>${row(t.id).data}</span></li>`).join("")}</ol></div>`;
const look = `<fieldset class="chips"><legend>Look at the same list</legend>
<label><input type="radio" name="eyes" value="you" checked><span>With your eyes</span></label><label><input type="radio" name="eyes" value="server"><span>With the eyes of our server</span></label></fieldset>
<div class="code"><p>Your key is a recovery code that only you have. Keep it safe: without it nobody can bring your tasks back, not even us.</p>
<p class="letters" role="img" aria-label="An example of a recovery code">${SEALED.code.split("-").map((x) => `<span>${x}</span>`).join("")}</p></div>`;

const airplane = `<label class="switch"><input type="checkbox" role="switch" data-part="airplane"><i></i><span>Airplane mode on the phone</span></label>
<p class="answer" data-part="state" aria-live="polite">Both devices are in sync.</p>`;

export function page(links: Links, files: { css: string; js: string; font: string }): string {
  const get = ([["Windows", links.windows], ["Android", links.android], ["Mac", links.mac], ["iPhone", links.iphone]] as const).filter(([, to]) => to), soon = [links.mac ? "" : "Mac", links.iphone ? "" : "iPhone"].filter(Boolean);
  const about = "A to-do list with a view: on Windows, Mac, Android, iPhone and in the browser. Always in sync, end-to-end encrypted, free and open source. Brings your lists over from Microsoft To Do.";
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width">
<title>Asterleo: a to-do list with a view</title>
<meta name="description" content="${about}">
<meta name="theme-color" content="#0f2d4a">
<link rel="canonical" href="${links.site}/">
<meta property="og:type" content="website">
<meta property="og:url" content="${links.site}/">
<meta property="og:title" content="Asterleo: a to-do list with a view">
<meta property="og:description" content="Always in sync, and readable only by you. Free and open source.">
<meta property="og:image" content="${links.site}/card.jpg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="The words “A to-do list with a view” over a sunset at sea, next to a phone with the list of a day">
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="icon.png" sizes="192x192">
<link rel="apple-touch-icon" href="icon.png">
<link rel="preload" href="${files.font}" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="${files.css}">
<script type="module" src="${files.js}"></script>
</head>
<body>
<a class="skip" href="#morning">Skip to the content</a>
<header class="hero" id="top">
<div class="sky" data-part="sky"><noscript>${art("philippines", false)}</noscript></div>
<nav class="wide" aria-label="Main">
<a class="name" href="#top"><img src="icon.png" alt="" width="44" height="44">Asterleo</a>
<a class="far" href="#morning">The app</a><a class="far" href="#night">Privacy</a><a class="far" href="#move">Moving from To Do</a>
<a class="button small" href="#get">Get Asterleo</a>
</nav>
<div class="wide row">
<div class="words"><h1>A to‑do list with a view</h1>
<p>Asterleo keeps your day on your phone, your computer and in the browser. Always in sync, and readable only by you.</p>
<p class="buttons"><a class="button" href="#get">Get it free</a><a class="button clear" href="${links.web}">Open in the browser</a></p></div>
<div class="things">${phone("", list(tasks.toReversed()))}</div>
<div class="sun" data-part="sun"><label for="sun"><span data-part="who">Drag the sun</span><output for="sun" data-part="clock">17:48</output></label>
<div class="path"><svg viewBox="0 0 100 40" preserveAspectRatio="none" aria-hidden="true"><path d="M0 40Q50 -40 100 40"/></svg><i class="disc"></i><input id="sun" type="range" min="360" max="1440" step="2" value="1068"></div></div>
</div>
</header>
<main>
${scene("morning", "mountains", "7:00", "Start with nothing on your plate", "My Day is empty every morning. Pick what matters from your lists, or take a suggestion. Go on, add a few.", "", phone("mountains", morning, suggestions, "My Day with suggestions in Asterleo on a phone"))}
${scene("noon", "ocean", "12:30", "Say it once, see it everywhere", "Tick a task off on the phone, and it is crossed out on the laptop. No signal? Keep going, it catches up later.", airplane, `<div class="pair">${laptop("ocean", list(by("parents", "slides", "rent", "tickets"), by("doctor", "plants")))}${phone("ocean", list(by("parents", "slides", "rent", "tickets"), by("doctor", "plants")))}</div>`)}
${scene("evening", "desert", "18:10", "Reminded, repeated, remembered", "Steps, notes, due dates, reminders and repeats: a task keeps all it needs, and comes back when it should.", repeat, `<div class="phone" role="group" aria-label="A task with steps, a reminder and a note in Asterleo on a phone">${details}</div>`)}
${scene("night", "city", "23:45", "Lights out. Nobody reads your list", "Every task is encrypted on your device before it leaves. The server cannot open it, and neither can we.", look, phone("city", list([], night), server))}

<section class="seats">
<div class="wide"><div class="pair-of-words"><h2>Pick your window seat</h2><p>Ten landscapes, sixteen colors or your own photo. A different one for every list, if you like.</p></div>
<ul>${NAMES.map(([id, name]) => `<li><figure><span class="window"><img src="art/${id}_tall.webp" alt="" loading="lazy" width="1080" height="2160"></span><figcaption>${name}</figcaption></figure></li>`).join("")}</ul></div>
</section>

<section class="move" id="move">
<div class="wide"><div class="words"><h2>Microsoft To&nbsp;Do closes on June&nbsp;30,&nbsp;2027</h2>
<p>Sign in and press Import. Lists, tasks, steps, notes, files, dates, reminders and repeats come with you, and your old account stays as it was. You can import again later: nothing doubles.</p>
<p>Lists that you share there are private here at first: send a new link, and everybody is back. A task can hold up to 50 MB of files, encrypted like everything else.</p>
<p>On Windows and Mac, Claude and ChatGPT can work with the lists that you allow, through a connector on your own computer.</p></div>
<img src="desk.webp" srcset="desk-small.webp 1000w, desk.webp 1800w" sizes="(min-width: 960px) 620px, 92vw" alt="Asterleo on a computer: lists on the left, My Day over an autumn landscape, a task with steps, a due date and a note on the right" loading="lazy" width="1800" height="1132"></div>
</section>

<section class="get" id="get">
<div class="sky">${art("space")}</div>
<div class="wide"><h2>See you tomorrow at seven</h2>
<p>Free, open source, no ads and no tracking. In English, Russian and Uzbek.</p>
<p class="buttons">${get.map(([name, to]) => `<a class="button" data-os="${name}" href="${text(to)}">${name}</a>`).join("")}<a class="button clear" href="${links.web}">Browser</a></p>
${soon.length ? `<p class="soon">${soon.join(" and ")}: coming to the App Store.</p>` : ""}</div>
<footer class="wide"><p>Asterleo is not affiliated with Microsoft. Microsoft To Do is a trademark of Microsoft.</p>
<p><a href="${links.server}/privacy">Privacy</a><a href="${links.server}/terms">Terms</a><a href="${links.source}/blob/main/SECURITY.md">Security</a><a href="${links.source}">Source code</a><a href="${links.source}#1-server">Your own server</a></p></footer>
</section>
</main>
</body>
</html>
`;
}

