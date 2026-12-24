/* El Presupuesto de tu Colonia · service worker v1.9.2 · © 2026 Héctor Valencia */
const CACHE = "presupuesto-colonia-v1.9.2";
const ASSETS = ["./", "index.html", "app/", "app/index.html", "descarga.html",
  "privacidad.html", "terminos.html", "legal.html", "eliminacion-datos.html",
  "manifest.webmanifest", "icon-192.png", "icon-512.png", "version.json"];
self.addEventListener("install", e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(ASSETS)).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(keys =>
    Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k)))
  ).then(() => self.clients.claim()));
});
self.addEventListener("fetch", e => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET") return;
  if (url.pathname.endsWith("version.json")) return; /* siempre fresco: aviso de actualización */
  if (url.origin !== self.location.origin) return; /* terceros directo, sin copiar ni guardar */
  e.respondWith(
    caches.match(e.request, { ignoreSearch: true }).then(hit =>
      hit || fetch(e.request).then(res => {
        if (res.ok) { const copy = res.clone();
          caches.open(CACHE).then(c => c.put(e.request, copy)); }
        return res;
      }).catch(() => caches.match("index.html"))
    )
  );
});
