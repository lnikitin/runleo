/** Makes the folder dist: node build.ts
 *
 * ASTERLEO_SERVER      address of the sync server; without it the page talks to the server that it comes from
 * ASTERLEO_MICROSOFT   a stand-in for Microsoft in the tests
 * ASTERLEO_OUT         another folder instead of dist */

import { createHash } from "node:crypto";
import { cpSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { type BuildOptions, build } from "esbuild";

const server = process.env.ASTERLEO_SERVER ?? "", microsoft = process.env.ASTERLEO_MICROSOFT ?? "";
const out = process.env.ASTERLEO_OUT ?? "dist";
const version = `${(JSON.parse(readFileSync("package.json", "utf8")) as { version: string }).version}`;
const common: BuildOptions = { bundle: true, minify: true, target: ["chrome122", "firefox125", "safari17.4"], legalComments: "none", logLevel: "warning" };
const hash = (data: string | Uint8Array): string => `sha384-${createHash("sha384").update(data).digest("base64")}`;

rmSync(out, { recursive: true, force: true });
mkdirSync(`${out}/themes`, { recursive: true });
cpSync("public", out, { recursive: true });
for (const f of readdirSync("../rust/windows/themes")) cpSync(`../rust/windows/themes/${f}`, `${out}/themes/${f}`);
for (const f of readdirSync("../design/assets/themes")) cpSync(`../design/assets/themes/${f}`, `${out}/themes/${f.replace("_tall", "")}`);

const { metafile } = await build({ ...common, entryPoints: ["src/main.tsx", "src/style.css"], outdir: out, format: "esm", jsx: "automatic", jsxImportSource: "preact", metafile: true });
const own = (file: string): string => hash(readFileSync(`${out}/${file}`));

const origins = (address: string): string => (address ? ` ${new URL(address).origin}` : "");
const policy = [
  "default-src 'none'", "script-src 'self'", "style-src 'self'", "img-src 'self' blob:", "manifest-src 'self'", "worker-src 'self'",
  `connect-src 'self'${origins(server)}${origins(server.replace(/^http/, "ws"))} https://login.microsoftonline.com https://graph.microsoft.com${origins(microsoft)}`,
  "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'", "require-trusted-types-for 'script'", "trusted-types asterleo",
].join("; ");
const headers = {
  "Content-Security-Policy": policy, "Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Resource-Policy": "same-origin", "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff", "Strict-Transport-Security": "max-age=31536000", "Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=(), browsing-topics=()",
};

writeFileSync(`${out}/index.html`, `<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="${policy.replace(/; frame-ancestors 'none'/, "")}">
<meta name="viewport" content="width=device-width, viewport-fit=cover, interactive-widget=resizes-content">
<meta name="theme-color" content="#f3f3f3" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#202020" media="(prefers-color-scheme: dark)">
<meta name="asterleo-server" content="${server}">
<meta name="asterleo-microsoft" content="${microsoft}">
<meta name="asterleo-version" content="${version}">
<title>Asterleo</title>
<link rel="manifest" href="manifest.webmanifest">
<link rel="icon" href="icons/48.png" sizes="48x48">
<link rel="icon" href="icons/192.png" sizes="192x192">
<link rel="apple-touch-icon" href="icons/apple.png">
<link rel="stylesheet" href="style.css" integrity="${own("style.css")}">
<script type="module" src="main.js" integrity="${own("main.js")}"></script>
<div id="root"></div>
</html>
`);

const files = readdirSync(out, { recursive: true, withFileTypes: true }).filter((f) => f.isFile()).map((f) => `${f.parentPath}/${f.name}`.replaceAll("\\", "/").replace(`${out}/`, ""));
const FILES = Object.fromEntries(files.sort().map((f) => [f === "index.html" ? "./" : f, own(f)]));
const id = createHash("sha256").update(JSON.stringify(FILES)).digest("hex").slice(0, 12);
await build({ ...common, entryPoints: ["src/sw.ts"], outfile: `${out}/sw.js`, format: "iife", define: { FILES: JSON.stringify(FILES), VERSION: JSON.stringify(id) } });

// For Cloudflare and for our own server
writeFileSync(`${out}/_headers`, `/*\n${Object.entries(headers).map(([k, v]) => `  ${k}: ${v}\n`).join("")}`);
writeFileSync(`${out}/headers.json`, JSON.stringify(headers, null, 2));
const size = Object.values(metafile!.outputs).reduce((n, o) => n + o.bytes, 0);
console.log(`Asterleo ${version}, ${id}: ${(size / 1024).toFixed(0)} KB of program and style`);
