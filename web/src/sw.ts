/** Keeps the program in the browser. It opens at once and without a connection, and all of its files belong to the same
 * version: another version is taken over as a whole, and only if every file is exactly the one that was built. */

const worker = self as unknown as ServiceWorkerGlobalScope;
/** Filled in by build.ts: the files with their checksums */
declare const FILES: Record<string, string>;
declare const VERSION: string;

const NAME = `asterleo-${VERSION}`, page = new URL("./", worker.location.href).href;

worker.addEventListener("install", (e) => e.waitUntil((async () => {
  const cache = await caches.open(NAME);
  // The browser itself compares the checksums.
  await Promise.all(Object.entries(FILES).map(async ([file, integrity]) => {
    const response = await fetch(new URL(file, page), { integrity, cache: "no-cache", credentials: "omit" });
    if (!response.ok) throw new Error(`${file}: ${response.status}`);
    await cache.put(new URL(file, page), response);
  }));
})()));

worker.addEventListener("activate", (e) => e.waitUntil((async () => {
  for (const name of await caches.keys()) if (name.startsWith("asterleo-") && name !== NAME) await caches.delete(name);
  await worker.clients.claim();
})()));

worker.addEventListener("message", (e) => {
  if (e.data === "take over") void worker.skipWaiting();
  const { notices } = (e.data ?? {}) as { notices?: { title: string; options: NotificationOptions }[] };
  if (notices) e.waitUntil((async () => {
    // Whoever looks at the program sees the changes there.
    if ((await worker.clients.matchAll({ type: "window" })).some((c) => c.focused)) return;
    for (const n of notices) await worker.registration.showNotification(n.title, n.options);
  })());
});

worker.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || !url.href.startsWith(page) || url.pathname.startsWith("/api/")) return;
  const file = e.request.mode === "navigate" ? page : url.origin + url.pathname;
  e.respondWith((async () => (await caches.match(file, { cacheName: NAME })) ?? fetch(e.request))());
});

worker.addEventListener("notificationclick", (e) => {
  const { task, list } = e.notification.data as { task: string; list?: string }, done = e.action === "done";
  e.notification.close();
  e.waitUntil((async () => {
    const [open] = await worker.clients.matchAll({ type: "window" });
    if (open) {
      open.postMessage(done ? { done: task } : { open: task, list });
      if (!done) await open.focus();
    } else {
      await worker.clients.openWindow(`${page}#/${done ? "done" : list ? encodeURIComponent(`list:${list}`) : "task"}/${task}`);
    }
  })());
});
