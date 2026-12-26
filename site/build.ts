/** Makes the folder dist: node build.ts
 *
 * The addresses are in links.json. In the workflow the variables ASTERLEO_SITE_DOMAIN, ASTERLEO_WEB_DOMAIN and ASTERLEO_DOMAIN of the
 * repository take their place.
 * ASTERLEO_OUT    another folder instead of dist */

import { createHash } from "node:crypto";
import { cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { transform, build } from "esbuild";
import { type Links, page } from "./src/page.ts";
import { SCENES } from "./src/scenes.ts";

const out = process.env.ASTERLEO_OUT ?? "dist", links = JSON.parse(readFileSync("links.json", "utf8")) as Links;
for (const [name, domain] of [["site", process.env.ASTERLEO_SITE_DOMAIN], ["web", process.env.ASTERLEO_WEB_DOMAIN], ["server", process.env.ASTERLEO_DOMAIN]] as const) if (domain) links[name] = `https://${domain}`;

rmSync(out, { recursive: true, force: true });
mkdirSync(`${out}/art`, { recursive: true });
cpSync("public", out, { recursive: true });
for (const [, name] of SCENES) for (const shape of ["tall", "wide"]) cpSync(`../design/assets/themes/${name}_${shape}.webp`, `${out}/art/${name}_${shape}.webp`);

/** The name changes with the content, so that browsers may keep the file for ever. */
const put = (name: string, data: string | Uint8Array): string => {
  const [stem, end] = name.split("."), file = `${stem}-${createHash("sha256").update(data).digest("hex").slice(0, 8)}.${end}`;
  writeFileSync(`${out}/${file}`, data);
  return file;
};
const target = ["chrome122", "firefox125", "safari17.4"], font = put("gabarito.woff2", readFileSync("node_modules/@fontsource-variable/gabarito/files/gabarito-latin-wght-normal.woff2"));
cpSync("node_modules/@fontsource-variable/gabarito/LICENSE", `${out}/gabarito-license.txt`);
const css = put("style.css", (await transform(readFileSync("src/style.css", "utf8").replace("FONT", font), { loader: "css", minify: true, target })).code);
const { outputFiles } = await build({ entryPoints: ["src/main.ts"], bundle: true, minify: true, format: "esm", target, legalComments: "none", write: false });
const js = put("main.js", outputFiles[0].text);
writeFileSync(`${out}/index.html`, page(links, { css, js, font }));
writeFileSync(`${out}/404.html`, `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Not found · Asterleo</title><link rel="stylesheet" href="/${css}"><body><section class="get"><div class="wide"><h2>There is nothing at this address</h2><p class="buttons"><a class="button" href="/">To the front page</a></p></div></section></body></html>\n`);
writeFileSync(`${out}/robots.txt`, `User-agent: *\nAllow: /\nSitemap: ${links.site}/sitemap.xml\n`);
writeFileSync(`${out}/sitemap.xml`, `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9"><url><loc>${links.site}/</loc></url></urlset>\n`);
writeFileSync(`${out}/_headers`, `/*
  Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
  Cross-Origin-Opener-Policy: same-origin
  Referrer-Policy: strict-origin-when-cross-origin
  X-Content-Type-Options: nosniff
  Strict-Transport-Security: max-age=31536000
  Permissions-Policy: camera=(), microphone=(), geolocation=(), browsing-topics=()
/art/*
  Cache-Control: public, max-age=604800
${[css, js, font].map((f) => `/${f}\n  Cache-Control: public, max-age=31536000, immutable`).join("\n")}
`);
console.log(`The page: ${(page(links, { css, js, font }).length / 1024).toFixed(0)} KB, style ${(readFileSync(`${out}/${css}`).length / 1024).toFixed(0)} KB, program ${(outputFiles[0].contents.length / 1024).toFixed(0)} KB`);
