{{flutter_js}}
{{flutter_build_config}}

// Fallback fonts (Roboto, and Noto for emoji and other scripts) load from
// this origin, never from fonts.gstatic.com: Roboto is bundled under
// web/fonts/gstatic/, and the Atrium Gateway fetches and caches any other
// fallback font server-side. See docs/PWA.md.
_flutter.loader.load({
  config: {
    // Absolute: skwasm (--wasm) joins a relative one onto assets/.
    fontFallbackBaseUrl: new URL('/fonts/gstatic/', location.href).href,
    // The whole screen (index.html, #app); insets come from WebViewport.
    hostElement: document.getElementById('app'),
  },
});

// Atrium's own service worker (web/sw.js): keeps the app shell for fast,
// flaky-network starts. Never caches /gw/ (the gateway's API).
if ('serviceWorker' in navigator) {
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('/sw.js', { scope: '/' }).catch(() => {});
  });
}
