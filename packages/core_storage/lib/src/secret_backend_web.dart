import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'secret_backend.dart';

/// The web store for secrets: AES-256-GCM under a key the page cannot read.
///
/// The key is a WebCrypto `CryptoKey` made with `extractable: false` and
/// kept in IndexedDB. IndexedDB stores the key object itself, never its
/// bytes, so script on this origin can use it to encrypt and decrypt but
/// cannot export it, and the bytes never appear in storage a backup or a
/// disk image would show. Each secret is stored as `{iv, ct}` with the
/// secret's name as additional data, so a ciphertext cannot be swapped onto
/// another name. Names are kept in plain text, as on Android
/// (`instance:<id>:<field>`): they say which secrets exist, not what they are.
///
/// `flutter_secure_storage`'s own web backend is not used: it keeps its key
/// in localStorage, readable by any script on the page.
///
/// WebKit (iOS Safari and home-screen apps) supports non-extractable
/// AES-GCM keys in IndexedDB; see docs/PWA.md.
class WebCryptoSecretBackend implements SecretBackend {
  WebCryptoSecretBackend._();

  static final WebCryptoSecretBackend instance = WebCryptoSecretBackend._();

  static const String _dbName = 'atrium-secure';
  static const String _keyStore = 'keys';
  static const String _secretStore = 'secrets';
  static const String _keyId = 'device';

  Future<_Opened>? _opening;

  /// Decrypted values, so start-up does not pay one IndexedDB round trip and
  /// one decrypt per credential. Same lifetime as the clients that hold the
  /// same secrets in their headers.
  final Map<String, String> _cache = <String, String>{};
  bool _cacheComplete = false;

  Future<_Opened> _open() => _opening ??= _doOpen().then(
        (_Opened o) => o,
        onError: (Object e) {
          _opening = null;
          throw e;
        },
      );

  Future<_Opened> _doOpen() async {
    final web.IDBOpenDBRequest req = web.window.indexedDB.open(_dbName, 1);
    req.onupgradeneeded = ((web.Event _) {
      final web.IDBDatabase db = req.result! as web.IDBDatabase;
      if (!db.objectStoreNames.contains(_keyStore)) {
        db.createObjectStore(_keyStore);
      }
      if (!db.objectStoreNames.contains(_secretStore)) {
        db.createObjectStore(_secretStore);
      }
    }).toJS;
    final web.IDBDatabase db = (await _await(req))! as web.IDBDatabase;
    web.CryptoKey? key = await _get(db, _keyStore, _keyId) as web.CryptoKey?;
    if (key == null) {
      key = (await web.window.crypto.subtle
          .generateKey(
            <String, Object>{'name': 'AES-GCM', 'length': 256}.jsify()!,
            false,
            <JSString>['encrypt'.toJS, 'decrypt'.toJS].toJS,
          )
          .toDart)! as web.CryptoKey;
      await _put(db, _keyStore, _keyId, key);
      // Ask the browser not to evict this origin's storage under pressure.
      // Home-screen apps on iOS get persistent storage by default; this is
      // for Safari tabs and other browsers. The answer does not matter.
      unawaited(
        web.window.navigator.storage.persist().toDart.then((_) {}, onError: (_) {}),
      );
    }
    return _Opened(db, key);
  }

