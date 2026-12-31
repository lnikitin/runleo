import { createHash, randomBytes, sign } from "node:crypto";

/** What the operator sets: `vars` in wrangler.jsonc and secrets. The names are the same as in .env.example. */
export interface Settings {
  ASTERLEO_PUBLIC_URL?: string;
  /** Address of the web version, which lives on a site of its own. */
  ASTERLEO_WEB_URL?: string;
  ASTERLEO_ALLOWED?: string;
  ASTERLEO_OPERATOR?: string;
  ASTERLEO_CONTACT?: string;
  ASTERLEO_MAX_ITEMS?: string;
  ASTERLEO_MAX_MB?: string;
  /** Rows that an account may write in a day. Cloudflare charges for them. */
  ASTERLEO_MAX_DAILY?: string;
  /** Room for the files of one user, and for one file */
  ASTERLEO_MAX_FILES_MB?: string;
  ASTERLEO_MAX_FILE_MB?: string;
  /** Where the server is now, if this is not it any more: an address, or what server/tools/sign.py has signed */
  ASTERLEO_MOVED?: string;
  /** The last day of versions of the protocol, like 3=2030-12-31 */
  ASTERLEO_PROTOCOL_ENDS?: string;
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
  MICROSOFT_CLIENT_ID?: string;
  MICROSOFT_CLIENT_SECRET?: string;
  MICROSOFT_TENANT?: string;
  MICROSOFT_IMPORT_CLIENT_ID?: string;
  APPLE_TEAM_ID?: string;
  APPLE_KEY_ID?: string;
  APPLE_PRIVATE_KEY?: string;
  APPLE_SERVICE_ID?: string;
  APPLE_BUNDLE_ID?: string;
  /** "on" if the key of Apple is also for notifications, see push.ts */
  APPLE_PUSH?: string;
  /** The Android app in Firebase as JSON: project, app, key, sender; and the key of its service account, as Google gives it */
  FIREBASE_APP?: string;
  FIREBASE_KEY?: string;
  ADMIN_TOKEN?: string;
  /** Address of a stand-in for Google, only for the tests. */
  TEST_GOOGLE?: string;
  /** Address of a stand-in for the notifications of Apple and Google, only for the tests. */
  TEST_PUSH?: string;
  /** How long files stay that nobody needs, in milliseconds, only for the tests. */
  TEST_KEEP?: string;
}

/** An answer that is not the expected one. */
export class Refusal extends Error {
  /** [more]: something that an app has to know */
  constructor(readonly status: number, message: string, readonly headers: Record<string, string> = {}, readonly more: object = {}) {
    super(message);
  }
  get response(): Response {
    return Response.json({ detail: this.message, ...this.more }, { status: this.status, headers: this.headers });
  }
}

/** The last day of a version of the protocol, if it is known */
export const endOf = (env: Settings, protocol: number): string | undefined => new RegExp(`(?:^|,)\\s*${protocol}=(\\d{4}-\\d\\d-\\d\\d)\\s*(?:,|$)`).exec(env.ASTERLEO_PROTOCOL_ENDS ?? "")?.[1];

/** The versions of the protocol that this server speaks today, see rust/server/src/sync.rs */
export const protocols = (env: Settings): number[] => [3].filter((p) => (endOf(env, p) ?? "9") >= new Date().toISOString().slice(0, 10));

export const sha256 = (text: string | Uint8Array): Buffer => createHash("sha256").update(text).digest();
export const s256 = (text: string): string => sha256(text).toString("base64url");
export const random = (bytes: number): string => randomBytes(bytes).toString("base64url");

/** A signed token. [key]: the text of a .p8 file, or as Google writes it; its line ends may have become the two signs \\n on the way here. */
export function jwt(header: object, claims: object, key: string): string {
  const text = [header, claims].map((x) => Buffer.from(JSON.stringify(x)).toString("base64url")).join(".");
  const body = key.replace(/\\n/g, "\n").split("\n").filter((x) => !x.includes("-----")).join("");
  return `${text}.${sign("sha256", Buffer.from(text), { key: Buffer.from(body, "base64"), format: "der", type: "pkcs8", dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
}

/** With a slash at the end */
export const webUrl = (env: Settings): string => (env.ASTERLEO_WEB_URL ? `${env.ASTERLEO_WEB_URL.replace(/\/+$/, "")}/` : "");

/** The token of a device: the name of the account, so that a request finds it without any central table, and a secret. */
export function readToken(token: string): { account: string; secret: string } | null {
  const m = /^([\w-]{22})\.([\w-]{43})$/.exec(token);
  return m && { account: m[1], secret: m[2] };
}

/** From the header of the request, or from the WebSocket subprotocol: a browser cannot set headers there. */
export function tokenOf(request: Request): string {
  const protocol = request.headers.get("Sec-WebSocket-Protocol")?.split(",").map((x) => x.trim());
  if (protocol?.[0] === "asterleo" && protocol[1]) return protocol[1];
  const [scheme, token] = (request.headers.get("Authorization") ?? "").split(" ");
  return scheme.toLowerCase() === "bearer" ? token ?? "" : "";
}

/** The word of a link to a shared list: whoever has it may look without an account. A browser sends it like a token to /live. */
export function wordOf(request: Request): string {
  const [scheme, word] = (request.headers.get("Authorization") ?? "").split(" ");
  if (scheme.toLowerCase() === "link") return word ?? "";
  return /^\/api\/spaces\/[^/]+\/live$/.test(new URL(request.url).pathname) ? tokenOf(request) : "";
}

/** Throws if the body is larger, before it is read. Returns its size. */
export function checkSize(request: Request, limit = 64 * 1024): number {
  const length = request.headers.get("Content-Length");
  if (!length || !/^\d+$/.test(length)) throw new Refusal(411, "Request too large");
  if (Number(length) > limit) throw new Refusal(413, "Request too large");
  return Number(length);
}

export async function json(request: Request, limit?: number): Promise<Record<string, unknown>> {
  checkSize(request, limit);
  const body = await request.json().catch(() => null);
  if (typeof body !== "object" || body === null || Array.isArray(body)) throw new Refusal(422, "JSON expected");
  return body as Record<string, unknown>;
}

export function text(body: Record<string, unknown>, field: string, limit: number, otherwise?: string): string {
  const v = body[field] ?? otherwise;
  if (typeof v !== "string" || v.length > limit) throw new Refusal(422, `${field} is wrong`);
  return v;
}
