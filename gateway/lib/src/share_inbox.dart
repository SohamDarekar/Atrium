import 'dart:convert';

import 'crypto_box.dart';
import 'store.dart';

/// Thrown for a refused share.
class ShareException implements Exception {
  const ShareException(this.code, this.status);
  final String code;
  final int status;
}

/// Sharing into the web app from iOS.
///
/// A home-screen web app cannot be a share target on iOS (no Web Share
/// Target in WebKit), so an iOS Shortcut does it: it posts what was shared
/// to `/gw/share` with a share token, and the app collects it from here the
/// next time it is open and signed in, then runs the same share flow as on
/// Android (torrent to a download client, title to Seerr / Radarr /
/// Sonarr, Atrium link).
///
/// Share tokens are made in Settings, shown once, stored only as SHA-256,
/// and revocable. They can only add to this inbox: they cannot read it,
/// reach an instance, or sign in. The inbox is sealed like everything else
/// at rest, holds at most [maxItems] items for [ttl], and each item is
/// capped at [maxBytes].
class ShareInbox {
  ShareInbox(this._store, {DateTime Function()? clock})
      : _now = clock ?? DateTime.now;

  final JsonStore _store;
  final DateTime Function() _now;

  static const int maxItems = 20;
  static const int maxBytes = 5 * 1024 * 1024;
  static const int maxTokens = 20;
  static const Duration ttl = Duration(hours: 24);
  static const String _tokens = 'shareTokens';
  static const String _inbox = 'shareInbox';

  /// Makes a token; the only time it is ever returned.
  ({String id, String token}) createToken(String name) {
    final Map<String, dynamic> doc = _store.read(_tokens);
    final Map<String, dynamic> all =
        ((doc['tokens'] as Map?) ?? <String, dynamic>{}).cast<String, dynamic>();
    if (all.length >= maxTokens) throw const ShareException('too-many-tokens', 409);
    final String id = randomToken(8);
    final String token = 'ats_${randomToken()}';
    all[id] = <String, dynamic>{
      'name': name.trim().isEmpty
          ? 'Shortcut'
          : name.trim().substring(0, name.trim().length.clamp(0, 60)),
      'hash': hashToken(token),
      'created': _now().toUtc().toIso8601String(),
    };
    _store.write(_tokens, <String, dynamic>{'tokens': all});
    return (id: id, token: token);
  }

  List<Map<String, dynamic>> tokens() {
    final Map<String, dynamic> all =
        ((_store.read(_tokens)['tokens'] as Map?) ?? <String, dynamic>{})
            .cast<String, dynamic>();
    return <Map<String, dynamic>>[
      for (final MapEntry<String, dynamic> e in all.entries)
        <String, dynamic>{
          'id': e.key,
          'name': (e.value as Map)['name'],
          'created': (e.value as Map)['created'],
        },
    ];
  }

  void revokeToken(String id) {
    final Map<String, dynamic> all =
        ((_store.read(_tokens)['tokens'] as Map?) ?? <String, dynamic>{})
            .cast<String, dynamic>();
    if (all.remove(id) == null) throw const ShareException('unknown-token', 404);
    _store.write(_tokens, <String, dynamic>{'tokens': all});
  }

  /// Whether [token] is a live share token.
  bool tokenValid(String? token) {
    if (token == null || !token.startsWith('ats_')) return false;
    final String h = hashToken(token);
    final Map<String, dynamic> all =
        ((_store.read(_tokens)['tokens'] as Map?) ?? <String, dynamic>{})
            .cast<String, dynamic>();
    bool ok = false;
    for (final Object? v in all.values) {
      // Every entry compared, constant time each.
      if (constantTimeEquals('${(v! as Map)['hash']}', h)) ok = true;
    }
    return ok;
  }

  /// Adds a share: `{"text": "..."}` (a link, magnet or any text) or
  /// `{"file": "<base64>", "name": "x.torrent"}`.
  void add(Map<String, dynamic> body) {
    final Map<String, dynamic> item;
    final Object? text = body['text'] ?? body['url'];
    final Object? file = body['file'];
    if (text is String && text.trim().isNotEmpty) {
      if (text.length > 16 * 1024) throw const ShareException('too-large', 413);
      item = <String, dynamic>{'kind': 'text', 'value': text.trim()};
    } else if (file is String && file.isNotEmpty) {
      final List<int> bytes;
      try {
        bytes = base64.decode(base64.normalize(file.trim()));
      } on FormatException {
        throw const ShareException('bad-request', 400);
      }
      if (bytes.isEmpty) throw const ShareException('bad-request', 400);
      if (bytes.length > maxBytes) throw const ShareException('too-large', 413);
      final Object? name = body['name'];
      item = <String, dynamic>{
        'kind': 'file',
        'bytes': base64.encode(bytes),
        if (name is String && name.trim().isNotEmpty)
          'name': name.trim().substring(0, name.trim().length.clamp(0, 200)),
      };
    } else {
      throw const ShareException('bad-request', 400);
    }
    final List<dynamic> items = _live();
    if (items.length >= maxItems) throw const ShareException('inbox-full', 429);
    items.add(<String, dynamic>{
      ...item,
      'at': _now().toUtc().toIso8601String(),
    });
    _store.write(_inbox, <String, dynamic>{'items': items});
  }

  /// Everything waiting, oldest first; the inbox is emptied.
  List<Map<String, dynamic>> take() {
    final List<dynamic> items = _live();
    _store.write(_inbox, <String, dynamic>{'items': <dynamic>[]});
    return <Map<String, dynamic>>[
      for (final Object? i in items) (i! as Map).cast<String, dynamic>(),
    ];
  }

  List<dynamic> _live() {
    final DateTime cutoff = _now().subtract(ttl);
    return <dynamic>[
      for (final Object? i
          in (_store.read(_inbox)['items'] as List?) ?? <dynamic>[])
        if (i is Map &&
            (DateTime.tryParse('${i['at']}')?.isAfter(cutoff) ?? false))
          i,
    ];
  }
}
