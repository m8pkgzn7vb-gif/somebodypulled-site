/* Raid Logger app: this worker only makes the page installable. It caches nothing,
   so the installed app always loads the latest version from the site. */
self.addEventListener("install", () => self.skipWaiting());
self.addEventListener("activate", e => e.waitUntil(self.clients.claim()));
self.addEventListener("fetch", () => {});
