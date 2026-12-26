# The landing page

One page that shows Asterleo as a day with a view. The sun on its first screen can be dragged: it changes the landscape, the theme of the phone and what is already done, and it starts at the hour of the visitor. Each hour further down has something to try, for example ticking off a task in airplane mode, or looking at the list with the eyes of the server.

It consists of files only. It loads nothing from other sites, sets no cookies and counts nobody. Without scripts it is a page to read.

```bash
cd site && npm ci
npm run build    # makes the folder dist
npm run check && npm test
node tests/walk.ts    # walks through the page in a browser; ASTERLEO_BROWSER, ASTERLEO_CHROME, ASTERLEO_SHOTS
```

| File | |
| --- | --- |
| `links.json` | the addresses of the page, the web version, the server and the downloads. An empty download has no button, and Mac and iPhone are then announced as coming |
| `src/page.ts` | all texts |
| `src/scenes.ts`, `src/tasks.json` | the hours of the landscapes and the tasks of the day |
| `src/sealed.json` | what the server really gets for these tasks, with the code that opens them. After a change of the tasks run `python3 tools/sealed.py` |
| `public/card.jpg` | the picture next to a link in a messenger. After a change of the first screen run `node tools/card.ts` |

Landscapes come from `design/assets/themes`; icons, dates and repeats from the web version. The font is Gabarito (SIL Open Font License).

## Publishing

On Cloudflare it costs nothing, however many people come. The workflow `site` publishes every change of `main`:

1. Publish a release on GitHub first (see [Development](../README.md#development)): the buttons for Windows and Android lead to its files, and the workflow refuses to publish a page with dead buttons.
2. Add the domain to Cloudflare, and `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` as described in [cloud/README.md](../cloud/README.md).
3. In Settings → Secrets and variables → Actions → **Variables** add `ASTERLEO_SITE_DOMAIN`, for example `example.com`. The page takes the addresses of the web version and the server from `ASTERLEO_WEB_DOMAIN` and `ASTERLEO_DOMAIN`.
