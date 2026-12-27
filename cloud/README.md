# The public server

This folder is the server of the public service. It answers the same requests as [the own server](../README.md#1-server), passes the same tests and stores the same thing: encrypted rows that it cannot read. The difference is where it runs. The own server is one program with one database file, which suits a family or a team. This one runs on Cloudflare and has no central database at all, so there is no machine that has to grow with the number of people.

## How it is built

Every account is a small object of its own (`src/account.ts`) with a private SQLite database, its devices and its live connections. A request carries the address of the object in its token, so it goes straight there and never touches the data of anybody else. A shared list is an object of the same kind (`src/space.ts`) that belongs to nobody alone: it has its own rows, knows which accounts are its members, and tells them when something has changed. A third kind of object (`src/name.ts`) knows which account belongs to a Google, Microsoft or Apple identity or to an email address; it is asked only when somebody signs in.

The files that people add to tasks lie in a bucket of Cloudflare R2, cut into encrypted parts, and every file has a small object (`src/attachment.ts`) that knows which entries need it and erases it 30 days after the last one is gone.

| Question | Answer |
| --- | --- |
| What happens when there are more people? | There are more objects. Cloudflare places and runs them; nothing has to be added by hand. |
| Where does an account live? | In the region where its owner first signed in. A person in Manila gets a database in Asia, a person in Berlin in Europe. |
| What if a data center fails? | Cloudflare keeps every write in several data centers and starts the object in another one. The apps keep working without a connection and send their changes afterwards. |
| What if data is damaged by a mistake? | An account or a shared list can be returned to any moment of the last 30 days: `admin.mjs rewind`. Devices then send again what they have and the server lacks. |
| What if Cloudflare is not an option at all? | The own server speaks the same protocol. The apps can be pointed at another address, and every device holds a full copy of its tasks. |
| What does an idle phone cost? | Nothing. The live connection sleeps between the changes. |

One changed task costs about four written rows, and in a shared list one more for every member. The free plan includes 100,000 written rows a day, which is about 25,000 changes a day; an import of 300 tasks takes about 600 rows. The free plan stops answering when a daily limit is reached and starts again the next day, and the apps send everything then. The paid plan has no such stop.

R2 keeps 10 GB for free, which is about 40 people who use all of their 250 MB, or many more who do not. After that a gigabyte costs $0.015 a month; loading files costs nothing.

## Setting it up

You need a Cloudflare account and a domain that is managed there. The free plan is enough for the start.

1. In Cloudflare open **R2** and turn it on. It may ask for a payment method, although the start is free. The workflow below makes the bucket `asterleo-files` by itself. To run the server without files, remove `r2_buckets` from `wrangler.jsonc` instead: the apps then do not offer them.
2. In Cloudflare open **My profile → API tokens → Create token**, take the template **Edit Cloudflare Workers** and limit it to your account and your domain.
3. In GitHub open **Settings → Secrets and variables → Actions** of this repository and add the values below.
4. Run the workflow **cloud** on the branch `main`. It runs the tests, publishes the server at your domain and waits until it answers.

| Secrets | |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | the token from step 2 |
| `ADMIN_TOKEN` | a long random text for `admin.mjs`, for example from `openssl rand -hex 32`; shorter ones than 24 characters are refused |
| `GOOGLE_CLIENT_SECRET`, `MICROSOFT_CLIENT_SECRET`, `APPLE_PRIVATE_KEY` | from the registrations with Google, Microsoft and Apple |

| Variables | |
| --- | --- |
| `CLOUDFLARE_ACCOUNT_ID` | shown on the overview page of Cloudflare |
| `ASTERLEO_DOMAIN` | the address of the server without `https://`, for example `api.example.com` |
| `ASTERLEO_WEB_DOMAIN` | the address of [the web version](../web/README.md) without `https://`, for example `app.example.com`; leave it out if you do not offer one |
| `ASTERLEO_OPERATOR`, `ASTERLEO_CONTACT` | your name and an email address for the privacy policy and the terms |
| `ASTERLEO_ALLOWED` | who may sign up: `*` for everybody (the default), or email addresses and `@domains` separated by commas |
| `ASTERLEO_MOVED`, `ASTERLEO_PROTOCOL_ENDS` | only when [the address or the protocol changes](../README.md#new-addresses-versions-and-protocols). To take one back, empty it and run `npx wrangler secret delete` with its name |
| `GOOGLE_CLIENT_ID`, `MICROSOFT_CLIENT_ID`, `MICROSOFT_TENANT`, `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_SERVICE_ID` | from the same registrations; a service without its values is not offered |

How to register with Google, Microsoft and Apple is described in the [main guide](../README.md#sign-in-with-google-microsoft-or-apple). The addresses are the same: `https://YOUR-DOMAIN/api/oauth/callback/google` and so on.

## Administration

```
export ASTERLEO_URL=https://api.example.com ADMIN_TOKEN=…
node admin.mjs stats
node admin.mjs show friend@example.com
```

Run `node admin.mjs` without arguments for the list of actions. `storage` gives one account more room for files than the usual 250 MB, for example `node admin.mjs storage friend@example.com 1000`. None of them can show tasks: the key exists only on the devices of the owner.

## Other regions

Cloudflare chooses the region by itself, and the apps need no setting for it. A server of your own in a certain country is needed only where Cloudflare is slow or blocked, or where a law requires the data to stay in the country. In that case start [the own server](../README.md#1-server) there under its own address. The people who sign up at that address have their accounts there; the two servers do not exchange accounts.

## Development

```
npm ci && python3 pages.py && npx wrangler types
npm run check                 # types
python3 -m pytest test        # starts the server on this computer and tests it
python3 ../server/tests/chaos.py 18082 cloud   # the server behind a bad connection, for the tests of the apps
```
