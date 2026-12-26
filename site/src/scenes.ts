/** The day of the page: which landscape stands outside from which minute on. */
export const SCENES: readonly [from: number, name: string][] = [
  [360, "mountains"], [510, "forest"], [610, "uzbekistan"], [730, "ocean"], [880, "autumn"], [1020, "philippines"], [1115, "desert"], [1200, "city"], [1350, "space"],
];
export const FIRST = 360, LAST = 1440, NIGHT = 1140;
export const sceneAt = (minute: number): string => SCENES.findLast(([from]) => from <= minute)?.[1] ?? SCENES[0][1];
export const clock = (minute: number): string => `${Math.floor(minute / 60) % 24}:${`${minute % 60}`.padStart(2, "0")}`;
/** Before six in the morning it is still the night of the day before. */
export const clamp = (minute: number): number => (minute < FIRST ? LAST : Math.min(minute, LAST));
