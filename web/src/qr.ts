/** QR codes of two kinds, and others never have to be made: that of a recovery code has 35 letters and digits, so it is always the
 * second size (25 by 25) with the middle level of correction, and that of a link is the fifth size (37 by 37) with the low one. */

/** `data` and `check` are the numbers of bytes. */
interface Kind { size: number; data: number; check: number; level: number }
const CODE: Kind = { size: 25, data: 28, check: 16, level: 0 }, LINK: Kind = { size: 37, data: 108, check: 26, level: 1 };
const LETTERS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

/** Multiplication as the correction of errors needs it */
function times(a: number, b: number): number {
  let out = 0;
  for (; b; b >>= 1, a = (a << 1) ^ (a & 128 ? 0x11d : 0)) if (b & 1) out ^= a;
  return out;
}

function correction(data: number[], count: number): number[] {
  let divisor = [1];
  for (let i = 0, root = 1; i < count; i++, root = times(root, 2)) divisor = [...divisor, 0].map((x, k) => x ^ (k ? times(divisor[k - 1], root) : 0));
  const rest = Array<number>(count).fill(0);
  for (const byte of data) {
    const factor = byte ^ rest.shift()!;
    rest.push(0);
    rest.forEach((x, i) => (rest[i] = x ^ times(divisor[i + 1], factor)));
  }
  return rest;
}

/** Dark is true. null if the link is too long. */
export function qrLink(text: string): boolean[][] | null {
  const bytes = new TextEncoder().encode(text);
  return bytes.length > LINK.data - 2 ? null : draw("0100" + [bytes.length, ...bytes].map((b) => b.toString(2).padStart(8, "0")).join(""), LINK);
}

export function qrCode(text: string): boolean[][] {
  let bits = "0010" + text.length.toString(2).padStart(9, "0");
  for (let i = 0; i < text.length; i += 2) {
    const two = i + 1 < text.length, n = LETTERS.indexOf(text[i]) * (two ? 45 : 1) + (two ? LETTERS.indexOf(text[i + 1]) : 0);
    bits += n.toString(2).padStart(two ? 11 : 6, "0");
  }
  return draw(bits, CODE);
}

function draw(bits: string, { size: SIZE, data: room, check, level }: Kind): boolean[][] {
  bits = (bits + "0000").slice(0, room * 8);
  bits = bits.padEnd(Math.ceil(bits.length / 8) * 8, "0");
  const data = bits.match(/.{8}/g)!.map((b) => parseInt(b, 2));
  for (let pad = 0xec; data.length < room; pad ^= 0xec ^ 0x11) data.push(pad);
  const all = [...data, ...correction(data, check)].map((b) => b.toString(2).padStart(8, "0")).join("");

  const dark = Array.from({ length: SIZE }, () => Array<boolean>(SIZE).fill(false)), fixed = dark.map((row) => [...row]);
  const set = (x: number, y: number, on: boolean): void => {
    if (x < 0 || y < 0 || x >= SIZE || y >= SIZE) return;
    dark[y][x] = on;
    fixed[y][x] = true;
  };
  for (let i = 0; i < SIZE; i++) {
    set(6, i, i % 2 === 0);
    set(i, 6, i % 2 === 0);
  }
  for (const [cx, cy] of [[3, 3], [SIZE - 4, 3], [3, SIZE - 4]]) {
    for (let y = -4; y <= 4; y++) for (let x = -4; x <= 4; x++) set(cx + x, cy + y, ![2, 4].includes(Math.max(Math.abs(x), Math.abs(y))));
  }
  for (let y = -2; y <= 2; y++) for (let x = -2; x <= 2; x++) set(SIZE - 7 + x, SIZE - 7 + y, Math.max(Math.abs(x), Math.abs(y)) !== 1);
  // The places of the format are taken before the data goes around them.
  const format = (mask: number): void => {
    const value = (level << 3) | mask;
    let rest = value;
    for (let i = 0; i < 10; i++) rest = (rest << 1) ^ ((rest >> 9) * 0x537);
    const bits = ((value << 10) | rest) ^ 0x5412, bit = (i: number): boolean => ((bits >> i) & 1) === 1;
    for (let i = 0; i < 8; i++) {
      set(8, i < 6 ? i : i + 1, bit(i));
      set(SIZE - 1 - i, 8, bit(i));
      if (i < 7) set(8, SIZE - 1 - i, bit(14 - i));
      set(i < 6 ? i : 7, 8, bit(14 - i));
    }
    set(8, 8, bit(7));
    set(8, 7, bit(6));
    set(7, 8, bit(8));
    set(8, SIZE - 8, true);
  };
  format(0);

  const free: [number, number, boolean][] = [];
  for (let right = SIZE - 1; right > 0; right -= right === 8 ? 3 : 2) {
    for (let step = 0; step < SIZE; step++) {
      for (const x of [right, right - 1]) {
        const up = ((right + (right < 6 ? 1 : 0)) & 2) === 0, y = up ? SIZE - 1 - step : step;
        if (!fixed[y][x]) free.push([x, y, all[free.length] === "1"]);
      }
    }
  }
  // Of the eight patterns that may lie above the data, the one that is easiest to read
  let best: { cost: number; dark: boolean[][] } | null = null;
  MASKS.forEach((mask, n) => {
    format(n);
    for (const [x, y, on] of free) dark[y][x] = on !== mask(x, y);
    const cost = trouble(dark);
    if (!best || cost < best.cost) best = { cost, dark: dark.map((row) => [...row]) };
  });
  return best!.dark;
}

const MASKS: ((x: number, y: number) => boolean)[] = [
  (x, y) => (x + y) % 2 === 0, (_, y) => y % 2 === 0, (x) => x % 3 === 0, (x, y) => (x + y) % 3 === 0, (x, y) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0,
  (x, y) => ((x * y) % 2) + ((x * y) % 3) === 0, (x, y) => (((x * y) % 2) + ((x * y) % 3)) % 2 === 0, (x, y) => (((x + y) % 2) + ((x * y) % 3)) % 2 === 0,
];

/** Long lines, blocks of one color and what looks like a corner make a code hard to read. */
function trouble(dark: boolean[][]): number {
  const text = (row: boolean[]): string => row.map(Number).join(""), lines = [...dark.map(text), ...dark.map((_, x) => text(dark.map((row) => row[x])))];
  let cost = 0;
  for (const line of lines) {
    for (const run of line.match(/0{5,}|1{5,}/g) ?? []) cost += run.length - 2;
    cost += 40 * [...`0000${line}0000`.matchAll(/(?=00001011101|10111010000)/g)].length;
  }
  for (let y = 1; y < dark.length; y++) for (let x = 1; x < dark.length; x++) if (dark[y][x] === dark[y - 1][x] && dark[y][x] === dark[y][x - 1] && dark[y][x] === dark[y - 1][x - 1]) cost += 3;
  const share = dark.flat().filter(Boolean).length / dark.length ** 2;
  return cost + Math.floor(Math.abs(share - 0.5) * 20) * 10;
}
