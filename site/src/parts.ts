/** The pieces of the app that the page shows. They look like the web version, with its icons and its colors. */

import { ICONS } from "../../web/src/icons.ts";
import TASKS from "./tasks.json" with { type: "json" };

/** `who` is the letter of the member that a task of a shared list is assigned to. A star before it: not yet. */
export interface Sample { id: string; title: string; about: string[]; done: number; star?: boolean; who?: string }
export const tasks: Sample[] = TASKS;

export const text = (s: string): string => s.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll('"', "&quot;");
export const icon = (name: keyof typeof ICONS, size = 20): string =>
  `<svg class="i" viewBox="${name === "done" ? "0 0 12 12" : "0 0 20 20"}" data-size="${size}" aria-hidden="true"><path d="${ICONS[name]}"/></svg>`;

const about = (parts: string[]): string => parts.map((p) => {
  const [kind, value] = p.includes(":") ? [p.slice(0, p.indexOf(":")), p.slice(p.indexOf(":") + 1)] : ["", p];
  return `<span>${kind ? icon(kind as keyof typeof ICONS, 14) : ""}${text(value)}</span>`;
}).join("");

export const task = (t: Sample, done = false, hidden = false): string => `<li class="task${done ? " done" : ""}${t.star ? " starred" : ""}" data-id="${t.id}"${hidden ? " hidden" : ""}>
<button class="check" type="button" aria-pressed="${done}" aria-label="Done: ${text(t.title)}">${icon("done", 12)}</button>
<div class="what"><span class="title">${text(t.title)}</span><span class="about">${about(t.about)}</span></div>${t.who ? `<b class="face" data-who="${t.who.at(-1)}"${t.who.startsWith("*") ? " hidden" : ""}>${t.who.at(-1)}</b>` : ""}${icon(t.star ? "star-on" : "star")}</li>`;

/** A list with its completed tasks below */
export const list = (open: Sample[], done: Sample[] = []): string => `<ul class="open">${open.map((t) => task(t)).join("")}</ul>
<p class="completed"${done.length ? "" : " hidden"}><span>${icon("chevron", 14)}Completed <b>${done.length}</b></span></p>
<ul class="closed">${done.map((t) => task(t, true)).join("")}</ul>`;

export const art = (name: string, lazy = true): string => `<picture><source media="(orientation: portrait)" srcset="art/${name}_tall.webp" width="1080" height="2160"><img src="art/${name}_wide.webp" alt="" width="2400" height="1500"${lazy ? ' loading="lazy"' : ""}></picture>`;
export const back = (name: string, shape = "tall"): string => `<img src="art/${name}_${shape}.webp" alt="" loading="lazy" width="${shape === "tall" ? 1080 : 2400}" height="${shape === "tall" ? 2160 : 1500}">`;

const top = (title = "My Day"): string => `<div class="top">${icon("menu")}<div><strong>${title}</strong><span class="date">Today</span></div>${icon("suggestions")}${icon("theme")}</div>`;
const sharedTop = (title: string, members: number): string => `<div class="top">${icon("menu")}<div><strong>${title}</strong><span>Members: ${members}</span></div>${icon("people")}${icon("theme")}</div>`;
export const add = `<div class="new">${icon("add")}<span>Add a task</span></div>`;

/** `inside` is what stands on the landscape, `over` lies above everything */
export const phone = (theme: string, inside: string, over = "", label = "My Day in Asterleo on a phone", head = top()): string => `<div class="phone" data-theme="${theme}" role="group" aria-label="${label}">
<div class="back">${theme ? back(theme) : ""}</div><div class="screen">${head}<div class="rows">${inside}</div>${add}</div>${over}</div>`;

export const shared = (theme: string, title: string, members: number, inside: string): string => phone(theme, inside, "", `The shared list ${title} on Anna’s phone`, sharedTop(title, members));

/** What the system shows about a shared list. The words are the ones of the app. */
export const news = (title: string, body: string): string => `<li><img src="icon.png" alt="" width="44" height="44"><p><strong>${text(title)}</strong>${text(body)}</p></li>`;
export const locked = (theme: string, time: string, inside: string): string => `<div class="phone locked" role="group" aria-label="Your phone, with notifications of Asterleo">
<div class="back">${back(theme)}</div><div class="screen"><p class="hour">${time}</p><p class="date">Today</p><ul class="news" data-part="news" aria-live="polite">${inside}</ul></div></div>`;

const LISTS: [string, number][] = [["Trip to Tashkent", 4], ["Island getaway", 2], ["Work", 1], ["Home", 2], ["Training", 2], ["Shopping", 1]];
export const laptop = (theme: string, inside: string): string => `<div class="laptop" data-theme="${theme}" role="group" aria-label="My Day in Asterleo on a laptop">
<div class="side" aria-hidden="true"><p class="find">${icon("search", 16)}Search</p>
<p class="on">${icon("my-day")}My Day</p><p>${icon("star")}Important</p><p>${icon("calendar")}Planned</p><p>${icon("all")}All</p><hr>
${LISTS.map(([name, n]) => `<p>${icon("list")}${name}<i>${n}</i></p>`).join("")}</div>
<div class="main"><div class="back">${back(theme, "wide")}</div><div class="screen">${top()}<div class="rows">${inside}</div>${add}</div></div></div>`;
