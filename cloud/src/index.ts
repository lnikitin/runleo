import type { Account } from "./account";
import { type Attachment, PART, SEAL } from "./attachment";
import type { Name } from "./name";
import { services } from "./push";
import type { Space } from "./space";
import * as sso from "./sso";
import { checkSize, json, protocols, random, readToken, Refusal, type Settings, sha256, text, tokenOf, webUrl, wordOf } from "./tools";

export { Account } from "./account";
export { Attachment } from "./attachment";
export { Name } from "./name";
export { Space } from "./space";

export interface Env extends Settings {
  ACCOUNT: DurableObjectNamespace<Account>;
  NAME: DurableObjectNamespace<Name>;
  SPACE: DurableObjectNamespace<Space>;
  ATTACHMENT: DurableObjectNamespace<Attachment>;
  /** The parts of the files of tasks. Without it there are no files. */
  FILES?: R2Bucket;
  ASSETS?: Fetcher;
  SIGN_IN?: RateLimit;
  VISIT?: RateLimit;
}

const VERSION = "1.3.0";
let secret: Uint8Array | undefined; // kept while this copy of the program runs

const account = (env: Env, id: string) => env.ACCOUNT.get(env.ACCOUNT.idFromName(id));
const name = (env: Env, key: string) => env.NAME.get(env.NAME.idFromName(key));
const space = (env: Env, id: string) => env.SPACE.get(env.SPACE.idFromName(id));
const newAccount = (): string => random(16);

async function sealing(env: Env): Promise<Uint8Array> {
  return (secret ??= new Uint8Array(await name(env, "secret").secret()));
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const web = webUrl(env), allowed = web !== "" && request.headers.get("Origin") === new URL(web).origin;
    if (allowed && request.method === "OPTIONS") {
      return forWeb(new Response(null, { status: 204, headers: { "Access-Control-Allow-Methods": "GET, POST, PUT", "Access-Control-Allow-Headers": "authorization, content-type", "Access-Control-Max-Age": "86400" } }), web);
    }
    const response = await answer(request, env, ctx);
    if (response.status === 101) return response;
    return allowed ? forWeb(safe(response), web) : safe(response);
  },
} satisfies ExportedHandler<Env>;

/** Headers that keep a browser from doing more with an answer than it is meant for. */
function safe(response: Response): Response {
  const own = new Response(response.body, response);
  for (const [name, value] of Object.entries({
    "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "Strict-Transport-Security": "max-age=31536000",
    "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'",
  })) if (!own.headers.has(name)) own.headers.set(name, value);
  return own;
}

/** The caller's address; an IPv6 user owns a whole /64 network. Cloudflare sets the header itself. */
function address(request: Request): string {
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  if (!ip.includes(":")) return ip;
  const [head, tail] = ip.split("::"), first = head ? head.split(":") : [], last = tail ? tail.split(":") : [];
  return [...first, ...Array<string>(tail === undefined ? 0 : 8 - first.length - last.length).fill("0"), ...last].slice(0, 4).join(":");
}

/** Lets the pages of the web version, and nobody else's, read the answer. */
function forWeb(response: Response, web: string): Response {
  const own = new Response(response.body, response);
  own.headers.set("Access-Control-Allow-Origin", new URL(web).origin);
  own.headers.append("Vary", "Origin");
  return own;
}

async function answer(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  try {
    return await route(request, env, ctx);
  } catch (e) {
    if (e instanceof Refusal) return e.response;
    console.error(String(e instanceof Error ? e.stack : e));
    return Response.json({ detail: "Internal error" }, { status: 500 });
  }
}

