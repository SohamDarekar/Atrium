# Atrium as an installable web app (PWA) for iPhone

Status: **Phase 8 done (hardening, deployment guide)**. This file is the plan, the record of
every decision taken along the way, and the place where iOS forced a
fallback. It is updated at the end of every phase.

Target: `https://atrium.sohamdarekar.dev`, installed from Safari with
Add to Home Screen, standalone, usable from home Wi-Fi and from mobile data.

## 1. Why a plain `flutter build web` does not work

| Limit | Where it bites in this codebase |
| --- | --- |
| No `dart:io` in the browser | 17 non-test files under `lib/` import it (list in section 6) |
| CORS, mixed content, forbidden headers | Every service is called straight from the phone over `http://LAN` or `https://WAN`; none send CORS headers. qBittorrent, Deluge and Seerr keep sessions in `cookie_jar` jars; JS can neither set `Cookie` nor read `Set-Cookie`. qBittorrent checks `Origin`/`Referer`. |
| No raw sockets or TLS control | Wake-on-LAN is UDP broadcast; mTLS presents a `.p12` per request; "allow self-signed" is a per-host `badCertificateCallback`. None exist in a browser. |
| No background execution on iOS | Home screen widget refresh (`workmanager`). Out of scope by decision. |

## 2. Architecture

```
iPhone (installed PWA, Flutter web)
   |  HTTPS, same origin
   v
Atrium Gateway (Dart, shelf; container on the homelab, behind Traefik/Coolify)
   |-- /                 the Flutter web build (static, with CSP)
   |-- /gw/auth/*        setup code, passkey enrolment, passkey sign-in, devices
   |-- /gw/instances     the allow-list: instance origins + TLS flags per device set
   |-- /gw/resolve       LAN/WAN decision (the real ConnectionResolver probe)
   |-- /gw/fwd           forwarder: the browser's stand-in for dart:io HttpClient
   |-- /gw/certs/*       client certificate, encrypted at rest, used for upstream mTLS
   |-- /gw/push/*        Web Push subscriptions (VAPID)
   |-- /gw/share/*       queue fed by the iOS "Send to Atrium" Shortcut
   v
Sonarr, Radarr, qBittorrent, Plex, ... (LAN or WAN URLs, unchanged)
```

The gateway lives in a new workspace package `gateway/` and imports
`core_models` and the pure-Dart parts of `core_networking` (`wol.dart`'s
packet builder, the resolver algorithm, the redirect rule). Flutter-only
code is not pulled into it: `core_networking` depends on Flutter
(Riverpod, connectivity_plus), so the gateway gets its own copies of the
few `dart:io` routines where importing the package would drag Flutter into a
`dart compile exe` build. Where code is copied the original file is named in
a comment so the two can be diffed.

### 2.1 Transport seam: `GatewayHttpClientAdapter`

Every service builds its Dio through `DioFactory.create`, or (Jellyfin, Emby,
qBittorrent, Deluge, Seerr, Glances, Beszel, dashdot) builds its own Dio and
then calls `configureTlsAdapter`. Both paths go through
`packages/core_networking/lib/src/tls_client.dart`. That is the seam:

