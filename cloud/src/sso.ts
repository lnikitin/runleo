import { createCipheriv, createDecipheriv, createPrivateKey, randomBytes, sign, timingSafeEqual } from "node:crypto";
import { type Settings, random, s256, sha256, webUrl } from "./tools";

/**
 * Sign-in with Google, Microsoft and Apple. The rules and their reasons are in rust/server/src/sso.rs: change them together.
 *
 * The difference: nothing is kept between the steps. What has to survive is sealed with a secret of the server and travels
 * in a cookie of the browser or in the one-time code for the app.
 */

const PERSONAL_TENANT = "9188040d-6c67-4c5b-b112-36a304b66dad"; // personal Microsoft accounts
const GUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const APP_REDIRECT = /^(http:\/\/127\.0\.0\.1:\d{1,5}\/|asterleo:\/\/auth)$/;
const GOOGLE_MAIL = ["gmail.com", "googlemail.com"], MICROSOFT_MAIL = ["outlook.com", "hotmail.com", "live.com", "msn.com"];
const APPLE_MAIL = ["icloud.com", "me.com", "mac.com", "privaterelay.appleid.com"];
const APPLE = "https://appleid.apple.com";
const FLOW_TTL = 600, CODE_TTL = 300;

/** [code] goes to the app, which shows the text in its own language. */
export class SsoError extends Error {
  constructor(readonly code: string, detail = "") { super(detail || code); }
}

interface Provider { name: string; client: string; secret: () => string; authorize: string; token: string; tenant: string }

export interface Person {
  /** Immutable account id at the provider. */
  subject: string;
  /** May be empty or unverified. */
  email: string;
  /** The provider has checked that this person receives mail at the address. */
  verified: boolean;
  /** The owner of the email domain vouches for this account. */
  ownsDomain: boolean;
  /** The provider runs or manages the mailbox, so the address belongs to this account for certain. */
  ownsMailbox: boolean;
  apple?: { client: string; token: string };
}

const now = () => Math.floor(Date.now() / 1000);
const domainOf = (email: string) => email.slice(email.lastIndexOf("@") + 1);

export function publicUrl(env: Settings, request: Request): string {
  return env.ASTERLEO_PUBLIC_URL?.replace(/\/+$/, "") || new URL(request.url).origin;
}

export const appleReady = (env: Settings): boolean => !!(env.APPLE_TEAM_ID && env.APPLE_KEY_ID && env.APPLE_PRIVATE_KEY);

export function providers(env: Settings): Record<string, Provider> {
  const out: Record<string, Provider> = {};
  if (env.GOOGLE_CLIENT_ID && env.GOOGLE_CLIENT_SECRET)
    out.google = { name: "google", client: env.GOOGLE_CLIENT_ID, secret: () => env.GOOGLE_CLIENT_SECRET!, authorize: env.TEST_GOOGLE ? `${env.TEST_GOOGLE}/authorize` : "https://accounts.google.com/o/oauth2/v2/auth", token: env.TEST_GOOGLE ? `${env.TEST_GOOGLE}/token` : "https://oauth2.googleapis.com/token", tenant: "" };
  if (env.MICROSOFT_CLIENT_ID && env.MICROSOFT_CLIENT_SECRET) {
    const tenant = (env.MICROSOFT_TENANT || "common").toLowerCase(), base = `https://login.microsoftonline.com/${tenant}/oauth2/v2.0`;
    out.microsoft = { name: "microsoft", client: env.MICROSOFT_CLIENT_ID, secret: () => env.MICROSOFT_CLIENT_SECRET!, authorize: `${base}/authorize`, token: `${base}/token`, tenant };
  }
  if (appleReady(env) && env.APPLE_SERVICE_ID) out.apple = apple(env, env.APPLE_SERVICE_ID);
  return out;
}

