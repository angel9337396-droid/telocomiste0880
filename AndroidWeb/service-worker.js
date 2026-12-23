const CACHE = "restaurant-tablet-v18";
const FILES = ["./MainSystem.html", "./tablet.css", "./tablet.js", "./manifest.json"];
const OPTIONAL_FILES = ["./logo.jpg", "./icon-192.png", "./icon-512.png"];
const fresh = file => new Request(file, { cache: "reload" });

self.addEventListener("install", event => {
  event.waitUntil(caches.open(CACHE).then(async cache => {
    await cache.addAll(FILES.map(fresh));
    await Promise.allSettled(OPTIONAL_FILES.map(file => cache.add(fresh(file))));
  }).then(() => self.skipWaiting()));
});

self.addEventListener("activate", event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(
    keys.filter(key => key.startsWith("restaurant-tablet-") && key !== CACHE).map(key => caches.delete(key))
  )).then(() => self.clients.claim()));
});

// Con conexión se usan siempre los archivos más recientes de la PC; sin conexión, la copia guardada.
async function freshOrCached(request, fallbackUrl) {
  try {
    const response = await fetch(request, { cache: "no-cache" });
    if (response.ok) {
      const cache = await caches.open(CACHE);
      await cache.put(request, response.clone());
    }
    return response;
  } catch (error) {
    const cached = await caches.match(request) || (fallbackUrl && await caches.match(fallbackUrl));
    if (cached) return cached;
    throw error;
  }
}

self.addEventListener("fetch", event => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin || url.pathname.startsWith("/api/")) return;
  event.respondWith(freshOrCached(event.request, event.request.mode === "navigate" ? "./MainSystem.html" : null));
});