async function route(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(request.url), path = `${request.method} ${url.pathname}`;
  // What anybody may ask for without a token. The rest is limited for each account.
  if (/^\/api\/(login|oauth|admin)/.test(url.pathname) && env.SIGN_IN && !(await env.SIGN_IN.limit({ key: address(request) })).success)
    throw new Refusal(429, "Too many sign-ins from this network, try again in a minute", { "Retry-After": "60" });
  // Nothing that comes here would ever get to the devices that have gone over already.
  if (env.ASTERLEO_MOVED && url.pathname.startsWith("/api/") && !/^\/api\/(health|admin)$/.test(url.pathname)) throw new Refusal(410, "The server has moved", {}, { moved: env.ASTERLEO_MOVED });
  switch (path) {
    case "GET /api/health": return Response.json({ app: "asterleo", version: VERSION });
    case "GET /api/auth": return Response.json({ providers: Object.keys(sso.providers(env)), apple: sso.appleReady(env), terms: !!(env.ASTERLEO_OPERATOR && env.ASTERLEO_CONTACT), todo: sso.todoImport(env), web: webUrl(env), protocols: protocols(env), push: services(env) });
    case "POST /api/sync": case "POST /api/key": case "GET /api/live": case "POST /api/logout": case "POST /api/logout/all": case "POST /api/push": {
      // The account checks the token itself. Nothing here depends on how many accounts there are.
      const token = readToken(tokenOf(request));
      if (!token) throw new Refusal(401, "Sign-in required");
      return account(env, token.account).fetch(request);
    }
    case "POST /api/login": return login(request, env);
    case "POST /api/account/delete": {
      const token = tokenOf(request), id = readToken(token)?.account;
      if (!id || !(await account(env, id).check(token))) throw new Refusal(401, "Sign-in required");
      await erase(env, ctx, id);
      return Response.json({ ok: true });
    }
    case "POST /api/oauth/token": {
      const body = await json(request), id = sso.openCode(await sealing(env), text(body, "code", 1000), text(body, "verifier", 200));
      const issued = id && (await account(env, id).issueToken(text(body, "device_name", 1000, "")));
      if (!issued) throw new Refusal(401, "The sign-in code is invalid or has expired");
      return Response.json(issued);
    }
    case "POST /api/oauth/apple": {
      if (!sso.appleReady(env)) throw new Refusal(404, "This sign-in method is off");
      const body = await json(request);
      try {
        const id = await signIn(env, "apple", await sso.finishNative(env, text(body, "code", 2000), text(body, "nonce", 200)));
        return Response.json(await account(env, id).issueToken(text(body, "device_name", 1000, "")));
      } catch (e) {
        if (!(e instanceof sso.SsoError)) throw e;
        console.warn(`apple sign-in refused (${e.code}): ${e.message}`);
        throw new Refusal(403, e.code);
      }
    }
    case "POST /api/admin": return Response.json(await administer(request, env, ctx));
  }
  const part = /^(GET|PUT) \/api\/files\/([^/]+)\/(\d{1,9})$/.exec(path);
  if (part) return movePart(request, env, part[2], Number(part[3]));
  if (url.pathname === "/api/files" || url.pathname.startsWith("/api/files/")) {
    const token = readToken(tokenOf(request));
    if (!token) throw new Refusal(401, "Sign-in required");
    return account(env, token.account).fetch(request);
  }
  const shared = /^\/api\/spaces(?:\/([^/]+)(?:\/(?:join|key|open|leave|sync|live))?)?$/.exec(url.pathname);
  if (shared) return toSpace(request, env, shared[1]);
  const oauth = /^(GET|POST) \/api\/oauth\/(start|callback)\/(google|microsoft|apple)$/.exec(path);
  if (oauth && sso.providers(env)[oauth[3]]) {
    if (oauth[2] === "start" && oauth[1] === "GET") return begin(request, env, oauth[3]);
    if (oauth[2] === "callback" && (oauth[1] === "POST") === (oauth[3] === "apple")) return finish(request, env, oauth[3]);
  }
  if (url.pathname.startsWith("/api/") || !env.ASSETS) throw new Refusal(404, "Not Found");
  return env.ASSETS.fetch(request);
}

// ---------- Files ----------

/** Sends a part of a file to the bucket, or gets it from there. */
async function movePart(request: Request, env: Env, id: string, n: number): Promise<Response> {
  const token = readToken(tokenOf(request)), gets = request.method === "GET";
  if (!token) throw new Refusal(401, "Sign-in required");
  if (!/^[0-9a-f]{32}$/.test(id)) throw new Refusal(422, "id is wrong");
  const file = env.ATTACHMENT.get(env.ATTACHMENT.idFromName(id)), key = `${id}/${n}`;
  const [who, may] = await Promise.all([account(env, token.account).mover(tokenOf(request)), gets ? file.readable(token.account) : file.expects(token.account, n)]);
  if (who === "stranger") throw new Refusal(401, "Sign-in required");
  if (who === "busy") throw new Refusal(429, "Too many requests", { "Retry-After": "5" });
  const nothing = new Refusal(404, "There is no such file");
  if (!may || !env.FILES) throw nothing;
  if (gets) {
    const found = await env.FILES.get(key);
    if (!found) throw nothing;
    return new Response(found.body, { headers: { "Content-Type": "application/octet-stream", "Content-Length": String(found.size), "Cache-Control": "no-store" } });
  }
  if (checkSize(request, PART + SEAL) !== may) throw new Refusal(422, "length is wrong");
  const data = await request.arrayBuffer();
  if (data.byteLength !== may) throw new Refusal(400, "The connection has broken off");
  await env.FILES.put(key, data);
  if (await file.arrived(n)) return Response.json({ ok: true });
  await env.FILES.delete(key);
  throw nothing;
}

