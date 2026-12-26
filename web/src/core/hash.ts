/** Hashes for things that are not secret: names, marks and checksums. They have to be ready at once, and the browser only
 * offers hashes that one has to wait for. Everything secret is done by the browser itself, see keys.ts. */

export const utf8 = (text: string): Uint8Array<ArrayBuffer> => new TextEncoder().encode(text) as Uint8Array<ArrayBuffer>;

function padded(data: Uint8Array): DataView {
  const view = new DataView(new ArrayBuffer((((data.length + 8) >> 6) + 1) << 6)), bytes = new Uint8Array(view.buffer);
  bytes.set(data);
  bytes[data.length] = 0x80;
  view.setUint32(bytes.length - 8, Math.floor(data.length / 0x20000000));
  view.setUint32(bytes.length - 4, data.length << 3);
  return view;
}

function bytesOf(words: Uint32Array): Uint8Array {
  const out = new DataView(new ArrayBuffer(words.length * 4));
  words.forEach((w, i) => out.setUint32(i * 4, w));
  return new Uint8Array(out.buffer);
}

const primes = (count: number): number[] => {
  const found: number[] = [];
  for (let n = 2; found.length < count; n++) if (found.every((p) => n % p)) found.push(n);
  return found;
};
const fraction = (x: number): number => Math.floor((x - Math.floor(x)) * 0x100000000);
const K = new Uint32Array(primes(64).map((p) => fraction(Math.cbrt(p))));
const START = new Uint32Array(primes(8).map((p) => fraction(Math.sqrt(p))));

export function sha256(data: Uint8Array | string): Uint8Array {
  const view = padded(typeof data === "string" ? utf8(data) : data), h = START.slice(), w = new Uint32Array(64);
  const turn = (x: number, n: number): number => (x >>> n) | (x << (32 - n));
  for (let at = 0; at < view.byteLength; at += 64) {
    for (let i = 0; i < 16; i++) w[i] = view.getUint32(at + i * 4);
    for (let i = 16; i < 64; i++) {
      const a = w[i - 15], b = w[i - 2];
      w[i] = w[i - 16] + w[i - 7] + (turn(a, 7) ^ turn(a, 18) ^ (a >>> 3)) + (turn(b, 17) ^ turn(b, 19) ^ (b >>> 10));
    }
    let [a, b, c, d, e, f, g, l] = h;
    for (let i = 0; i < 64; i++) {
      const one = (l + (turn(e, 6) ^ turn(e, 11) ^ turn(e, 25)) + ((e & f) ^ (~e & g)) + K[i] + w[i]) | 0;
      const two = ((turn(a, 2) ^ turn(a, 13) ^ turn(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) | 0;
      [l, g, f, e, d, c, b, a] = [g, f, e, (d + one) | 0, c, b, a, (one + two) | 0];
    }
    [a, b, c, d, e, f, g, l].forEach((x, i) => (h[i] += x));
  }
  return bytesOf(h);
}

export function sha1(data: Uint8Array): Uint8Array {
  const view = padded(data), h = new Uint32Array([0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]), w = new Uint32Array(80);
  const turn = (x: number, n: number): number => (x << n) | (x >>> (32 - n));
  for (let at = 0; at < view.byteLength; at += 64) {
    for (let i = 0; i < 16; i++) w[i] = view.getUint32(at + i * 4);
    for (let i = 16; i < 80; i++) w[i] = turn(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    let [a, b, c, d, e] = h;
    for (let i = 0; i < 80; i++) {
      const [f, k] = i < 20 ? [(b & c) | (~b & d), 0x5a827999] : i < 40 ? [b ^ c ^ d, 0x6ed9eba1] : i < 60 ? [(b & c) | (b & d) | (c & d), 0x8f1bbcdc] : [b ^ c ^ d, 0xca62c1d6];
      [e, d, c, b, a] = [d, c, turn(b, 30), a, (turn(a, 5) + f + e + k + w[i]) | 0];
    }
    [a, b, c, d, e].forEach((x, i) => (h[i] += x));
  }
  return bytesOf(h);
}

export const hex = (bytes: Uint8Array): string => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
export const unhex = (text: string): Uint8Array<ArrayBuffer> => Uint8Array.from(text.match(/../g) ?? [], (x) => parseInt(x, 16));

export function base64(bytes: Uint8Array): string {
  let text = "";
  for (let i = 0; i < bytes.length; i += 8192) text += String.fromCharCode(...bytes.subarray(i, i + 8192));
  return btoa(text);
}
export function unbase64(text: string): Uint8Array<ArrayBuffer> | null {
  try {
    return Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
}
export const unUrlSafe = (text: string): Uint8Array<ArrayBuffer> | null => (/^[\w-]*$/.test(text) ? unbase64(text.replace(/-/g, "+").replace(/_/g, "/")) : null);
export const urlSafe = (bytes: Uint8Array): string => base64(bytes).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

export const random = (count: number): Uint8Array<ArrayBuffer> => crypto.getRandomValues(new Uint8Array(count));
/** A random text that nobody can guess, for signing in. */
export const secretText = (): string => urlSafe(random(32));

export const dashed = (h: string): string => [h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20)].join("-");

function uuid(bytes: Uint8Array, version: number): string {
  bytes[6] = (bytes[6] & 0x0f) | (version << 4);
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  return dashed(hex(bytes.subarray(0, 16)));
}
export const randomId = (): string => uuid(random(16), 4);

/** Names of the next occurrences and of the built-in views. All apps use the same value. */
const NAMESPACE = "b3c1a7de52a44c0e8a523f7f5a0c9e14";
/** The same name gives the same id on every device (UUID version 5). */
export function named(name: string, namespace = NAMESPACE): string {
  const space = unhex(namespace), text = utf8(name), all = new Uint8Array(space.length + text.length);
  all.set(space);
  all.set(text, space.length);
  return uuid(sha1(all), 5);
}