  @override
  Future<String?> read(String key) async {
    if (_cache.containsKey(key)) return _cache[key];
    if (_cacheComplete) return null;
    final _Opened o = await _open();
    final JSAny? rec = await _get(o.db, _secretStore, key);
    if (rec == null) return null;
    final String value = await _decrypt(o.key, key, rec as JSObject);
    _cache[key] = value;
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    final _Opened o = await _open();
    final Uint8List iv = Uint8List(12);
    web.window.crypto.getRandomValues(iv.toJS);
    final JSArrayBuffer ct = (await web.window.crypto.subtle
        .encrypt(_params(iv, key), o.key, utf8.encode(value).toJS)
        .toDart)! as JSArrayBuffer;
    final JSObject rec = JSObject()
      ..setProperty('v'.toJS, 1.toJS)
      ..setProperty('iv'.toJS, iv.toJS)
      ..setProperty('ct'.toJS, ct);
    await _put(o.db, _secretStore, key, rec);
    _cache[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    final _Opened o = await _open();
    await _tx(o.db, _secretStore, (web.IDBObjectStore s) => s.delete(key.toJS));
    _cache.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    final _Opened o = await _open();
    await _tx(o.db, _secretStore, (web.IDBObjectStore s) => s.clear());
    _cache.clear();
    _cacheComplete = true;
  }

  @override
  Future<bool> containsKey(String key) async => (await read(key)) != null;

  @override
  Future<Map<String, String>> readAll() async {
    final _Opened o = await _open();
    final JSArray<JSAny?> keys = (await _tx(
      o.db,
      _secretStore,
      (web.IDBObjectStore s) => s.getAllKeys(),
      write: false,
    ))! as JSArray<JSAny?>;
    final Map<String, String> out = <String, String>{};
    for (final JSAny? k in keys.toDart) {
      final String name = (k! as JSString).toDart;
      final String? v = await read(name);
      if (v != null) out[name] = v;
    }
    _cacheComplete = true;
    return out;
  }

  static JSObject _params(Uint8List iv, String name) => JSObject()
    ..setProperty('name'.toJS, 'AES-GCM'.toJS)
    ..setProperty('iv'.toJS, iv.toJS)
    ..setProperty('additionalData'.toJS, utf8.encode(name).toJS)
    ..setProperty('tagLength'.toJS, 128.toJS);

  static Future<String> _decrypt(web.CryptoKey key, String name, JSObject rec) async {
    final Uint8List iv = (rec.getProperty('iv'.toJS)! as JSUint8Array).toDart;
    final JSAny ct = rec.getProperty('ct'.toJS)!;
    final JSArrayBuffer plain = (await web.window.crypto.subtle
        .decrypt(_params(iv, name), key, ct as web.BufferSource)
        .toDart)! as JSArrayBuffer;
    return utf8.decode(plain.toDart.asUint8List());
  }

  static Future<JSAny?> _get(web.IDBDatabase db, String store, String key) =>
      _tx(db, store, (web.IDBObjectStore s) => s.get(key.toJS), write: false);

  static Future<void> _put(web.IDBDatabase db, String store, String key, JSAny value) =>
      _tx(db, store, (web.IDBObjectStore s) => s.put(value, key.toJS));

  /// Runs one request in its own transaction and waits for the transaction
  /// to commit (not only for the request), so a write is durable when the
  /// future completes.
  static Future<JSAny?> _tx(
    web.IDBDatabase db,
    String store,
    web.IDBRequest Function(web.IDBObjectStore) op, {
    bool write = true,
  }) {
    final web.IDBTransaction tx =
        db.transaction(store.toJS, write ? 'readwrite' : 'readonly');
    final web.IDBRequest req = op(tx.objectStore(store));
    final Completer<JSAny?> done = Completer<JSAny?>();
    tx.oncomplete = ((web.Event _) => done.complete(req.result)).toJS;
    tx.onerror = ((web.Event _) {
      if (!done.isCompleted) done.completeError(StateError('IndexedDB: ${tx.error?.name}'));
    }).toJS;
    tx.onabort = ((web.Event _) {
      if (!done.isCompleted) done.completeError(StateError('IndexedDB aborted'));
    }).toJS;
    return done.future;
  }

  static Future<JSAny?> _await(web.IDBRequest req) {
    final Completer<JSAny?> c = Completer<JSAny?>();
    req.onsuccess = ((web.Event _) => c.complete(req.result)).toJS;
    req.onerror = ((web.Event _) =>
        c.completeError(StateError('IndexedDB: ${req.error?.name}'))).toJS;
    return c.future;
  }
}

class _Opened {
  _Opened(this.db, this.key);
  final web.IDBDatabase db;
  final web.CryptoKey key;
}

SecretBackend defaultSecretBackend() => WebCryptoSecretBackend.instance;
