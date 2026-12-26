"""Public pages: home, privacy policy and terms of service.

They are on when the operator is named in RUNLEO_OPERATOR and RUNLEO_CONTACT. The privacy policy describes what this
program actually does: update it together with the code.
"""

from __future__ import annotations

import html
import os
import secrets

from fastapi import APIRouter, HTTPException
from fastapi.responses import HTMLResponse

from . import maintenance

router = APIRouter()
UPDATED = "26 December 2026"
SOURCE = "https://github.com/lnikitin/runleo"

STYLE = """body{font:17px/1.6 system-ui,sans-serif;color:#17211f;background:#f5fbf9;margin:0}
main{max-width:680px;margin:0 auto;padding:48px 24px}h1{font-size:34px;line-height:1.2;margin:0 0 16px}
h2{font-size:20px;margin:32px 0 8px}a{color:#0f766e}nav,footer{font-size:15px}nav a,footer a{margin-right:20px}
nav{margin-bottom:40px}footer{margin-top:56px;border-top:1px solid #cfdedb;padding-top:20px}
.button{display:inline-block;margin:20px 0;padding:14px 28px;border-radius:28px;background:#0f766e;color:#fff;
text-decoration:none}@media(prefers-color-scheme:dark){body{color:#e4efec;background:#101917}a{color:#5eead4}
.button{background:#5eead4;color:#10201d}footer{border-color:#33433f}}"""


def _operator() -> tuple[str, str]:
    return (html.escape(os.environ.get("RUNLEO_OPERATOR", "").strip()),
            html.escape(os.environ.get("RUNLEO_CONTACT", "").strip()))


def policy(nonce: str) -> str:
    """What our own pages may do: show their style and run the one script with this nonce."""
    return f"default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-{nonce}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"


def enabled() -> bool:
    return all(_operator())


def _page(title: str, body: str) -> HTMLResponse:
    if not enabled():
        raise HTTPException(404, "Not Found")
    operator, contact = _operator()
    return HTMLResponse(f"""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width"><title>{title}</title><style>{STYLE}</style><main>
<nav><a href="/">RunLeo</a><a href="/privacy">Privacy policy</a><a href="/terms">Terms of service</a></nav>
{body}
<footer>RunLeo is run by {operator}. Contact: <a href="mailto:{contact}">{contact}</a></footer></main></html>""",
        headers={"Content-Security-Policy": policy(secrets.token_urlsafe(16))})


@router.get("/", response_class=HTMLResponse)
def home() -> HTMLResponse:
    return _page("RunLeo: a to-do list for your computer and phone", f"""
<h1>A to-do list for your computer and phone</h1>
<p>RunLeo keeps your lists, tasks, steps, notes, due dates and reminders in sync between your computer and your phone.
It works offline and sends your changes when you are back online.</p>
<p>Plan the day in My Day, see everything with a date in Planned, group your lists and set tasks to repeat.
The app is available in English, Russian and Uzbek.</p>
<a class="button" href="{SOURCE}/releases/latest">Download the apps</a>
<h2>Signing in</h2>
<p>You sign in with a Google, Microsoft or Apple account. RunLeo uses it only to recognize you: it receives your account ID
and email address, and has no access to your mail, files, calendar or contacts.</p>
<h2>Your data</h2>
<p>Your tasks are encrypted on your device, and only your devices have the key: nobody else can read them, not even we.
There are no ads and no tracking. You can delete your account and all your tasks at any time in the app settings.
Details are in the <a href="/privacy">privacy policy</a>.</p>""")


