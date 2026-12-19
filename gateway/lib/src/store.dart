import 'dart:convert';
import 'dart:io';

import 'crypto_box.dart';

/// The gateway's state: a handful of small JSON documents in the data
/// directory, every one sealed with [DataBox], so nothing (instance URLs,
/// push endpoints, the client certificate, share payloads) sits on disk in
/// plaintext. Writes are atomic (temp file + rename) and kept in memory.
class JsonStore {
  JsonStore(this.dir, this._box) {
    Directory(dir).createSync(recursive: true);
  }

  final String dir;
  final DataBox _box;
  final Map<String, Map<String, dynamic>> _cache =
      <String, Map<String, dynamic>>{};

  File _file(String name) => File('$dir/$name.json.enc');

  /// The document [name], or an empty map. A file that does not open under
  /// the current key is an error, not silently replaced: losing the
  /// enrolled passkeys to a mistyped key would lock the owner out.
  Map<String, dynamic> read(String name) {
    final Map<String, dynamic>? hit = _cache[name];
    if (hit != null) return hit;
    final File f = _file(name);
    if (!f.existsSync()) return _cache[name] = <String, dynamic>{};
    final String sealed = f.readAsStringSync();
    final List<int> plain;
    try {
      plain = _box.open(sealed, aad: name);
    } on Object {
      throw StateError('Cannot open ${f.path}: wrong ATRIUM_DATA_KEY, or the '
          'file is damaged');
    }
    return _cache[name] =
        (jsonDecode(utf8.decode(plain)) as Map).cast<String, dynamic>();
  }

  void write(String name, Map<String, dynamic> doc) {
    _cache[name] = doc;
    final File tmp = File('${_file(name).path}.tmp');
    tmp.writeAsStringSync(
      _box.seal(utf8.encode(jsonEncode(doc)), aad: name),
      flush: true,
    );
    tmp.renameSync(_file(name).path);
  }

  /// Reads, lets [change] edit, writes.
  T update<T>(String name, T Function(Map<String, dynamic> doc) change) {
    final Map<String, dynamic> doc = read(name);
    final T result = change(doc);
    write(name, doc);
    return result;
  }
}
