import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where [AtriumSecureStorage] keeps secrets.
///
/// Android uses `flutter_secure_storage` (Keystore-backed). The web build
/// uses its own store in `secret_backend_web.dart`; see that file for why.
abstract interface class SecretBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
  Future<bool> containsKey(String key);
  Future<Map<String, String>> readAll();
}

/// `flutter_secure_storage` as a [SecretBackend]: the Android store
/// (EncryptedSharedPreferences over an Android Keystore key), and what tests
/// inject.
class FlutterSecretBackend implements SecretBackend {
  const FlutterSecretBackend(this._store);
  final FlutterSecureStorage _store;

  @override
  Future<String?> read(String key) => _store.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _store.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _store.delete(key: key);
  @override
  Future<void> deleteAll() => _store.deleteAll();
  @override
  Future<bool> containsKey(String key) => _store.containsKey(key: key);
  @override
  Future<Map<String, String>> readAll() => _store.readAll();
}
