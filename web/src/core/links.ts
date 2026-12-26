/** Links to shared lists, and the envelopes in which their members get a new secret. */

import { base64, dashed, hex, random, sha256, unUrlSafe, unbase64, unhex, urlSafe, utf8 } from "./hash.ts";
import { Keys } from "./keys.ts";

/** The list and the secret from which its keys come, in hex */
export interface Link { list: string; secret: string }

const joined = (...parts: Uint8Array[]): Uint8Array<ArrayBuffer> => {
  const all = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  parts.reduce((at, p) => (all.set(p, at), at + p.length), 0);
  return all;
};
const mark = (data: Uint8Array): Uint8Array => sha256(joined(utf8("asterleo share"), data)).subarray(0, 2);

/** `web` is the address of the web version. Without one the link opens the app. */
export function linkText(link: Link, web: string): string {
  const data = joined(unhex(link.list.replaceAll("-", "")), unhex(link.secret));
  return (web ? `${web}#share=` : "asterleo://share/") + urlSafe(joined(data, mark(data)));
}

/** From a link, from the address that opens the app, or from a text with one of them in it */
export function findLink(text: string): Link | null {
  for (const [, code] of text.matchAll(/(?:#share=|asterleo:\/\/share\/)([\w-]+)/g)) {
    const data = code.length === 46 ? unUrlSafe(code) : null;
    if (data?.length === 34 && hex(mark(data.subarray(0, 32))) === hex(data.subarray(32))) return { list: dashed(hex(data.subarray(0, 16))), secret: hex(data.subarray(16, 32)) };
  }
  return null;
}

/** The keys of a member on P-256: a number, and the two coordinates of the point that belongs to it */
export interface Pair { private: string; public: string }

const CURVE = { name: "ECDH", namedCurve: "P-256" };

export async function newPair(): Promise<Pair> {
  const { privateKey } = await crypto.subtle.generateKey(CURVE, true, ["deriveBits"]), { d, x, y } = await crypto.subtle.exportKey("jwk", privateKey);
  return { private: d!, public: urlSafe(joined(unUrlSafe(x!)!, unUrlSafe(y!)!)) };
}

const point = (text: string): { kty: string; crv: string; x: string; y: string } => {
  const data = unUrlSafe(text);
  if (data?.length !== 64) throw new Error("not a key");
  return { kty: "EC", crv: "P-256", x: urlSafe(data.subarray(0, 32)), y: urlSafe(data.subarray(32)) };
};

/** The same for both sides, and nobody else can compute it. */
async function between(mine: Pair, theirs: string, list: string, check: string): Promise<CryptoKey> {
  const [own, other] = await Promise.all([
    crypto.subtle.importKey("jwk", { ...point(mine.public), d: mine.private }, CURVE, false, ["deriveBits"]), crypto.subtle.importKey("jwk", point(theirs), CURVE, false, []),
  ]);
  const common = await crypto.subtle.importKey("raw", await crypto.subtle.deriveBits({ name: "ECDH", public: other }, own, 256), "HKDF", false, ["deriveKey"]);
  return crypto.subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: utf8("asterleo"), info: utf8(`share/${list}/${check}`) }, common, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
}

/** The new secret of a list for one member. null if `theirs` is not a key. */
export async function sealKey(mine: Pair, theirs: string, list: string, secret: string, check: string): Promise<string | null> {
  try {
    const iv = random(12), key = await between(mine, theirs, list, check);
    const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: utf8(`asterleo/1/${list}`) }, key, unhex(secret));
    return base64(joined(Uint8Array.of(1), iv, new Uint8Array(sealed)));
  } catch {
    return null;
  }
}

/** null if it is not from the one whose public key this is, or not the secret that the server talks about. */
export async function openKey(mine: Pair, theirs: string, list: string, check: string, envelope: string): Promise<string | null> {
  const raw = unbase64(envelope);
  if (!raw || raw.length < 29 || raw[0] !== 1) return null;
  try {
    const key = await between(mine, theirs, list, check);
    const secret = new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: raw.subarray(1, 13), additionalData: utf8(`asterleo/1/${list}`) }, key, raw.subarray(13)));
    return secret.length === 16 && (await Keys.fromSecret(secret)).check === check ? hex(secret) : null;
  } catch {
    return null;
  }
}
