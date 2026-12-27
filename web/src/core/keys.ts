/** The key of an account and what is made with it. The first device makes the secret, 16 random bytes, and it never leaves
 * the devices of the user: a new one gets it from the recovery code.
 *
 * In a browser the secret exists only for a moment. Two keys are made from it that the browser uses but never gives out, not
 * even to this program: whoever smuggles a script into the page cannot carry them away. That is also why this version cannot
 * show the recovery code later. */

import { base64, hex, random, sha256, unbase64, urlSafe, utf8 } from "./hash.ts";
import { type Row, type Table, TABLES, textOf, wire } from "./rows.ts";

const LETTERS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"; // no I, L, O and U: they are easily misread
const QR = "ASTERLEO:";

/** What the browser keeps between two visits. */
export interface KeptKeys { check: string; names: CryptoKey; rows: CryptoKey }

export class Keys implements KeptKeys {
  /** What the server knows: it tells a right code from a wrong one. */
  readonly check: string;
  readonly names: CryptoKey;
  readonly rows: CryptoKey;
  /** For a shared list: whoever says it to the server has the link. */
  readonly word: string;
  /** Names of rows on the server, as far as they are needed at once */
  #known = new Map<string, string>();

  constructor(kept: KeptKeys, word = "") {
    this.word = word;
    this.check = kept.check;
    this.names = kept.names;
    this.rows = kept.rows;
  }

  static async fromSecret(secret: Uint8Array<ArrayBuffer>): Promise<Keys> {
    const main = await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveKey", "deriveBits"]);
    const from = (purpose: string) => ({ name: "HKDF", hash: "SHA-256", salt: utf8("asterleo"), info: utf8(purpose) });
    const [names, rows, check, word] = await Promise.all([
      crypto.subtle.deriveKey(from("ids"), main, { name: "HMAC", hash: "SHA-256", length: 256 }, false, ["sign"]),
      crypto.subtle.deriveKey(from("rows"), main, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]),
      crypto.subtle.deriveBits(from("check"), main, 128), crypto.subtle.deriveBits(from("word"), main, 128),
    ]);
    return new Keys({ names, rows, check: hex(new Uint8Array(check)) }, hex(new Uint8Array(word)));
  }

  get kept(): KeptKeys {
    return { check: this.check, names: this.names, rows: this.rows };
  }

  /** The name of a row on the server. Nobody can tell the id or the table from it. It has to be made before, see learn. */
  name(table: Table, id: string): string {
    const name = this.#known.get(`${table}/${id}`);
    if (!name) throw new Error("name not ready");
    return name;
  }

  async learn(rows: Iterable<readonly [Table, string]>): Promise<void> {
    const missing = Array.from(rows, ([t, id]) => `${t}/${id}`).filter((x) => !this.#known.has(x));
    await Promise.all(missing.map(async (x) => {
      const mac = await crypto.subtle.sign("HMAC", this.names, utf8(x));
      this.#known.set(x, hex(new Uint8Array(mac, 0, 16)));
    }));
  }

  /** The id and the key of a file from another app. They are the same at every import and on every device, so that nothing comes twice. */
  async file(source: string): Promise<{ id: string; key: string }> {
    const [id, key] = await Promise.all(["file", "file key"].map(async (what) => new Uint8Array(await crypto.subtle.sign("HMAC", this.names, utf8(`${what}/${source}`)))));
    return { id: hex(id.subarray(0, 16)), key: urlSafe(key) };
  }

  async seal(table: Table, row: Row): Promise<string> {
    const text = utf8(JSON.stringify({ ...wire(row), t: table }));
    // The length of a title is nobody's business.
    const step = text.length <= 1024 ? 128 : 1024, message = new Uint8Array(Math.ceil(text.length / step) * step).fill(32);
    message.set(text);
    const iv = random(12), additionalData = utf8(`asterleo/1/${this.name(table, textOf(row, "id"))}`);
    const sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData }, this.rows, message));
    const all = new Uint8Array(13 + sealed.length);
    all[0] = 1;
    all.set(iv, 1);
    all.set(sealed, 13);
    return base64(all);
  }

  /** null if this is not something that a device with the same key has made. */
  async open(name: string, data: string): Promise<[Table, Row] | null> {
    const raw = unbase64(data);
    if (!raw || raw.length < 29 || raw[0] !== 1) return null;
    try {
      const text = await crypto.subtle.decrypt({ name: "AES-GCM", iv: raw.subarray(1, 13), additionalData: utf8(`asterleo/1/${name}`) }, this.rows, raw.subarray(13));
      const { t, ...row } = JSON.parse(new TextDecoder().decode(text)) as Row, table = TABLES.find((x) => x === t);
      if (!table || typeof row.id !== "string") return null;
      await this.learn([[table, row.id]]);
      return this.name(table, row.id) === name ? [table, row] : null;
    } catch {
      return null;
    }
  }
}

/** Sealed by an app that is newer than this one: it cannot be read here, but it is not damaged either. */
export function isNewer(data: string): boolean {
  const first = data.length % 4 ? undefined : unbase64(data)?.[0];
  return first !== undefined && first !== 1;
}

// Recovery code: 128 bits of the secret and 12 of the checksum, five bits in a character

function checksum(secret: Uint8Array): bigint {
  const text = utf8("asterleo code"), all = new Uint8Array(text.length + 16);
  all.set(text);
  all.set(secret, text.length);
  const hash = sha256(all);
  return (BigInt(hash[0]) << 4n) | (BigInt(hash[1]) >> 4n);
}

export function recoveryCode(secret: Uint8Array): string {
  const bits = (BigInt(`0x${hex(secret)}`) << 12n) | checksum(secret);
  const code = Array.from({ length: 28 }, (_, i) => LETTERS[Number((bits >> BigInt(135 - 5 * i)) & 31n)]).join("");
  return code.match(/.{4}/g)!.join("-");
}

/** What the QR code says. */
export const qrText = (code: string): string => QR + code.replaceAll("-", "");

/** The secret from what the user has typed, or null if there is a mistake in it. */
export function readCode(typed: string): Uint8Array<ArrayBuffer> | null {
  let text = typed.trim().toUpperCase();
  if (text.startsWith(QR)) text = text.slice(QR.length);
  text = text.replace(/[\s\-\u2010\u2011\u2013\u2014]/g, "").replace(/O/g, "0").replace(/[IL]/g, "1");
  if (text.length !== 28 || Array.from(text).some((c) => !LETTERS.includes(c))) return null;
  const bits = Array.from(text).reduce((all, c) => (all << 5n) | BigInt(LETTERS.indexOf(c)), 0n);
  const secret = Uint8Array.from((bits >> 12n).toString(16).padStart(32, "0").match(/../g)!, (x) => parseInt(x, 16));
  return checksum(secret) === (bits & 0xfffn) ? secret : null;
}
