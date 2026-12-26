import { useEffect, useState } from "preact/hooks";
import { SERVER } from "../app.ts";
import { tr } from "../words.ts";
import { Button, Problem, useApp } from "./parts.tsx";

export function SignIn() {
  const app = useApp(), { options, busy, problem, visiting } = app.state, [name, setName] = useState(""), [password, setPassword] = useState(""), [typing, setTyping] = useState(false);
  useEffect(() => void app.loadOptions(), []);
  const providers = options?.providers.filter((p) => p === "google" || p === "microsoft" || p === "apple") ?? [], names: Record<string, string> = { google: tr("Continue with Google"), microsoft: tr("Continue with Microsoft"), apple: tr("Continue with Apple") };
  const withPassword = !!options && (typing || !providers.length);
  return (
    <main class="sign-in">
      <h1>Asterleo</h1><p>{visiting?.look ? tr("To join “{0}”, sign in", visiting.look.name) : tr("Tasks, lists and reminders on your phone and computer")}</p>
      <div class="card">
        <Problem />
        {!options && (busy ? <span class="spinner" role="status" aria-label={tr("Connecting…")} /> : <Button kind="main" onClick={() => void app.loadOptions()}>{tr("Try again")}</Button>)}
        {options && !withPassword && providers.map((p) => <Button key={p} disabled={busy} onClick={() => app.signInWith(p)}>{names[p]}</Button>)}
        {withPassword && (
          <form onSubmit={(e) => (e.preventDefault(), void app.signIn(name, password))}>
            <input class="field" name="username" placeholder={tr("Username")} aria-label={tr("Username")} value={name} autocomplete="username" autocapitalize="none" required disabled={busy} onInput={(e) => setName(e.currentTarget.value)} />
            <input class="field" name="password" type="password" placeholder={tr("Password")} aria-label={tr("Password")} value={password} autocomplete="current-password" required disabled={busy} onInput={(e) => setPassword(e.currentTarget.value)} />
            <Button kind="main" type="submit" disabled={busy}>{busy ? tr("Connecting…") : tr("Sign in")}</Button>
          </form>
        )}
        {options && providers.length > 0 && <Button kind="link" onClick={() => (setTyping(!typing), problem && app.update({ problem: "" }))}>{typing ? tr("Back") : tr("Sign in with a password")}</Button>}
        {visiting && <Button kind="link" onClick={() => app.update({ visiting: { ...visiting, signIn: false }, problem: "" })}>{tr("Not now")}</Button>}
        {options?.terms && <div class="links"><a href={`${SERVER}/terms`} target="_blank" rel="noreferrer">{tr("Terms of service")}</a><a href={`${SERVER}/privacy`} target="_blank" rel="noreferrer">{tr("Privacy policy")}</a></div>}
      </div>
    </main>
  );
}