function apple(env: Settings, client: string): Provider {
  return { name: "apple", client, secret: () => appleSecret(env, client), authorize: `${APPLE}/auth/authorize`, token: `${APPLE}/auth/token`, tenant: "" };
}

/** Apple expects a short-lived token signed with our key instead of a fixed secret. */
function appleSecret(env: Settings, client: string): string {
  const body = env.APPLE_PRIVATE_KEY!.replace(/\\n/g, "\n").split("\n").filter((x) => !x.includes("-----")).join("");
  const key = createPrivateKey({ key: Buffer.from(body, "base64"), format: "der", type: "pkcs8" });
  const claims = { iss: env.APPLE_TEAM_ID, iat: now(), exp: now() + 300, aud: APPLE, sub: client };
  const text = [{ alg: "ES256", kid: env.APPLE_KEY_ID }, claims].map((x) => Buffer.from(JSON.stringify(x)).toString("base64url")).join(".");
  return `${text}.${sign("sha256", Buffer.from(text), { key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`;
}

/** With this app registration the apps ask Microsoft for the lists in To Do. Nothing of that passes through this server. */
export function todoImport(env: Settings): { client: string; tenant: string } | null {
  if (env.MICROSOFT_IMPORT_CLIENT_ID) return { client: env.MICROSOFT_IMPORT_CLIENT_ID, tenant: "common" };
  return env.MICROSOFT_CLIENT_ID ? { client: env.MICROSOFT_CLIENT_ID, tenant: (env.MICROSOFT_TENANT || "common").toLowerCase() } : null;
}

const rules = (env: Settings): string[] => (env.ASTERLEO_ALLOWED ?? "").split(/[,;\s]+/).filter(Boolean).map((r) => r.toLowerCase().replace(/^@/, ""));

export function checkAllowed(env: Settings, p: Person): void {
  const list = rules(env);
  if (list.includes("*")) return;
  if (!p.verified) throw new SsoError("no_email", "the email address is not verified");
  // An address at the company domain is not enough: anyone may attach one to a personal account.
  if (!list.some((r) => r === p.email || (!r.includes("@") && r === domainOf(p.email) && p.ownsDomain))) throw new SsoError("not_allowed", "not on the ASTERLEO_ALLOWED list");
}

/** Accounts are joined by address only when the address certainly belongs to this person. */
export const isTrusted = (env: Settings, p: Person): boolean => p.ownsMailbox || (p.verified && rules(env).includes(p.email));

// ---------- Sealed texts ----------

function seal(secret: Uint8Array, purpose: string, value: object, ttl: number): string {
  const nonce = randomBytes(12), cipher = createCipheriv("aes-256-gcm", sha256(Buffer.concat([secret, Buffer.from(purpose)])), nonce);
  const data = Buffer.concat([cipher.update(Buffer.from(JSON.stringify({ ...value, until: now() + ttl }))), cipher.final()]);
  return Buffer.concat([nonce, data, cipher.getAuthTag()]).toString("base64url");
}

function open<T>(secret: Uint8Array, purpose: string, text: string): T | null {
  try {
    const raw = Buffer.from(text, "base64url"), decipher = createDecipheriv("aes-256-gcm", sha256(Buffer.concat([secret, Buffer.from(purpose)])), raw.subarray(0, 12));
    decipher.setAuthTag(raw.subarray(-16));
    const value = JSON.parse(Buffer.concat([decipher.update(raw.subarray(12, -16)), decipher.final()]).toString());
    return value.until > now() ? value : null;
  } catch { return null; }
}

export const sealCode = (secret: Uint8Array, account: string, challenge: string): string => seal(secret, "code", { account, challenge }, CODE_TTL);

/** The account that the one-time code is for. Without the secret of the app that started the sign-in the code is useless. */
export function openCode(secret: Uint8Array, code: string, verifier: string): string | null {
  const c = open<{ account: string; challenge: string }>(secret, "code", code);
  return c && c.challenge === s256(verifier) ? c.account : null;
}