- `tls_client.dart` becomes a facade with conditional exports
  (`tls_client_io.dart` byte-for-byte today's code, `tls_client_web.dart`).
- On web, `configureTlsAdapter` **always** installs `GatewayHttpClientAdapter`
  (wrapping Dio's `BrowserHttpClientAdapter`), whatever the TLS flags say.
  No service changes needed to route through the gateway, because every
  client already calls it. Services that build their own Dio without calling
  it are found by grep in phase 4 and given the one call.
- The adapter rewrites each request to `POST|GET|... /gw/fwd`, putting the
  real URL in `X-Atrium-Target`, the instance id in `X-Atrium-Instance`
  (carried in `RequestOptions.extra`, set by `DioFactory`), and moves every
  header a browser refuses to set (`Cookie`, `Origin`, `Referer`, `Host`,
  `User-Agent`, `Connection`, `Content-Length` excluded) into
  `X-Atrium-Fwd-Headers` (base64 JSON).
- On the way back it unpacks `X-Atrium-Set-Cookie` into the response's own
  `set-cookie` header list **before** the interceptors run. Dio's
  `CookieManager` is a plain interceptor that reads `set-cookie` and writes
  `cookie`, so qBittorrent, Deluge and Seerr keep their own `CookieJar`
  exactly as on Android and need no changes beyond `seerr_session.dart`'s
  `HttpHeaders.cookieHeader` constant (a `dart:io` import replaced by the
  string `'cookie'`).
- `X-Atrium-Resolved` (`local` / `external`) is exposed for the connection
  tester.

### 2.2 Routing (LAN/WAN parity)

The decision is taken by the machine that makes the connection, which on web
is the gateway. `ConnectionResolver` keeps its public API; on web its probe
is replaced by `POST /gw/resolve {instanceId, localUrl, externalUrl, mode,
allowSelfSigned, useClientCert}`. The gateway runs the same algorithm (1.5 s
probe, any HTTP status counts as reachable, 5 min TTL, Force modes honoured
exactly) and caches per instance, since it sits on one network. The client
keeps its own TTL cache and still drops it on `connectivity_plus` changes
(online/offline is all a browser reports), so the UI's Local/External
indicator and the connection tester behave as on Android.

Consequence worth stating plainly: with the gateway at home, Auto will almost
always pick the LAN URL even when the phone is on 5G, because the gateway
can reach it. That is the correct reading of "the LAN URL is reachable" and
it is the faster path. Force-External still sends traffic out to the WAN URL
and back in, which is useful to test the public route.

"Direct mode" (browser calls a public, CORS-enabled HTTPS instance without the
gateway) is an off-by-default per-instance flag added in phase 6.

### 2.3 SSRF protection

- `/gw/fwd` with `X-Atrium-Instance` only forwards to the scheme+host+port of
  that instance's registered local or external URL. Instances are registered
  by the client on profile save (`PUT /gw/instances`, ids, origins and TLS
  flags only, never secrets).
- `/gw/fwd` without an instance (artwork from TMDB, plex.tv sign-in, update
  check, Letterboxd short links) goes only to a fixed public allow-list:
  `plex.tv`, `app.plex.tv`, `clients.plex.tv`, `image.tmdb.org`,
  `api.github.com`, `boxd.it`, `letterboxd.com`, `artworks.thetvdb.com`,
  `assets.fanart.tv`, plus `ATRIUM_PUBLIC_HOSTS`. For these hosts the
  resolved address must be public (no RFC1918, loopback, link-local,
  CGNAT, ULA, or metadata `169.254.169.254`) and no instance credentials or
  custom headers are forwarded.
- Every target also refuses the gateway's own public host. Redirects are
  never followed by the gateway for non-instance targets; for instance
  targets only within the same origin (the `SameHostRedirectInterceptor`
  rule, applied always, not only with a client cert).
- Requests, bodies and responses are size-capped (default 64 MiB up,
  256 MiB down, streamed). Logs carry method, instance id, host, status and
  timing only.

## 3. Authentication

### 3.1 What the APK does (inventory)

No Atrium account. Each instance carries one `InstanceAuth` variant
(`apiKey`, `userPass`, `plexToken`, `cookieLogin`), stored outside Hive in
the secure store under `instance:<id>:<field>`. `AuthInterceptor` applies the
static ones per request; session flows live in each service package.

| Service | Auth scheme (APK) | Transport notes for the gateway |
| --- | --- | --- |
| Sonarr, Radarr, Lidarr, Prowlarr, Bazarr | `X-Api-Key` | header passes through |
| Seerr | `X-Api-Key`, or sign-in as Seerr / Jellyfin / Emby user → `connect.sid` cookie (`seerr_session.dart`) | cookie relay |
| Ombi | `ApiKey` header | passes through |
| Tautulli | `?apikey=` query | passes in target URL (as on Android) |
| Tracearr | `Authorization: Bearer` | passes through |
| Jellyfin, Emby | user/pass → token, `X-Emby-Authorization` / `X-Emby-Token` | passes through |
| Plex | `X-Plex-Token`; plex.tv PIN sign-in (`plex_account_api.dart`) | out of scope (decision 14) |
| Navidrome | Subsonic `u`/`t`/`s` query params | in URL |
| qBittorrent | `/api/v2/auth/login` → `SID` / `QBT_SID_<port>` cookie; checks `Origin`/`Referer` | cookie relay + forbidden-header relay |
| Deluge | `auth.login` JSON-RPC → `_session_id` cookie | cookie relay |
| Transmission | optional Basic + `X-Transmission-Session-Id` 409 handshake | status 409 and header pass unchanged |
| rTorrent | optional Basic, XML-RPC | passes through |
| aria2 | `token:<secret>` as first JSON-RPC param | body |
| slskd | optional `X-Api-Key` | passes through |
| SABnzbd | `?apikey=` + `output=json` | in URL |
| NZBGet | Basic, JSON-RPC | passes through |
| Glances | optional Basic | passes through |
| Speedtest Tracker | `Authorization: Bearer` | passes through |
| MySpeed | `password` / `x-password` headers | passes through |
| Beszel | PocketBase user/pass → token | passes through |
| dashdot | none | — |
| Gluetun | optional `X-API-Key` | passes through |
| AdGuard Home | optional Basic; anonymous health probe; one request at a time after a refusal | logic is client-side, unchanged |
| Technitium | `Authorization: Bearer` / `token=` | passes through |
| Cleanuparr | `X-Api-Key` | passes through |
| Gotify | `X-Gotify-Key` (client token) | passes through |
| Unraid | API key header, GraphQL | passes through |

Per-service status is filled in during phase 5 (table in section 8).

### 3.2 What the PWA does

1. **Per-instance credentials**: unchanged UX and code. All flows run in the
   client through the forwarder.
2. **Secure storage on web** (`secure_storage_web.dart`, same
   `AtriumSecureStorage` API): AES-GCM 256 with a **non-extractable**
   WebCrypto key kept in IndexedDB; ciphertext + IV per key in IndexedDB.
   `flutter_secure_storage`'s web backend (key in localStorage) is not used.
   If WebAuthn PRF is available (feature-detected at runtime, see section 5)
   and Face ID unlock is on, the data key is wrapped with an HKDF of the PRF
   output, so the secrets cannot be decrypted before Face ID. Settings >
   About says which mode is active. Without PRF the APK's own threat model
   applies (Keystore keys are not biometric-bound either).
3. **Biometric unlock** (`biometric_gate_web.dart`): WebAuthn assertion with
   `userVerification: "required"` against the gateway's passkey. The same
   Face ID prompt unlocks the UI and opens the gateway session. Toggle greyed
   out when `isUserVerifyingPlatformAuthenticatorAvailable()` is false.
4. **Gateway lock** (required because it is internet-facing): one-time setup
   code (printed to container logs, or `ATRIUM_SETUP_TOKEN`), then passkey
   enrolment; code burned. More devices are enrolled from Settings with a
   fresh code; devices can be revoked. Session cookie `__Host-atrium_s`,
   `Secure; HttpOnly; SameSite=Strict; Path=/`, CSRF double-submit token on
   every state-changing `/gw/*` route. With Face ID unlock on: 15 min idle
   lifetime, renewed while used. With it off: 30 days, renewed on use; a new
   device or an expired session still needs a passkey. Optional
   `ATRIUM_TRUSTED_PROXY_AUTH` (identity header from Authelia / Cloudflare
   Access, only honoured from `ATRIUM_TRUSTED_PROXIES`) and
   `ATRIUM_ALLOWED_CIDRS`.
5. **Plex sign-in** (out of scope, decision 14): PIN id persisted in Hive before leaving for
   `app.plex.tv`; polling resumes on `visibilitychange`; `plex.tv/link`
   fallback kept.
6. **Custom headers**: unchanged; forbidden names ride `X-Atrium-Fwd-Headers`.
7. **Profile export/import**: JSON unchanged.

## 4. Feature parity map

| APK feature | PWA | Kind |
| --- | --- | --- |
| The 10 services in scope (decision 14) | transport via forwarder | Gateway |
| Dual-URL + Force modes + cache | `/gw/resolve` | Gateway |
| Connection tester | same screen, probes via gateway | Gateway |
| Activity polling | same intervals; paused while hidden | Native web |
| Artwork with auth headers | fetched through `/gw/fwd` with headers → bytes → `Image.memory`, cached in Cache API | Gateway |
| Self-signed trust / mTLS | enforced by gateway | Gateway |
| Wake-on-LAN | not offered on the web (decision 15) | - |
| Secure storage | WebCrypto + IndexedDB (+PRF) | Native web |
| Biometric unlock | WebAuthn platform passkey | Native web |
| Hive | `hive_ce` IndexedDB backend | Native web |
| Profile import/export | `file_picker` bytes; Blob download / `navigator.share` file | Native web |
| Share torrent / title into Atrium | iOS Shortcut → `/gw/share` → confirm sheet on open (or push) | Fallback |
| `magnet:` from Safari | Shortcut + bookmarklet | Fallback |
| `atrium://` links | `https://…/link/<path>?<query>` + handoff page | Fallback |
| Launcher shortcuts | in-app quick-launch sheet + per-service `/link/<service>` home-screen bookmarks | Fallback |
| Home screen widget | **out of scope**, hidden on web | — |
| Service notifications | Web Push (VAPID), opt-in per category | Native web |
| App badge | `navigator.setAppBadge` (active downloads) | Native web |
| Dynamic color | Atrium seed (as iOS APK) | Native web |
| Plex/Jellyfin/Emby deep links | iOS URL schemes, UA-based platform helper | Native web |
| Update check | gateway `/gw/version` + service-worker "reload" | Native web |
| Connectivity | `connectivity_plus` web (online/offline) | Native web |

## 5. WebKit / iOS Safari findings (to re-check on device in phase 7)

Sources checked 2026-12-19; anything marked *verify* is confirmed on a real
iPhone in phase 7 and this table updated.

| Feature | Finding | Design consequence |
| --- | --- | --- |
| Home Screen web apps | iOS 26: every site added to the Home Screen opens as a web app by default; manifest is honoured | standalone display works |
| Web Push | iOS/iPadOS 16.4+, Home Screen apps only; Declarative Web Push since Safari 18.4 | use it, require install first |
| Badging API | iOS 16.4+, Home Screen apps only | use it |
| Web Share Target | not supported (WebKit bug 194593 open) | Shortcut fallback |
| `registerProtocolHandler` | not supported in Safari incl. iOS | Shortcut + bookmarklet fallback |
| Manifest `shortcuts` | no evidence of support on iOS | ship them anyway (harmless; Android/desktop use them) + in-app fallback |
| WebAuthn platform passkeys | supported (Face ID / iCloud Keychain) | gateway lock + biometric gate |
| WebAuthn PRF | reported working for platform passkeys from iOS 18; problems on cross-device and some security keys | runtime feature-detect, fall back to non-extractable key; *verify* |
| `navigator.storage.persist()` | supported since Safari 15.2; Home Screen apps have their own ITP day counter | call on every launch, show result |
| Script-set cookies | capped at 7 days in Home Screen apps; server-set first-party cookies are not | session cookie is set by the gateway (`HttpOnly`) |
| Flutter `--wasm` (skwasm) | WebKit passes Flutter's WasmGC check, but the loader picks skwasm only with Chromium's break iterators and image codecs; tested in Playwright WebKit 2405: the `--wasm` build loads `main.dart.js` | ship dart2js + CanvasKit only (decision 19) |
| `apple-mobile-web-app-status-bar-style` | read when the icon is added to the Home Screen; `black-translucent` lets the page draw under the status bar, whose text is then always white | `black-translucent` (edge to edge, see "Edge to edge" below); light theme gets white status-bar text |
| `env(safe-area-inset-*)` | needs `viewport-fit=cover`; Flutter web (3.41.9) never feeds it into `MediaQuery.padding`/`viewPadding` (engine `window.dart` keeps them zero) | `WebViewport` reads the insets and sets `MediaQuery` (see below) |
| Startup images | `apple-touch-startup-image` with a media query per screen size; the manifest is not used for splash on iOS | 11 portrait sizes, iPhone SE 2 to 16 Pro Max |

### Edge to edge on iPhone (Home Screen app)

The page covers the whole screen; Flutter is told the insets and pads by
them itself, the way Material does natively.

- `index.html`: `viewport-fit=cover`, `black-translucent`, `#app` is
  `position: fixed; inset: 0`. Fixed to the viewport edges rather than
  sized in `vh`/`dvh`, which iOS 26 standalone mode reports short (next
  point). `html`/`body` are `height: 100%`, `overflow: hidden`, background
  `var(--atrium-bg, <surface>)` with a `prefers-color-scheme` fallback.
- iOS 26 regression (WebKit bug 301108, open as of 2026-11-16): with
  `viewport-fit=cover` and a translucent status bar, a Home Screen app's
  viewport is short by about the status bar's height; `100vh`, `100dvh`,
  `100%` and `innerHeight` all read short, and WebKit stops painting fixed
  content at that edge, so a taller `100lvh` element is cut off too. Shipped
  workaround (frappe-ui PR 1284): in `(display-mode: standalone)`,
  `html { min-height: min(100lvh, calc(100% + env(safe-area-inset-top))) }`;
  a page at least as tall as the screen gets the full viewport back. Not
  reproducible in Playwright WebKit: verify on the device.
- Insets: `:root` defines `--atrium-inset-top/right/bottom/left` as
  `env(safe-area-inset-*)`; a hidden `#atrium-insets` element is padded by
  them. `WebViewport` (`app/lib/src/platform/web_viewport_web.dart`) reads
  its computed padding (CSS px = logical px) and wraps the app in a
  `MediaQuery` with those `viewPadding`/`padding` (bottom minus the
  keyboard). Re-read on `resize`, `orientationchange`, `visualViewport`
  resize and a `ResizeObserver` on the probe: iOS has been seen to report
  the insets late at launch and to change them on rotation. Tests override
  the custom properties to fake a device.
- It also writes the active theme's surface into `--atrium-bg`, so a launch
  or rotation never shows the other theme's colour behind Flutter.
- Bottom: the web build skips the app-root bottom `SafeArea` Android uses
  (that one paints the nav colour under the inset). Every bottom nav
  (`ScaffoldWithNavBar` and the service homes) is `AtriumBottomNav` /
  `AtriumBottomNav.heightFor`: 80 plus the inset, background to the edge,
  destinations above the home indicator. Scaffold places FABs and snackbars
  above the inset; `showAtriumModalBottomSheet` (core_ui) keeps sheet
  content above it. On Android all of these see a zero inset and are
  unchanged.
- Top: app bars run under the status bar with their content below it
  (Material default once `padding.top` is real).
- Sides (landscape, notch): applied once at the app root on the web, with
  the theme surface behind; Android runs portrait-only and never needed it.
- `manifest.json` `background_color`/`theme_color`: `#141218` (dark surface).
- Changing the status-bar style or viewport needs the Home Screen icon
  removed and added again; iOS keeps what it read at install.

### iPad (web build only; Android unchanged)

- From 600 px wide (Material's medium window class: iPad portrait and
  landscape, half-screen Split View on the larger iPads, Stage Manager
  windows) the main shell shows a `NavigationRail` on the left instead of
  the bottom bar (`ScaffoldWithNavBar.railBreakpoint`). Below that (Slide
  Over, a third of the screen in Split View) it is the phone layout. Window
  resizes re-lay out live; `WebViewport` re-reads the insets on resize.
- Single-column pages (Settings, the service picker, the instance form)
  are capped at 840 px and centred (`ReadableWidth`, core_ui).
- Service screens keep their own bottom tab bars (as on iPadOS apps).
- 18 iPad startup images (`web/splash/`), portrait and landscape, for the
  744, 768, 810, 820, 834 (x1112, x1194, x1210), 1024 and 1032 point
  screens; same mark and colour as the iPhone ones.
- Checked in Playwright WebKit (iPad Pro 11 profile) at 820x1180,
  1180x820 and 590x820 with 24/20 px insets. Not on a device yet.

Sources: WebKit bug 301108 (iOS 26 viewport-fit regression),
github.com/frappe/frappe-ui/pull/1284 (standalone min-height workaround),
WebKit blog "Web Push for Web Apps on iOS and iPadOS"
(webkit.org/blog/13878), "Badging for Home Screen Web Apps"
(webkit.org/blog/14112), "WebKit Features in Safari 26.0"
(webkit.org/blog/17333), "Updates to Storage Policy" (webkit.org/?p=14403),
WebKit bug 194593 (Web Share Target), caniuse
`mdn-api_navigator_registerprotocolhandler_scheme_parameter_magnet`, Apple
developer forums threads 733413 and 774112 (PRF).

## 6. Files that change

`dart:io` importers under `lib/` (from grep):

| File | Plan |
| --- | --- |
| `core_networking/.../tls_client.dart` | facade → `_io` (today's code) / `_web` (gateway adapter) |
| `core_networking/.../self_signed_cert_trust.dart` | split `AtriumHttpOverrides` into `_io`; registry stays shared |
| `core_networking/.../client_certificate.dart` | `SecurityContext` parts into `_io`; web validates via gateway |
| `core_networking/.../wol.dart` | `sendWol` `_io` / `_web` (web: unsupported, decision 15) |
| `core_networking/.../rate_limit_interceptor.dart` | `HttpDate.parse` → `package:http_parser`-free local parser |
| `core_ui/.../easy_refresh_wrapper.dart` | `Platform.environment` → `kIsWeb` guard |
| `core_ui/.../atrium_network_image.dart` | IO client into `_io`; web loads via forwarder |
| `service_{emby,plex,jellyfin}/.../*_deep_link.dart` | `Platform.isAndroid` → shared platform helper |
| `service_seerr/.../seerr_session.dart` | `HttpHeaders.cookieHeader` → `'cookie'` |
| `app/.../bootstrap.dart` | `HttpOverrides`, Workmanager, HomeWidget behind `_io`/`_web` |
| `app/.../home_widget/*` | web stubs only |
| `app/.../profile_io.dart` | bytes import, Blob export on web |
| `app/.../screens/client_certificate_screen.dart` | upload to gateway on web |
| `app/.../screens/settings_screen.dart` | custom theme image via bytes on web; widget settings hidden |

Plugins: `local_auth`, `home_widget`, `workmanager`, `path_provider` and the
`flutter_secure_storage` web backend are kept out of web code paths behind
conditional imports. `file_picker`, `url_launcher`, `cached_network_image`,
`connectivity_plus`, `palette_generator_plus`, `m3e_design`,
`progress_indicator_m3e` are checked in phase 2.

## 7. Deployment (summary; full guide in [DEPLOY.md](DEPLOY.md))

One container (`gateway` serves the web build) on Docker's normal
networking, read-only root, no capabilities, volume `/data`, env in
`.env.example`. Coolify Docker
Compose build pack behind Traefik with TLS for `atrium.sohamdarekar.dev`.

## 8. Per-service verification (phase 5)

Scope: the owner's ten services (decision 14). Each was run as a real
container behind the gateway (Docker network, LAN-style hostnames), added
through the real Add service form in Chromium with a virtual passkey,
"Test connection" run, saved, and its dashboard / detail calls watched at
the gateway. Versions: the images' `latest` on 2026-12-19.

| Service | Auth tested | Requests seen through the gateway | Quirks | Status |
| --- | --- | --- | --- | --- |
| Sonarr | API key (`X-Api-Key`) | system/status, calendar, series, history, mediacover poster | poster renders on the dashboard | ✅ |
| Radarr | API key | system/status, calendar, movie, history | | ✅ |
| Prowlarr | API key | system/status | | ✅ |
| qBittorrent 5 | username + password (cookie session) | auth/login (204), sync/maindata | needed `RelayCookieJar` (cookie_jar is a no-op under dart2js) | ✅ |
| Jellyfin | username + password (AuthenticateByName) | AuthenticateByName, Sessions | playback opens Jellyfin itself (deep link, phase 6) | ✅ |
| Seerr | API key; Jellyfin account sign-in (cookie session) | auth/me, settings/public, request/count, request, auth/jellyfin | both sign-in modes work | ✅ |
| Navidrome | username + password (Subsonic token) | rest/ping.view | "Open web" uses the instance URL (phase 6) | ✅ |
| slskd | none (auth off); API key optional | application, transfers/downloads | | ✅ |
| Glances 5 | none | api/5: core, cpu, percpu, sensors, mem, memswap, network, fs, uptime, gpu | | ✅ |
| gluetun | API key (`X-API-Key`) | v1/vpn/status, v1/publicip/ip | recent gluetun refuses unauthenticated control-server calls (401) unless its auth config allows them; same on Android | ✅ |

What this covers: GET, form POST, JSON POST, cookie sessions, API-key and
token headers, artwork. Writes (pause a torrent, request a title, ...) use
the same transport and methods; they are re-checked on the phone in
phase 7.

## 9. Progress log

### Phase 2: compile (done)

- `flutter build web --release` succeeds; the wasm dry run passes too.
- The app boots in headless Chromium at 390x844 to the empty dashboard
  ("No services yet") with no console errors.
- Every `dart:io` use under `lib/` sits behind a conditional import
  (`*_io.dart` keeps the old code, `*_web.dart` is the browser half):
  `tls_client`, `self_signed_cert_trust` (`AtriumHttpOverrides`),
  `client_certificate` (`SecurityContext` as the `ClientCertificateContext`
  extension), `wol` (`sendWol`, unsupported on web), `atrium_network_image`'s
  certificate client, `easy_refresh_wrapper`, the three deep-link helpers
  (new `isAndroidApp` / `isIOSDevice` helpers in `atrium_platform.dart`),
  `bootstrap` (HttpOverrides, Workmanager, HomeWidget), the home-screen
  widget sync (no-op on web), `profile_io`, the client-certificate picker and
  the custom-theme wallpaper (`platform/theme_image_store*.dart`: bytes in
  the settings box on web). `rate_limit_interceptor` uses
  `package:http_parser`'s `parseHttpDate` instead of `HttpDate`, everywhere.
- `GatewayHttpClientAdapter` and its pure codec are in already
  (`gateway_transport*.dart`, `gateway_codec.dart`), with VM tests; it is
  installed on web by `configureTlsAdapter`, which every instance client
  already calls. New package `packages/gateway_protocol` holds the wire
  format shared with the gateway.
- Android: `flutter test` passes in all 35 workspace packages; analyzer
  shows no new issues (the 59 remaining are pre-existing, in dashdot and
  `artwork_headers_test.dart`).
- WebKit could not be launched headless on the dev machine (Playwright's
  WebKit build needs an older ICU than Arch ships). Safari-engine checks
  move to Playwright's Docker image and the real iPhone in phase 7.

### Phase 3: gateway core (done)

`gateway/` (package `atrium_gateway`, pure Dart: `shelf`, `shelf_router`,
`pointycastle`, `crypto`, `gateway_protocol`). Routes:

| Route | Auth | What |
| --- | --- | --- |
| `GET /gw/health` | none | version, whether a device is enrolled, push key |
| `POST /gw/auth/setup` | origin check, rate limit | spends the setup code → enrolment ticket |
| `POST /gw/auth/register/{options,verify}` | ticket | passkey enrolment (ES256, `userVerification: required`, `attestation: none`) |
| `POST /gw/auth/login/{options,verify}` | origin check, rate limit | passkey assertion → session |
| `GET /gw/auth/session` | cookie | current session; with `ATRIUM_TRUSTED_PROXY_AUTH`, issues one for a trusted proxy's identity |
| `POST /gw/auth/logout`, `GET/DELETE /gw/auth/devices[/id]`, `POST /gw/auth/enrol-code` | session + CSRF | device management |
| `GET/PUT /gw/instances` | session + CSRF | the allow-list (no credentials, user info stripped) |
| `POST /gw/resolve` | session + CSRF | LAN/WAN verdict |
| `* /gw/fwd` | session + CSRF, rate limit | the forwarder |
| `GET/PUT/DELETE /gw/certs` | session + CSRF | client certificate (metadata out, never the file) |
| everything else | none | the web app, `index.html` for app routes such as `/link/...` |

Security properties, each covered by a test in `gateway/test/`:

- Every `/gw/*` route except health and the sign-in steps answers 401
  without a session; every state-changing one (and every forward) also needs
  the CSRF token, and sign-in steps need the app's own `Origin`.
- Session cookie `__Host-atrium_s`: `Secure; HttpOnly; SameSite=Strict`,
  stored only as a SHA-256; 15 min idle / 12 h absolute with Face ID unlock
  on, 30 days idle / 180 days absolute with it off.
- Setup code: printed once, single use, 5 misses burn it;
  `ATRIUM_SETUP_TOKEN` only works before the first enrolment. Extra devices
  enrol with a 15-minute code from an enrolled one. Revoking a device ends
  its sessions; the last device cannot be revoked.
- Passkeys are verified fully: challenge, origin, rpId hash, user presence
  and user verification flags, ES256 signature, point on curve, sign counter.
  Tested with a software authenticator.
- Forwarder: only registered instance origins (scheme, host, port) or the
  public allow-list over https at public addresses; never the gateway's own
  host; a hostname resolving to link-local / cloud metadata is refused.
  Redirects are followed only within the same origin; others come back
  wrapped. Upstream `Set-Cookie` never lands on the gateway origin (relayed
  in `X-Atrium-Set-Cookie`); upstream HSTS, Clear-Site-Data, Alt-Svc, CSP
  and CORS headers are dropped. Uploads over the limit get 413.
- Nothing is stored in plaintext: every document in the data dir is
  AES-256-GCM sealed with `ATRIUM_DATA_KEY` (document name as AAD). A wrong
  key refuses to start rather than overwrite.
- Logs: method, instance id, host, status, time. No paths, query strings or
  headers (Tautulli and SABnzbd keys live in the query string).
- Security headers on everything: strict CSP (`'self'` plus
  `'wasm-unsafe-eval'` for CanvasKit), HSTS, `Referrer-Policy: no-referrer`,
  `nosniff`, `Permissions-Policy`, COOP/CORP, `frame-ancestors 'none'`.

Docker: multi-stage `Dockerfile` (Flutter 3.41.9 build stage on the build
platform; gateway cross-compiled with `dart compile exe --target-arch`, so
one `docker buildx build --platform linux/amd64,linux/arm64` makes both),
final image `distroless/cc-debian12:nonroot`, `HEALTHCHECK` via
`--healthcheck`. `docker-compose.yml` (read-only root, no capabilities) and


### Phase 4: transport and sign-in (done)

Done:

- `GatewayShell` (web only, `app/lib/src/gateway/`): first-device setup with
  the setup code, enrolling further devices with a code from an enrolled
  one, passkey sign-in, and a sign-in sheet over the app when the session
  ends (app state kept underneath).
- Face ID lock on the web = passkey sign-in (`PasskeyUnlock`, installed as
  `BiometricGate.webDelegate`). With the lock on, sessions are short; with
  it off, 30 days. Challenges are fetched ahead so the prompt is raised
  straight from the tap.
- Secrets on the web: `WebCryptoSecretBackend`, AES-256-GCM under a
  non-extractable `CryptoKey` in IndexedDB, name as AAD.
  `flutter_secure_storage`'s web backend (key in localStorage) is not used.
- Allow-list: every profile's instances are registered after sign-in and
  on every profile change; `ConnectionResolver.resolve` registers an
  instance that is new or edited (e.g. "Test connection" while adding)
  before the first request to it.
- Session cookies: `cookie_jar` stores nothing under dart2js (verified: it
  returns no cookies for any URL in a dart2js build, while the same code
  works on the VM), so `dio_cookie_manager` cannot hold qBittorrent's or
  Deluge's session. `GatewayHttpClientAdapter` keeps its own
  `RelayCookieJar` per client instead (host-only / Domain / Path / expiry /
  Secure, tested on the VM).
- End to end in Chromium (virtual platform authenticator), real containers
  behind the gateway: setup → passkey → reload keeps session → passkey
  sign-in; Sonarr (API key), qBittorrent 5 (cookie login, `maindata`),
  Jellyfin (AuthenticateByName, Sessions) added with "Test connection" and
  shown on the dashboard. Gateway logs checked: no keys or passwords.

- Artwork: `AtriumNetworkImage` renders with `ImageRenderMethodForWeb.HttpGet`
  and its cache manager's `http.Client` goes through the gateway, so
  posters come from LAN hosts with instance headers and the CSP stays
  `img-src 'self'`. Verified: a Sonarr series poster
  (`/api/v3/mediacover/1/poster.jpg`) renders on the dashboard. Jellyfin's
  identify screen used a bare `Image.network`; it now uses
  `AtriumNetworkImage` on both platforms.
- Letterboxd share intake and the GitHub update check go through the
  gateway (public allow-list). Public requests (which carry none of the
  user's headers) may follow a redirect to another allow-listed https host
  (`boxd.it` → `letterboxd.com`), re-checked at every hop; instance
  requests still follow same-origin redirects only.
- Known limit: remote images on hosts outside the public allow-list (e.g.
  some Jellyfin "identify" search results) show the placeholder; add the
  host with `ATRIUM_PUBLIC_HOSTS` if wanted.

### Phase 6: native-feature replacements (done)

| Android feature | Web build | Verified |
| --- | --- | --- |
| Wake-on-LAN | not offered (decision 15) | - |
| Client certificate (mTLS) | uploaded to the gateway, which presents it; browser keeps no file or password | gateway tests; UI path builds |
| Self-signed certificates | per-instance flag registered with the gateway | gateway tests |
| Share sheet (torrents, titles) | iOS Shortcut → `POST /gw/share` with a share token → inbox → same share flow on open | Chromium: magnet posted as the Shortcut would → qBittorrent "Add torrent" with it filled in |
| `atrium://` links | `https://<host>/link/<same path>?<same query>` | Chromium: `/link/sonarr/series?tvdb=81189` opens the series |
| Launcher shortcuts | hidden (no iOS equivalent for web apps) | - |
| Profile export / import | export: share sheet ("Save to Files"), download fallback; import: file picker | builds; check on iPhone in phase 7 |
| Update check | hidden: the web app updates with each deploy | - |
| Open in Jellyfin app / web UI | Jellyfin's web UI for the item; external URL preferred | builds |
| Home-screen widget | out of scope | - |
| Notifications | none on Android either (decision 16) | - |

Settings gains "Gateway and devices" (web only): enrolled devices with
revoke, a code to add a device, share tokens for the Shortcut, sign out.
About gains "Source code" (`ATRIUM_SOURCE_URL`, set by the Dockerfile) for
the GPL.

Share tokens are separate from sessions: shown once, kept as SHA-256,
revocable, and can only add to the inbox (tested: a token cannot read the
inbox, forward, or sign in). The inbox is sealed at rest, keeps at most 20
items for 24 hours, 5 MiB each, and is rate-limited.

### Phase 7: iOS polish (done)

- Manifest: name Atrium, `id`/`scope`/`start_url` `/`, brand colour
  `#6750A4`, any and maskable icons from `app/assets/icon/atrium_icon.png`.
- index.html: `viewport-fit=cover`, Home Screen meta tags, apple-touch-icon
  (180 px), light and dark `theme-color`, 11 startup images
  (`web/splash/`, 84 KB), no-referrer, Flutter host element `#app` inset by
  the safe areas (replaced on 2026-12-20: edge to edge, section 5).
- Service worker (`web/sw.js`, ours; Flutter's is not registered): the app
  shell is cached per build (the gateway puts a hash of the build into the
  file), pages are network-first with the cached shell offline, `/gw/` and
  other origins are never touched. Verified in Chromium: registers under
  the CSP, cache named after the build, offline reload opens the app at
  "Can't reach the gateway".
- WebKit (Playwright 1.66, WebKit 2405, iPhone viewport): app renders
  (~0.6 s to first frame locally); service worker, WebCrypto, IndexedDB and
  `PublicKeyCredential` present. Passkeys on WebKit cannot be driven
  without a real device: check on the iPhone.
- `--wasm`: built and compared. Chromium starts ~4x faster with skwasm
  (~0.2 s vs ~0.8 s), but WebKit gets dart2js from the same build, and the
  build is 9 MB larger. Not shipped (decision 19).

### Phase 8: hardening and docs (done)

- `gateway/test/security_test.dart`: every protected `/gw/*` route refuses
  a request without a session (16 routes); forged and signed-out sessions
  are refused; every state-changing route refuses a missing CSRF header;
  `ATRIUM_ALLOWED_CIDRS` refuses other clients, the app included, and
  ignores a forged `X-Forwarded-For`; a password in a registered URL never
  comes back in a response.
- Recovery when every device is lost: `--reset-devices` (passkeys,
  sessions and share tokens removed; instances and certificate kept).
- [DEPLOY.md](DEPLOY.md): Coolify, plain Traefik, trusted proxies, optional
  layers, updates, backups, lost devices, a post-deploy check.
- `ATRIUM_VAPID_*` removed (decision 16).
- Full run: workspace analyze clean apart from upstream lints
  (`service_dashdot`, one upstream test); tests pass in app (496),
  gateway (45), core_networking (174), core_ui (41), core_models (27),
  core_storage (4), gateway_protocol (4) and all 29 service packages.
  Docker image built (117 MB), healthy, refuses unauthenticated calls.
- Android APK build not checked (owner: iOS PWA is the target). Android
  code still analyzes and its tests pass; web-only code sits behind
  conditional imports and `kIsWeb`.

## 10. Decisions taken on the owner's behalf

1. Branch `feat/pwa` off `development`; one commit per phase.
2. No Flutter SDK on the dev machine: builds and tests run in
   `ghcr.io/cirruslabs/flutter:3.41.9` (the version CI pins).
3. LAN/WAN decision via `/gw/resolve` rather than per request, so
   `DioFactory`'s base-URL model and the UI indicators stay as they are.
4. Same-origin redirect rule applied to every forwarded instance request,
   not only mTLS ones (safer; a cross-host redirect is surfaced as the 3xx).
5. Non-instance hosts (TMDB, plex.tv, GitHub, Letterboxd) go through a fixed
   public allow-list with public-IP checks rather than straight from the
   browser, because CanvasKit needs CORS for images and most do not send it.
6. The gateway wraps upstream 3xx and 401 responses (HTTP 200 plus
   `X-Atrium-Status`, with `Location` / `WWW-Authenticate` moved into
   `X-Atrium-*` headers). Otherwise the browser would follow a redirect to a
   LAN address itself, or pop its own Basic-auth dialog. The adapter restores
   them before Dio's interceptors run.
7. The gateway matches a forwarded request to an instance by its target
   origin (longest base path wins, as `ArtworkHeaders` does), not by the
   instance id the client sends, so the allow-list and TLS flags can't be
   picked by the client.
8. Gateway written on `shelf` + `shelf_router` with `pointycastle` for
   ES256 and AES-GCM (both FOSS: BSD-3 and MIT). WebAuthn is verified by a
   small in-repo implementation (CBOR reader + ES256) rather than a WebAuthn
   library: passkeys on iPhone are ES256 with `none` attestation, and fewer
   dependencies means less to audit.
9. Default `ATRIUM_TRUSTED_PROXIES` is loopback and Docker's 172.16.0.0/12
   only, not the whole LAN, and `ATRIUM_TRUSTED_PROXY_AUTH` refuses to start
   without an explicit proxy list: otherwise any LAN host could claim an
   identity.
10. (Superseded by 15.) Wake-on-LAN from Docker uses an optional macvlan override rather than
   `network_mode: host`, because host networking does not mix with
   Coolify's Traefik routing.
11. A setup code is spent when it is redeemed, before the passkey is made.
   If that enrolment then fails, restarting the gateway (still no device)
   prints a new code.
12. No separate web resolver: on the web, `ConnectionResolver`'s LAN probe
   already goes through the forwarder, so its verdict means "the gateway
   can reach the LAN URL", which is the question that matters there.
   `/gw/resolve` stays for the iOS Shortcut and tools.
13. PRF-derived storage key not done yet: the non-extractable IndexedDB key
   already keeps key bytes out of reach of script and backups; a PRF layer
   would need a passkey prompt at every launch, even with the lock off. To
   revisit in phase 8, behind the Face ID lock only.
14. **Scope (owner's decision, 2026-12-19):** the web build is verified for
   ten services only: Jellyfin, qBittorrent, Glances, Prowlarr, Radarr,
   Sonarr, Seerr, Navidrome, slskd, gluetun. No Plex: plex.tv is no longer
   on the gateway's public allow-list (`ATRIUM_PUBLIC_HOSTS` can add it
   back). The other services still compile and are unchanged on Android,
   but are not checked on the web.
15. **No Wake-on-LAN (owner's decision, 2026-12-19).** The gateway has no
   `/gw/wol` route and sends no packets, so it needs no host or macvlan
   networking: one less raw-socket path into the LAN. The web app hides
   the Wake-on-LAN screen and dashboard widget; profiles keep their
   `wolDevices` (JSON format unchanged), and Android is unchanged.
16. **No Web Push.** The APK has no notifications; its only background
   feature is the home-screen widget, which is out of scope. Push would
   have nothing to mirror, so `/gw/push` is not built and no VAPID keys
   are needed (`ATRIUM_VAPID_*` removed).
17. Client certificate on the web: the `.p12` and its password go only to
   the gateway (`GatewayCertificateStore`), which opens and seals it; the
   browser keeps a stand-in with the file name only, reloaded after
   sign-in.
18. "Open in browser" on the web uses the instance's external URL when it
   has one (`browserUrl`); Jellyfin items open in Jellyfin's web UI.
19. **No `--wasm` build.** iOS Safari would load the JavaScript build from
   it anyway (section 5); a wasm build only adds 9 MB and a second
   rendering path. Revisit when Flutter's loader picks skwasm on WebKit.
20. **No WebAuthn PRF for the secret store.** Secrets on the phone are
   sealed with a non-extractable AES-GCM key in IndexedDB: script can use
   it but never read it out, and it never leaves the device. A PRF-derived
   key would also need the passkey (Face ID) to decrypt, but it would put
   every launch, and the biometric-off mode, behind a WebAuthn prompt.
   PRF support on iOS is also uneven (section 5). The Face ID gate is still
   the passkey (`PasskeyUnlock`). Revisit if PRF becomes dependable on iOS.
