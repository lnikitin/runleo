/** Draws public/card.jpg, the picture that messengers show next to a link to the page: node tools/card.ts
 * ASTERLEO_CHROME is the program to start instead of the one that Playwright brings. */

import { chromium } from "playwright-core";
import { serve } from "../tests/serve.ts";

const { address, stop } = serve(18791), browser = await chromium.launch({ executablePath: process.env.ASTERLEO_CHROME });
const page = await browser.newPage({ viewport: { width: 1200, height: 630 } });
await page.goto(`${address}/?at=17:48`);
await page.evaluate(() => {
  const hide = (s: string): void => document.querySelectorAll<HTMLElement>(s).forEach((e) => { e.hidden = true; });
  document.querySelector(".hero .date")!.textContent = "Today";
  hide(".far, .hero .button, .sun, .hero .buttons");
  document.querySelector<HTMLElement>(".hero")!.style.minHeight = "630px";
  document.querySelector<HTMLElement>(".hero .things")!.style.cssText = "--w: 300px; align-self: start; margin-top: -56px";
  document.querySelector<HTMLElement>(".hero h1")!.style.cssText = "font-size: 104px; margin-top: 24px";
  document.querySelector<HTMLElement>(".hero .words p")!.style.fontSize = "30px";
});
await page.waitForTimeout(1500);
await page.screenshot({ path: "public/card.jpg", type: "jpeg", quality: 86, clip: { x: 0, y: 0, width: 1200, height: 630 } });
await browser.close();
stop();
