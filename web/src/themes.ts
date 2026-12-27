/** What a list looks like: a solid color, a light shade, a picture or the user's photo. Keys and colors are the same as in the
 * other apps. */

import type { Database } from "./core/database.ts";
import { type View, listOf } from "./core/entities.ts";
import { key } from "./words.ts";

export interface Theme {
  id: string;
  name: string;
  /** Color of check marks and stars. It is readable on white. */
  tint: string;
  light?: string;
  picture?: boolean;
}

const picture = (id: string, name: string, tint: string): Theme => ({ id, name, tint, picture: true });
const color = (id: string, name: string, tint: string): Theme => ({ id, name, tint });
const light = (id: string, name: string, tint: string, light: string): Theme => ({ id, name, tint, light });

export const THEMES: readonly Theme[] = [
  picture("philippines", key("Philippines"), "#b4452f"), picture("uzbekistan", key("Uzbekistan"), "#0f7280"), picture("russia", key("Russia"), "#335f99"),
  picture("mountains", key("Mountains"), "#2a6a8c"), picture("forest", key("Forest"), "#26694f"), picture("autumn", key("Autumn"), "#a9501c"), picture("ocean", key("Ocean"), "#0d658f"),
  picture("space", key("Space"), "#6a3fa3"), picture("desert", key("Desert"), "#b03a48"), picture("city", key("Night city"), "#434c9c"),
  color("teal", key("Teal"), "#0f766e"), color("blue", key("Blue"), "#4a6fb5"), color("purple", key("Purple"), "#7a5da8"), color("pink", key("Pink"), "#b34d78"),
  color("red", key("Red"), "#b4483c"), color("orange", key("Orange"), "#af5f21"), color("green", key("Green"), "#3f7d46"), color("grey", key("Grey"), "#5b6673"),
  light("light_teal", key("Light teal"), "#0b5f58", "#d3ede9"), light("light_blue", key("Light blue"), "#35568f", "#dce7f8"), light("light_purple", key("Light purple"), "#61458d", "#e9e0f6"),
  light("light_pink", key("Light pink"), "#93355e", "#f9dfe9"), light("light_red", key("Light red"), "#96352a", "#fadfda"), light("light_orange", key("Light orange"), "#874512", "#fbe5d0"),
  light("light_green", key("Light green"), "#2d6334", "#ddf0dd"), light("light_grey", key("Light grey"), "#46505b", "#e4e8ec"),
];

const USUAL: Record<string, string> = { myday: "#3e6a8a", important: "#b34d78", assigned: "#3f7d46", all: "#af5f21", completed: "#5b6673" };

export const themeOf = (view: View, db: Database): Theme =>
  // A theme from a newer version of the app looks like the default one here.
  THEMES.find((t) => t.id === db.theme(view)) ?? { id: "", name: "", tint: USUAL[view] ?? "#0f766e" };

/** The colors of the members of a shared list. White text is readable on them. */
export const PEOPLE = ["#0f766e", "#4a6fb5", "#7a5da8", "#b34d78", "#b4483c", "#af5f21", "#3f7d46", "#5b6673"];

export const small = (id: string): string => `themes/${id}.jpg`;
export const large = (id: string): string => (innerWidth > innerHeight ? `themes/${id}_wide.webp` : `themes/${id}.webp`);

/** Setting that says that this view has a photo. The photo stays on this device. */
export const photoKey = (view: View): string => `photo_${listOf(view) ?? view}`;