// ---------- Steps ----------

export interface Flow { provider: string; state: string; nonce: string; verifier: string; redirect: string; appState: string; challenge: string; language: string }

/** Returns the address of the provider and the cookie that ties the sign-in to this browser. */
export function start(env: Settings, secret: Uint8Array, base: string, name: string, q: URLSearchParams): { url: string; cookie: string } {
  const p = providers(env)[name], redirect = q.get("redirect") ?? "", appState = q.get("state") ?? "", challenge = q.get("challenge") ?? "";
  if (!(APP_REDIRECT.test(redirect) || (redirect !== "" && redirect === webUrl(env))) || !/^[\w-]{43}$/.test(challenge) || !/^[\w-]{16,128}$/.test(appState)) throw new SsoError("failed", "bad request");
  const flow: Flow = { provider: name, state: random(24), nonce: random(24), verifier: random(48), redirect, appState, challenge, language: (q.get("lang") ?? "en").slice(0, 2) };
  const query: Record<string, string> = { client_id: p.client, response_type: "code", scope: "openid email profile", redirect_uri: `${base}/api/oauth/callback/${name}`, state: flow.state, nonce: flow.nonce };
  // Apple sends the address only in a POST request and has no account picker.
  if (name === "apple") Object.assign(query, { scope: "email", response_mode: "form_post" });
  else Object.assign(query, { code_challenge: s256(flow.verifier), code_challenge_method: "S256", prompt: "select_account" });
  const same = name === "apple" ? "None" : "Lax";
  const cookie = `${cookieName(flow.state)}=${seal(secret, "flow", flow, FLOW_TTL)}; Max-Age=${FLOW_TTL}; Path=/api/oauth; HttpOnly; SameSite=${same}${base.startsWith("https://") ? "; Secure" : ""}`;
  return { url: `${p.authorize}?${new URLSearchParams(query)}`, cookie };
}

export const cookieName = (state: string): string => `asterleo_${state.replace(/[^\w-]/g, "").slice(0, 16)}`;

export function readFlow(secret: Uint8Array, request: Request, provider: string, state: string): Flow | null {
  const name = cookieName(state) + "=", cookie = request.headers.get("Cookie")?.split(";").map((x) => x.trim()).find((x) => x.startsWith(name));
  const flow = cookie ? open<Flow>(secret, "flow", cookie.slice(name.length)) : null;
  return flow && flow.state === state && flow.provider === provider ? flow : null;
}

export const appUrl = (flow: Flow, params: Record<string, string>): string => `${flow.redirect}?${new URLSearchParams({ ...params, state: flow.appState })}`;

export function finish(env: Settings, base: string, flow: Flow, code: string): Promise<Person> {
  const p = providers(env)[flow.provider];
  return exchange(p, code, flow.nonce, { redirect_uri: `${base}/api/oauth/callback/${p.name}`, ...(p.name === "apple" ? {} : { code_verifier: flow.verifier }) });
}

/** The iPhone app: Apple puts the SHA-256 of the app's nonce into the token. */
export const finishNative = (env: Settings, code: string, nonce: string): Promise<Person> =>
  exchange(apple(env, env.APPLE_BUNDLE_ID || "io.github.lnikitin.asterleo"), code, sha256(nonce).toString("hex"), {});

async function exchange(p: Provider, code: string, nonce: string, extra: Record<string, string>): Promise<Person> {
  const tokens = await post(p.token, { grant_type: "authorization_code", code, client_id: p.client, client_secret: p.secret(), ...extra });
  const person = identify(p, claims(tokens.id_token), nonce);
  if (p.name === "apple" && typeof tokens.refresh_token === "string") person.apple = { client: p.client, token: tokens.refresh_token };
  return person;
}

