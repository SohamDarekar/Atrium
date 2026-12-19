// Atrium's service worker.
//
// The app shell (index.html, the compiled app, CanvasKit, assets) is cached
// per build so the home-screen app starts fast and still opens on a bad
// connection. The gateway replaces __ATRIUM_BUILD__ with a hash of the
// build when it serves this file, so a deploy installs a fresh cache and
// drops the old one.
//
// Never cached: /gw/ (the gateway API and every service response) and
// anything not same-origin. Nothing here sees credentials or service data.
'use strict';
const BUILD = '__ATRIUM_BUILD__';
const CACHE = `atrium-shell-${BUILD}`;
const SHELL = ['/', '/index.html', '/flutter_bootstrap.js', '/main.dart.js', '/manifest.json'];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(
        keys.filter((k) => k.startsWith('atrium-shell-') && k !== CACHE).map((k) => caches.delete(k)),
      ))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  if (url.pathname.startsWith('/gw/') || url.pathname === '/sw.js') return;

  // Pages: network first (a deploy shows at once), cached shell offline.
  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req).catch(() => caches.match('/index.html', { cacheName: CACHE })),
    );
    return;
  }

  // Build files: this build's cache first, filled as they are fetched.
  event.respondWith(
    caches.open(CACHE).then(async (cache) => {
      const hit = await cache.match(req);
      if (hit) return hit;
      const res = await fetch(req);
      if (res.ok && res.type === 'basic') cache.put(req, res.clone());
      return res;
    }),
  );
});
