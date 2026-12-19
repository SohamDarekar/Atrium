/// The home-screen widget sync the app shell watches.
///
/// Android only. The web build gets a no-op: an iPhone web app cannot have a
/// home-screen widget or refresh one in the background, and by decision no
/// replacement is built (docs/PWA.md).
library;

export 'home_widget_sync.dart'
    if (dart.library.js_interop) 'home_widget_stub.dart'
    show homeWidgetSyncProvider;
