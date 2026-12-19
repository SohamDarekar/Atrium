{{flutter_js}}
{{flutter_build_config}}

// Fallback fonts (Roboto, and Noto for emoji and other scripts) load from
// this origin, never from fonts.gstatic.com: Roboto is bundled under
// web/fonts/gstatic/, and the Atrium Gateway fetches and caches any other
// fallback font server-side. See docs/PWA.md.
_flutter.loader.load({
  config: {
    fontFallbackBaseUrl: '/fonts/gstatic/',
  },
});
