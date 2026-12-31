import { type Settings, jwt } from "./tools";

/**
 * Wakes up the phones of the members of a shared list when one of them has added or completed a task. Apple and Google learn nothing but
 * the moment: the message has no list, no name and no text. The app fetches the change, opens it with the key that only the
 * members have, and shows what has happened.
 */
export type Phone = { service: "apple" | "google"; /** The device token of Apple, or the Firebase installation ID */ token: string; sandbox: number };

/** What an Android app needs to know of the Firebase project. None of this is a secret. */
type Firebase = { project: string; app: string; key: string; sender: string };

const DAY = 24 * 3600;
const now = () => Math.floor(Date.now() / 1000);

function firebase(env: Settings): Firebase | null {
  if (!env.FIREBASE_APP || !env.FIREBASE_KEY) return null;
  const { project, app, key, sender } = JSON.parse(env.FIREBASE_APP) as Firebase;
  return { project, app, key, sender };
}

/** Which phones can be woken up, for the apps */
export function services(env: Settings): { apple: boolean; google: Firebase | null } {
  return { apple: env.APPLE_PUSH === "on" && !!(env.APPLE_TEAM_ID && env.APPLE_KEY_ID && env.APPLE_PRIVATE_KEY), google: firebase(env) };
}

// Kept while this copy of the program runs: Apple does not want a new one more often than every 20 minutes.
let apple = { text: "", at: 0 }, google = { text: "", until: 0 };

function appleToken(env: Settings): string {
  if (apple.at < now() - 40 * 60) apple = { text: jwt({ alg: "ES256", kid: env.APPLE_KEY_ID }, { iss: env.APPLE_TEAM_ID, iat: now() }, env.APPLE_PRIVATE_KEY!), at: now() };
  return apple.text;
}

async function googleToken(env: Settings): Promise<string> {
  if (google.until > now() + 60) return google.text;
  const { client_email, private_key } = JSON.parse(env.FIREBASE_KEY!) as Record<string, string>;
  const aud = "https://oauth2.googleapis.com/token", scope = "https://www.googleapis.com/auth/firebase.messaging";
  const assertion = jwt({ alg: "RS256", typ: "JWT" }, { iss: client_email, scope, aud, iat: now(), exp: now() + 3600 }, private_key);
  const r = await fetch(env.TEST_PUSH ? `${env.TEST_PUSH}/token` : aud, { method: "POST", body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion }), signal: AbortSignal.timeout(10_000) });
  if (!r.ok) throw new Error(`Google does not take the key: ${r.status} ${(await r.text()).slice(0, 300)}`);
  const { access_token, expires_in } = await r.json<{ access_token: string; expires_in: number }>();
  google = { text: access_token, until: now() + expires_in };
  return access_token;
}

/** False if the app is not on this phone any more. */
export async function wake(env: Settings, phone: Phone): Promise<boolean> {
  const can = services(env);
  let url: string, headers: Record<string, string>, body: object;
  if (phone.service === "apple") {
    if (!can.apple) return true;
    url = `${env.TEST_PUSH || (phone.sandbox ? "https://api.sandbox.push.apple.com" : "https://api.push.apple.com")}/3/device/${phone.token}`;
    headers = { authorization: `bearer ${appleToken(env)}`, "apns-topic": env.APPLE_BUNDLE_ID || "io.github.lnikitin.asterleo", "apns-push-type": "alert", "apns-priority": "10", "apns-expiration": `${now() + DAY}` };
    // The text is shown if the app has no time to find out more. The phone takes it from the app, in the language of the user.
    body = { aps: { alert: { "loc-key": "Something has changed in your shared lists" }, sound: "default", "mutable-content": 1 } };
  } else {
    if (!can.google) return true;
    url = `${env.TEST_PUSH || "https://fcm.googleapis.com"}/v1/projects/${can.google.project}/messages:send`;
    headers = { authorization: `Bearer ${await googleToken(env)}` };
    body = { message: { fid: phone.token, data: { shared: "1" }, android: { priority: "HIGH", ttl: `${DAY}s`, collapse_key: "shared" } } };
  }
  const r = await fetch(url, { method: "POST", headers: { ...headers, "content-type": "application/json" }, body: JSON.stringify(body), signal: AbortSignal.timeout(10_000) });
  const said = r.ok ? "" : await r.text();
  if (r.ok) await r.body?.cancel();
  const gone = phone.service === "apple" ? r.status === 410 || said.includes("BadDeviceToken") || said.includes("DeviceTokenNotForTopic") : r.status === 404 || said.includes("UNREGISTERED") || said.includes("SENDER_ID_MISMATCH");
  if (!r.ok && !gone) console.warn(`${phone.service} did not take a message: ${r.status} ${said.slice(0, 300)}`);
  return !gone;
}