// ---------- Shared lists ----------

const LIST = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;

/** Finds out who asks, and hands the request on to the list. [id] is missing when a new one is made. */
async function toSpace(request: Request, env: Env, id?: string): Promise<Response> {
  const body = id || request.method !== "POST" ? undefined : await json(request), who = tokenOf(request), word = wordOf(request);
  id ??= body && text(body, "id", 36);
  if (!id || !LIST.test(id)) throw new Refusal(body ? 422 : 404, body ? "id is wrong" : "Not Found");
  const inner = body ? new Request(new URL(`/api/spaces/${id}`, request.url), { method: "POST", headers: request.headers, body: JSON.stringify(body) }) : new Request(request);
  inner.headers.delete("Asterleo-Account");
  inner.headers.set("Asterleo-Word", word);
  if (word) {
    if (env.VISIT && !(await env.VISIT.limit({ key: address(request) })).success) throw new Refusal(429, "Too many requests", { "Retry-After": "20" });
    if (!/\/(sync|live)$/.test(new URL(request.url).pathname)) throw new Refusal(401, "Sign-in required");
    return space(env, id).fetch(inner);
  }
  const token = readToken(who), known = token ? await account(env, token.account).enter(who, body || inner.url.endsWith("/join") ? id : undefined) : "stranger";
  if (known === "stranger") throw new Refusal(401, "Sign-in required");
  if (known === "full") throw new Refusal(507, "There is no room for more");
  inner.headers.set("Asterleo-Account", token!.account);
  return space(env, id).fetch(inner);
}

// ---------- Sign-in ----------

async function login(request: Request, env: Env): Promise<Response> {
  const body = await json(request), user = name(env, `user:${text(body, "username", 100).trim().toLowerCase()}`), password = text(body, "password", 1000);
  if (!(await user.attempt(address(request)))) throw new Refusal(429, "Too many attempts, try again in 15 minutes");
  const id = await user.account();
  if (!id) await user.pretend(password);
  const issued = id && (await account(env, id).login(password, text(body, "device_name", 1000, "")));
  if (!issued) throw new Refusal(401, "Wrong username or password");
  await user.succeeded(address(request));
  return Response.json(issued);
}

const PRIVATE = { "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" };

async function begin(request: Request, env: Env, provider: string): Promise<Response> {
  try {
    const { url, cookie } = sso.start(env, await sealing(env), sso.publicUrl(env, request), provider, new URL(request.url).searchParams);
    return new Response(null, { status: 302, headers: { ...PRIVATE, Location: url, "Set-Cookie": cookie } });
  } catch (e) {
    if (e instanceof sso.SsoError) throw new Refusal(400, e.message);
    throw e;
  }
}

async function finish(request: Request, env: Env, provider: string): Promise<Response> {
  // Apple returns with a POST request from its own page.
  if (request.method === "POST") checkSize(request);
  const q = request.method === "POST" ? new URLSearchParams(await request.text()) : new URL(request.url).searchParams;
  const state = q.get("state") ?? "", code = q.get("code"), error = q.get("error"), flow = sso.readFlow(await sealing(env), request, provider, state);
  if (!flow) return page((request.headers.get("Accept-Language") ?? "").slice(0, 2));
  let url: string;
  try {
    if (error || !code) throw new sso.SsoError(["access_denied", "user_cancelled_authorize"].includes(error ?? "") ? "cancelled" : "failed", `provider error: ${JSON.stringify(error?.slice(0, 100))}`);
    const id = await signIn(env, provider, await sso.finish(env, sso.publicUrl(env, request), flow, code));
    url = sso.appUrl(flow, { code: sso.sealCode(await sealing(env), id, flow.challenge) });
  } catch (e) {
    if (!(e instanceof sso.SsoError)) throw e;
    console.warn(`${provider} sign-in refused (${e.code}): ${e.message}`);
    url = sso.appUrl(flow, { error: e.code });
  }
  const response = url.startsWith("http") ? new Response(null, { status: 302, headers: { ...PRIVATE, Location: url } }) : page(flow.language, url);
  response.headers.append("Set-Cookie", `${sso.cookieName(state)}=; Max-Age=0; Path=/api/oauth`);
  return response;
}

