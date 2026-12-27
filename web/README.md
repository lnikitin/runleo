# The web version

Asterleo in a browser: the same lists and tasks, the same encryption, the same speed. It can be installed as an app of its own, and it opens and works without a connection.

## How it protects the tasks

A page in a browser is easier to attack than an installed app, because its program comes from a server each time. This one is built to leave as little of that as possible.

| Danger | What is done about it |
| --- | --- |
| Somebody gets into the sync server | It has only encrypted rows, and it does not deliver the program: the web version lives at another address, with nothing but files. |
| Somebody puts a foreign script into the page | The page may load programs only from its own address, and only the ones whose checksums are written into it (`Content-Security-Policy`, `integrity`, Trusted Types). It may talk only to the sync server and, for the import, to Microsoft. |
| A script or an extension looks for the key | The key lies in the key store of the browser and cannot be read, only used. Not even this program can show it again after you have saved the recovery code. |
| Somebody copies the files of the browser | The tasks are stored encrypted, with a second key that does not leave the browser either. |
| A file is swapped on a server or on the way | The browser keeps the program and starts the kept one, without asking the server. Another version is taken over only as a whole and only if every file has the checksum from the build: when you press **Update**, or when all windows of Asterleo have been closed. |
| Somebody else uses the same computer | Signing out erases the tasks and the keys. |

What remains: whoever controls the address of the web version could publish a changed program, and an extension that may read every page sees what you see. If that matters to you, use an app for the computer or the phone: they do not have this weakness.

Reminders appear while Asterleo is open in the browser, in a window or installed. The apps for the phone and the computer show them always.

## On your own server

The Docker image contains the web version. It opens at `https://YOUR_DOMAIN/app/`. Browsers encrypt only on pages with HTTPS, so `http://192.168.…` does not work; a server in [Tailscale](https://tailscale.com/kb/1312/serve) gets a certificate with `tailscale serve`.

## For the public service

Put it at an address of its own, for example `app.example.com` next to `api.example.com`. The files cost nothing on Cloudflare, however many people use them.

1. Set up [the server](../cloud/README.md) first: the web version uses the same token and account.
2. Add the variable `ASTERLEO_WEB_DOMAIN` with the address without `https://`, for example `app.example.com`.
3. Run the workflow **cloud**, so that the server lets this address in, and then the workflow **web**. It tests the program in Chrome, Firefox and the engine of Safari, publishes it and compares what is published with what was built.

If the server gets [another address](../README.md#new-addresses-versions-and-protocols), publish the web version with the new one, but at the same place as before: the browser keeps the tasks and the key only for that address. The new version takes the account along, and nobody has to sign in again.

With a server of your own and the web version somewhere else, set `ASTERLEO_WEB_URL=https://app.example.com` in `.env`.

**Import from Microsoft To Do.** In the app registration at [Microsoft Entra](https://entra.microsoft.com) open **Authentication**, add the platform **Single-page application** and enter the address of the web version with a slash at the end: `https://app.example.com/` or `https://YOUR_DOMAIN/app/`.

## Development

```
npm ci
npm run check                                    # types
npm test                                         # the rules that all apps share
ASTERLEO_SHOTS=/tmp/shots node tests/walk.ts       # through the whole program in a real browser, with pictures
ASTERLEO_CHROME=/usr/bin/google-chrome node tests/speed.ts 3000
ASTERLEO_SERVER=https://api.example.com npm run build    # makes the folder dist
```

`src/core` is the same core as in the other apps: data, encryption, sync. It knows nothing about the browser and is tested in Node against `server/tests/chaos.py`. The words, icons and themes come from the other apps through `tools/shared.py`. The only library in the program is [Preact](https://preactjs.com).
