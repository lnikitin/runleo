/** What a host for files does with the folder dist, with the headers that the build asks for */

import { existsSync, readFileSync } from "node:fs";
import { createServer } from "node:http";

const TYPES: Record<string, string> = { html: "text/html; charset=utf-8", js: "text/javascript", css: "text/css", webp: "image/webp", png: "image/png", jpg: "image/jpeg", woff2: "font/woff2", xml: "application/xml", txt: "text/plain" };

export function serve(port: number, folder = "dist"): { address: string; stop: () => void } {
  const headers = readFileSync(`${folder}/_headers`, "utf8").split("\n/art/")[0].split("\n").slice(1).filter((l) => !l.includes("Strict-Transport")).map((l) => /^\s+([\w-]+): (.*)$/.exec(l)!.slice(1) as [string, string]);
  const server = createServer((request, response) => {
    const path = request.url!.split("?")[0], file = `${folder}${path === "/" ? "/index.html" : path}`, found = existsSync(file);
    response.writeHead(found ? 200 : 404, { ...Object.fromEntries(headers), "Content-Type": TYPES[(found ? file : "404.html").split(".").pop()!] ?? "text/plain" });
    response.end(readFileSync(found ? file : `${folder}/404.html`));
  }).listen(port, "127.0.0.1");
  return { address: `http://127.0.0.1:${port}`, stop: () => { server.closeAllConnections(); server.close(); } };
}