/** Finds or creates the account of a person. Every step may be repeated: if one of them fails, the next sign-in goes on from there. */
async function signIn(env: Env, provider: string, person: sso.Person): Promise<string> {
  sso.checkAllowed(env, person);
  const key = `${provider}:${person.subject}`, own = name(env, key);
  let id = await own.account(), label = person.email;
  const names = [key];
  if (!id) {
    if (sso.isTrusted(env, person)) {
      id = await name(env, `email:${person.email}`).claim(newAccount());
      names.push(`email:${person.email}`);
    } else {
      // The address is not proven, so the account must never look like that of the real owner.
      id = newAccount();
      label = `${person.email.slice(0, 80) || "account"} (${provider[0].toUpperCase()}${provider.slice(1)} ${id.slice(0, 4)})`;
    }
    id = await own.claim(id);
  }
  const { disabled, created } = await account(env, id).ensure(label, sso.isTrusted(env, person) ? person.email : null, names, person.apple);
  if (disabled) throw new sso.SsoError("disabled", person.email);
  if (created) await name(env, "accounts").count(1);
  return id;
}

async function erase(env: Env, ctx: ExecutionContext, id: string): Promise<void> {
  const { names, apple, spaces } = await account(env, id).erase();
  for (const s of spaces) await space(env, s).forgetAccount(id);
  for (const n of names) await name(env, n).release(id);
  if (names.length) await name(env, "accounts").count(-1);
  ctx.waitUntil(sso.revoke(env, apple));
}

/** The last page in the browser: returns to the app or asks to start again. */
function page(language: string, url = ""): Response {
  const [done, button, again] = ({
    ru: ["Вернитесь в Asterleo", "Открыть Asterleo", "Ссылка для входа устарела. Начните вход в приложении заново."],
    uz: ["Asterleo’ga qayting", "Asterleo’ni ochish", "Kirish havolasi eskirgan. Ilovada qaytadan boshlang."],
  } as Record<string, string[]>)[language] ?? ["Return to Asterleo", "Open Asterleo", "This sign-in link has expired. Start again in the app."];
  // Browsers may block the automatic switch to an app, hence the button. The address holds nothing but letters, digits and %.
  const nonce = random(16), body = url ? `<h1>${done}</h1><a href="${url.replace(/&/g, "&amp;")}">${button}</a><script nonce="${nonce}">location.replace(${JSON.stringify(url)})</script>` : `<h1>${again}</h1>`;
  return new Response(
    `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Asterleo</title><style>body{font:18px system-ui,sans-serif;text-align:center;margin:20vh 24px;color:#17211f;background:#f5fbf9}h1{font-size:24px}a{display:inline-block;margin-top:16px;padding:14px 28px;border-radius:28px;background:#0f766e;color:#fff;text-decoration:none}</style>${body}`,
    { status: url ? 200 : 400, headers: { ...PRIVATE, "Content-Type": "text/html; charset=utf-8",
      "Content-Security-Policy": `default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-${nonce}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'` } });
}

// ---------- Administration ----------

function moment(body: Record<string, unknown>): number {
  const time = Date.parse(text(body, "time", 40));
  if (!time) throw new Refusal(422, "time is wrong");
  return time;
}

/** For cloud/admin.mjs. [name] is an email address or the name of a user with a password. */
async function administer(request: Request, env: Env, ctx: ExecutionContext): Promise<object> {
  if (!env.ADMIN_TOKEN || env.ADMIN_TOKEN.length < 24 || !sha256(tokenOf(request)).equals(sha256(env.ADMIN_TOKEN))) throw new Refusal(404, "Not Found");
  const body = await json(request), action = text(body, "action", 20);
  if (action === "stats") return { accounts: await name(env, "accounts").count(0) };
  const who = text(body, "name", 200).trim().toLowerCase();
  if (action === "add") {
    const password = text(body, "password", 1000);
    if (password.length < 8 || !who) throw new Refusal(422, "The password must have at least 8 characters");
    const id = await name(env, `user:${who}`).claim(newAccount()), user = account(env, id);
    if ((await user.ensure(who, null, [`user:${who}`])).created) await name(env, "accounts").count(1);
    await user.setPassword(password);
    return { ok: true };
  }
  if (action === "rewind" && LIST.test(who)) {
    await space(env, who).rewind(moment(body)).catch(() => null);
    return { ok: true };
  }
  const id = (await name(env, `email:${who}`).account()) ?? (await name(env, `user:${who}`).account());
  if (!id) throw new Refusal(404, "There is no such user");
  switch (action) {
    case "show": return { account: id, ...(await account(env, id).stats()) };
    case "disable": case "enable": return { ok: await account(env, id).setDisabled(action === "disable") };
    case "delete": await erase(env, ctx, id); return { ok: true };
    case "storage": return { ok: await account(env, id).setStorage(typeof body.mb === "number" && body.mb >= 0 ? body.mb * PART : null) };
    case "rewind": await account(env, id).rewind(moment(body)).catch(() => null); return { ok: true }; // the object stops in the middle of the call
  }
  throw new Refusal(422, "There is no such action");
}