/** Withdraws our access to the Apple account of a deleted user. Apple requires it. */
export async function revoke(env: Settings, access: { client: string; token: string }[]): Promise<void> {
  for (const { client, token } of access) {
    try {
      await post(`${APPLE}/auth/revoke`, { client_id: client, client_secret: appleSecret(env, client), token, token_type_hint: "refresh_token" });
    } catch (e) { console.warn("Apple access was not revoked:", String(e)); }
  }
}

async function post(url: string, form: Record<string, string>): Promise<Record<string, unknown>> {
  let r: Response;
  try {
    r = await fetch(url, { method: "POST", body: new URLSearchParams(form), headers: { Accept: "application/json" }, signal: AbortSignal.timeout(15_000) });
  } catch (e) { throw new SsoError("failed", `token endpoint: ${e}`); }
  const body = await r.text();
  if (!r.ok) throw new SsoError("failed", `token endpoint: ${r.status} ${body.slice(0, 500)}`);
  try { return JSON.parse(body || "{}"); } catch { throw new SsoError("failed", "token endpoint: no JSON"); }
}

/** The token comes straight from the provider over TLS in exchange for our client secret, so OpenID Connect Core 3.1.3.7 lets
 *  the server certificate stand in for the token signature. Never pass in a token that arrived any other way. */
function claims(token: unknown): Record<string, unknown> {
  try { return JSON.parse(Buffer.from(String(token).split(".")[1], "base64url").toString()); } catch { throw new SsoError("failed", "malformed id_token"); }
}

const yes = (v: unknown): boolean => v === true || v === 1 || v === "true" || v === "1";
const same = (a: string, b: string): boolean => a.length === b.length && timingSafeEqual(Buffer.from(a), Buffer.from(b));

/** Checks the claims of the token and works out whose account this is. */
export function identify(p: Pick<Provider, "name" | "client" | "tenant">, c: Record<string, unknown>, nonce: string): Person {
  if (c.aud !== p.client || !same(String(c.nonce ?? ""), nonce)) throw new SsoError("failed", "id_token is not for this sign-in");
  if (typeof c.exp !== "number" || c.exp < now() - 60) throw new SsoError("failed", "id_token has expired");
  let email = String(c.email ?? "").trim().toLowerCase();

  if (p.name === "google" || p.name === "apple") {
    if (!(p.name === "google" ? ["https://accounts.google.com", "accounts.google.com"] : [APPLE]).includes(String(c.iss)) || !c.sub) throw new SsoError("failed", "wrong issuer");
    const verified = email.includes("@") && yes(c.email_verified);
    const ownsDomain = p.name === "google" && verified && String(c.hd ?? "").toLowerCase() === domainOf(email);
    return { subject: String(c.sub), email, verified, ownsDomain, ownsMailbox: ownsDomain || (verified && (p.name === "google" ? GOOGLE_MAIL : APPLE_MAIL).includes(domainOf(email))) };
  }

  const tid = String(c.tid ?? "").toLowerCase(), oid = String(c.oid ?? "").toLowerCase();
  if (!GUID.test(tid) || !oid || c.iss !== `https://login.microsoftonline.com/${tid}/v2.0`) throw new SsoError("failed", "wrong issuer");
  const own = tid === p.tenant, personal = tid === PERSONAL_TENANT;
  if ((GUID.test(p.tenant) && !own) || (p.tenant === "consumers" && !personal) || (p.tenant === "organizations" && personal)) throw new SsoError("not_allowed", `tenant ${tid}`);
  email ||= String(c.preferred_username ?? "").trim().toLowerCase();
  // The administrator of any other organization can write any address into the email claim. It is trusted only from our own
  // tenant, from personal accounts, or when Microsoft confirms that the tenant owns the domain.
  const vouched = own || (!personal && yes(c.xms_edov)), has = email.includes("@");
  return { subject: `${tid}:${oid}`, email, verified: has && (personal || vouched), ownsDomain: has && vouched, ownsMailbox: has && (vouched || (personal && MICROSOFT_MAIL.includes(domainOf(email)))) };
}