@router.get("/privacy", response_class=HTMLResponse)
def privacy() -> HTMLResponse:
    operator, contact = _operator()
    keep = maintenance.backups_to_keep()
    copies = f" Daily backup copies are kept for {keep} days, after which your data disappears from them too." if keep else ""
    return _page("RunLeo privacy policy", f"""
<h1>Privacy policy</h1><p>Last updated: {UPDATED}. This policy covers the RunLeo apps and this website.
{operator} runs the service and is responsible for your data.</p>
<h2>What we store</h2><ul>
<li><b>Your account:</b> the email address and account ID that Google, Microsoft or Apple give us when you sign in.
With Apple you can hide your address: then we receive one that Apple creates for RunLeo.
We never receive your password.</li>
<li><b>Your content:</b> the lists, tasks, steps, notes, dates and reminders that you create, encrypted. The server has no
key to them. It can only see how many entries you have, how large they are and when they change.</li>
<li><b>Your devices:</b> the name of each device you sign in on and when it last connected.</li>
<li><b>Technical logs:</b> IP addresses, times and types of requests, and email addresses of refused sign-ins.
Logs are limited in size, and old entries are overwritten.</li></ul>
<h2>What we use it for</h2>
<p>To sign you in, to sync your tasks between your devices, and to keep the service running and secure. We do not sell
your data, show ads, build profiles or use analytics. Information received from Google, Microsoft and Apple is used only for
signing you in.</p>
<h2>Who can see it</h2>
<p>Only you. The app encrypts your tasks on your device before it sends them, and the key never leaves your devices. We
cannot read your tasks, and neither can our hosting provider, somebody who breaks into the server, or an authority that asks
us for the data. The data is stored on servers of our hosting provider. We give the encrypted data and what we know about
your account to nobody unless the law requires it.</p>
<p>This also means that we cannot restore your tasks if you lose all your devices and the recovery code.</p>
<h2>Import from Microsoft To Do</h2>
<p>If you import your tasks, your device asks Microsoft for them directly. We receive neither the tasks nor the permission to
read them, and the app forgets that permission right after the import.</p>
<h2>Claude, ChatGPT and other assistants</h2>
<p>The apps for the computer can let an assistant on the same computer work with your tasks. This is off until you turn it on,
and you choose the lists. What the assistant reads goes from your computer to the company behind it, for example Anthropic or
OpenAI, and their rules apply to it. We receive nothing of this.</p>
<h2>In the browser</h2>
<p>The web version uses no cookies for tracking. It keeps your tasks, encrypted, and the key in your browser, until you sign
out.</p>
<h2>How long we keep it</h2>
<p>As long as you have an account. A task you delete is erased from the server at the next sync. To delete
the account with everything in it, open Settings in the app and choose Delete account: this takes effect
immediately.{copies} If you cannot use the app, write to <a href="mailto:{contact}">{contact}</a> from the address of
your account.</p>
<p>The steps are also described on the <a href="/delete-account">account deletion page</a>.</p>
<h2>Your rights</h2>
<p>You can ask for a copy of your data, or ask us to correct or delete it, at
<a href="mailto:{contact}">{contact}</a>. You may also complain to the data protection authority of your country.</p>
<h2>Changes</h2><p>We publish changes on this page and update the date at the top.</p>""")


@router.get("/delete-account", response_class=HTMLResponse)
def delete_account() -> HTMLResponse:
    _, contact = _operator()
    keep = maintenance.backups_to_keep()
    copies = f"<p>Backup copies of the database are kept for {keep} days and then erased.</p>" if keep else ""
    return _page("Delete your RunLeo account", f"""
<h1>Delete your RunLeo account</h1>
<h2>In the app</h2><p>Open RunLeo, go to Settings and choose <b>Delete account</b>. The account is deleted at once.</p>
<h2>Without the app</h2><p>Write to <a href="mailto:{contact}?subject=Delete%20my%20RunLeo%20account">{contact}</a>
from the email address of your account, with the subject &ldquo;Delete my RunLeo account&rdquo;. We delete it within
7 days and reply when it is done.</p>
<h2>What is deleted</h2><p>Your email address and account ID, all lists, tasks, steps, notes and reminders, and the list
of your devices. If you signed in with Apple, we also give up our access to that account.</p>{copies}
<h2>Delete only some data</h2><p>You can delete single tasks and lists in the app and keep the account.</p>""")


@router.get("/terms", response_class=HTMLResponse)
def terms() -> HTMLResponse:
    operator, contact = _operator()
    return _page("RunLeo terms of service", f"""
<h1>Terms of service</h1><p>Last updated: {UPDATED}. By using RunLeo you agree to these terms with {operator}.</p>
<h2>The service</h2><p>RunLeo stores your to-do lists and syncs them between your devices. An account may have limits on
the number of tasks and requests, so that the service works for everyone.</p>
<h2>Your account</h2><p>You are responsible for the Google, Microsoft or Apple account you sign in with and for your recovery
code. Your tasks are encrypted with a key that we do not have: if you lose all your devices and the code, nobody can bring the
tasks back. If you lose a device, use Sign out on all devices in the app settings.</p>
<h2>Your content</h2><p>Your tasks belong to you. You allow us to store them, encrypted, only to provide the
service.</p>
<h2>What is not allowed</h2><p>Do not use RunLeo to break the law, attack or overload the service, or get at other
people's data. We may block accounts that do.</p>
<h2>No guarantees</h2><p>The service is provided as is. We make backup copies, but we cannot promise that it will always
be available or that data will never be lost. Reminders may arrive late or not at all, so do not rely on them
where health, safety or money is at stake. To the extent the law allows, we are not liable for losses caused by
using the service.</p>
<h2>Ending</h2><p>You can stop at any time by deleting your account. If we close the service, we will announce it on this
site in advance, so that you can save your data.</p>
<h2>The program</h2><p>The RunLeo source code is available under the GNU GPL v3 at <a href="{SOURCE}">GitHub</a>.</p>
<h2>Contact</h2><p><a href="mailto:{contact}">{contact}</a></p>""")
