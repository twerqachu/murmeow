// Pumice left a service worker at this address. This one takes its place, clears what it kept, and goes.
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", (event) => event.waitUntil((async () => {
  for (const name of await caches.keys()) if (name.startsWith("pumice-")) await caches.delete(name);
  await self.registration.unregister();
})()));
