import 'crypto_box.dart';
import 'store.dart';
import 'webauthn.dart';

/// How long a session lives.
enum SessionMode {
  /// "Unlock with Face ID" on: short, renewed while the app is used, so a
  /// lost unlocked phone does not keep a door into the LAN open for long.
  short(Duration(minutes: 15), Duration(hours: 12)),

  /// Face ID unlock off: behaves like the Android app with no lock. Still a
  /// passkey on a new device or once expired.
  long(Duration(days: 30), Duration(days: 180));

  const SessionMode(this.idle, this.absolute);

  /// Expires after this long unused.
  final Duration idle;

  /// Expires this long after sign-in whatever happens.
  final Duration absolute;
}

/// A signed-in browser.
class Session {
  Session({
    required this.deviceId,
    required this.csrf,
    required this.mode,
    required this.created,
    required this.lastUsed,
  });

  factory Session.fromJson(Map<String, dynamic> j) => Session(
        deviceId: j['deviceId'] as String,
        csrf: j['csrf'] as String,
        mode: SessionMode.values.byName(j['mode'] as String),
        created: DateTime.parse(j['created'] as String),
        lastUsed: DateTime.parse(j['lastUsed'] as String),
      );

  final String deviceId;
  final String csrf;
  final SessionMode mode;
  final DateTime created;
  DateTime lastUsed;

  bool expiredAt(DateTime now) =>
      now.isAfter(lastUsed.add(mode.idle)) ||
      now.isAfter(created.add(mode.absolute));

  Map<String, dynamic> toJson() => <String, dynamic>{
        'deviceId': deviceId,
        'csrf': csrf,
        'mode': mode.name,
        'created': created.toUtc().toIso8601String(),
        'lastUsed': lastUsed.toUtc().toIso8601String(),
      };
}

/// The result of a sign-in or enrolment: the cookie values to set.
class IssuedSession {
  IssuedSession(this.token, this.session);
  final String token;
  final Session session;
}

/// Refused by [AuthService].
class AuthException implements Exception {
  const AuthException(this.code, [this.status = 401]);
  final String code;
  final int status;
  @override
  String toString() => 'AuthException($code)';
}

/// Enrolment codes, passkeys and sessions.
///
/// Documents in the store:
/// * `auth`: `setupConsumed`, the hashed current enrolment code and expiry.
/// * `devices`: id → name, credential, created, lastUsed.
/// * `sessions`: sha256(token) → [Session].
class AuthService {
  AuthService({
    required JsonStore store,
    required WebAuthnVerifier verifier,
    String? envSetupToken,
    DateTime Function()? clock,
    void Function(String message)? log,
  })  : _store = store,
        _verifier = verifier,
        _envSetupToken = envSetupToken,
        _now = clock ?? DateTime.now,
        _log = log ?? ((String _) {});

  final JsonStore _store;
  final WebAuthnVerifier _verifier;
  final String? _envSetupToken;
  final DateTime Function() _now;
  final void Function(String) _log;

  /// Pending challenges: challenge → (purpose, expiry, ticket/device).
  final Map<String, _Challenge> _challenges = <String, _Challenge>{};

  /// Enrolment tickets (setup code already spent): ticket → expiry.
  final Map<String, DateTime> _tickets = <String, DateTime>{};

  static const Duration _codeLife = Duration(minutes: 15);
  static const Duration _challengeLife = Duration(minutes: 5);

  Map<String, dynamic> get _devices => _store.read('devices');
  bool get hasDevices => _devices.isNotEmpty;

  /// Call at start-up. With no device enrolled and no setup code waiting,
  /// prints a fresh one-time code to the log (or arms `ATRIUM_SETUP_TOKEN`).
  void ensureSetupCode() {
    final Map<String, dynamic> auth = _store.read('auth');
    if (hasDevices) return;
    if (_envSetupToken != null && auth['setupConsumed'] != true) {
      _log('Setup: using ATRIUM_SETUP_TOKEN as the one-time setup code.');
      return;
    }
    final String code = _newCode(permanent: true);
    _log('Setup code (single use, enter it in the Atrium app): $code');
  }

  /// Recovery when every enrolled device is lost: forgets all passkeys,
  /// sessions and share tokens, so the next start prints a new setup code.
  /// Instances and the client certificate are kept.
  void resetDevices() {
    for (final String doc in <String>['devices', 'sessions', 'auth', 'shareTokens']) {
      _store.write(doc, <String, dynamic>{});
    }
    _tickets.clear();
  }

  /// Issues a fresh single-use code for enrolling another device. Only for a
  /// signed-in session; valid for 15 minutes.
  String newEnrolmentCode() => _newCode(permanent: false);

  String _newCode({required bool permanent}) {
    // 10 characters of an unambiguous alphabet, about 50 bits: online
    // guessing is rate limited and every miss is counted.
    const String alphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
    final List<int> r = randomBytes(10);
    final String raw =
        String.fromCharCodes(r.map((int b) => alphabet.codeUnitAt(b % alphabet.length)));
    final String code = '${raw.substring(0, 5)}-${raw.substring(5)}';
    _store.update<void>('auth', (Map<String, dynamic> a) {
      a['code'] = hashToken(_normaliseCode(code));
      a['codeExpires'] = permanent
          ? null
          : _now().add(_codeLife).toUtc().toIso8601String();
      a['codeMisses'] = 0;
    });
    return code;
  }

  static String _normaliseCode(String c) =>
      c.toUpperCase().replaceAll(RegExp('[^A-Z0-9]'), '');

  /// Spends [code] and returns an enrolment ticket. Five misses burn the
  /// current code; a new one then has to come from the logs or an enrolled
  /// device.
  String redeemCode(String code) {
    final Map<String, dynamic> auth = _store.read('auth');
    final String given = _normaliseCode(code);
    bool ok = false;
    bool fromEnv = false;
    if (!hasDevices &&
        _envSetupToken != null &&
        auth['setupConsumed'] != true &&
        constantTimeEquals(given, _normaliseCode(_envSetupToken))) {
      ok = true;
      fromEnv = true;
    } else if (auth['code'] is String) {
      final String? exp = auth['codeExpires'] as String?;
      final bool live = exp == null || _now().isBefore(DateTime.parse(exp));
      ok = live && constantTimeEquals(hashToken(given), auth['code'] as String);
    }
    if (!ok) {
      _store.update<void>('auth', (Map<String, dynamic> a) {
        final int misses = (a['codeMisses'] as int? ?? 0) + 1;
        a['codeMisses'] = misses;
        if (misses >= 5 && a['code'] != null) {
          a.remove('code');
          _log('Setup code burned after 5 wrong attempts. Restart the '
              'gateway (no device enrolled) or make a new code from an '
              'enrolled device.');
        }
      });
      throw const AuthException('bad-code', 403);
    }
    _store.update<void>('auth', (Map<String, dynamic> a) {
      a.remove('code');
      a.remove('codeExpires');
      a['codeMisses'] = 0;
      if (fromEnv || !hasDevices) a['setupConsumed'] = true;
    });
    final String ticket = randomToken();
    _tickets[ticket] = _now().add(_codeLife);
    return ticket;
  }

  /// Options for `navigator.credentials.create()`.
  Map<String, dynamic> registrationOptions({
    required String ticket,
    required String deviceName,
  }) {
    _requireTicket(ticket);
    final String challenge = _challenge(_Purpose.register, ticket);
    return <String, dynamic>{
      'challenge': challenge,
      'rp': <String, String>{'id': _verifier.rpId, 'name': 'Atrium'},
      'user': <String, String>{
        // One owner; each device gets its own random handle so passkeys on
        // different devices don't overwrite each other in a shared keychain.
        'id': randomToken(16),
        'name': 'atrium',
        'displayName': deviceName.isEmpty ? 'Atrium' : 'Atrium - $deviceName',
      },
      'pubKeyCredParams': <Map<String, Object>>[
        <String, Object>{'type': 'public-key', 'alg': -7},
      ],
      'authenticatorSelection': <String, String>{
        'authenticatorAttachment': 'platform',
        'residentKey': 'required',
        'userVerification': 'required',
      },
      'attestation': 'none',
      'timeout': 120000,
      'excludeCredentials': <Map<String, String>>[
        for (final Object? d in _devices.values)
          <String, String>{
            'type': 'public-key',
            'id': ((d! as Map)['credential'] as Map)['id'] as String,
          },
      ],
    };
  }

  /// Stores the new passkey and signs the device in.
  IssuedSession completeRegistration({
    required String ticket,
    required String challenge,
    required String clientDataJson,
    required String attestationObject,
    required String deviceName,
    required SessionMode mode,
  }) {
    _requireTicket(ticket);
    _takeChallenge(challenge, _Purpose.register, ticket);
    final StoredCredential cred;
    try {
      cred = _verifier.verifyRegistration(
        challenge: challenge,
        clientDataJson: clientDataJson,
        attestationObject: attestationObject,
      );
    } on WebAuthnException catch (e) {
      throw AuthException('webauthn:${e.reason}', 400);
    }
    _tickets.remove(ticket);
    final String deviceId = randomToken(12);
    final String now = _now().toUtc().toIso8601String();
    _store.update<void>('devices', (Map<String, dynamic> d) {
      d[deviceId] = <String, dynamic>{
        'name': deviceName.isEmpty ? 'Device' : _clip(deviceName, 60),
        'credential': cred.toJson(),
        'created': now,
        'lastUsed': now,
      };
    });
    _log('Enrolled device $deviceId');
    return _issue(deviceId, mode);
  }

  /// Options for `navigator.credentials.get()`.
  Map<String, dynamic> loginOptions() {
    if (!hasDevices) throw const AuthException('no-devices', 409);
    return <String, dynamic>{
      'challenge': _challenge(_Purpose.login, null),
      'rpId': _verifier.rpId,
      'userVerification': 'required',
      'timeout': 120000,
      'allowCredentials': <Map<String, String>>[
        for (final Object? d in _devices.values)
          <String, String>{
            'type': 'public-key',
            'id': ((d! as Map)['credential'] as Map)['id'] as String,
          },
      ],
    };
  }

  /// Verifies a passkey assertion and signs the device in.
  IssuedSession completeLogin({
    required String challenge,
    required String credentialId,
    required String clientDataJson,
    required String authenticatorData,
    required String signature,
    required SessionMode mode,
  }) {
    _takeChallenge(challenge, _Purpose.login, null);
    final String id = credentialId.replaceAll('=', '');
    final MapEntry<String, dynamic>? device = _devices.entries
        .where((MapEntry<String, dynamic> e) =>
            ((e.value as Map)['credential'] as Map)['id'] == id,)
        .firstOrNull;
    if (device == null) throw const AuthException('unknown-credential');
    final StoredCredential cred = StoredCredential.fromJson(
      ((device.value as Map)['credential'] as Map).cast<String, dynamic>(),
    );
    try {
      _verifier.verifyAssertion(
        credential: cred,
        challenge: challenge,
        clientDataJson: clientDataJson,
        authenticatorData: authenticatorData,
        signature: signature,
      );
    } on WebAuthnException catch (e) {
      throw AuthException('webauthn:${e.reason}');
    }
    _store.update<void>('devices', (Map<String, dynamic> d) {
      final Map<String, dynamic> dev =
          (d[device.key] as Map).cast<String, dynamic>();
      dev['credential'] = cred.toJson();
      dev['lastUsed'] = _now().toUtc().toIso8601String();
      d[device.key] = dev;
    });
    return _issue(device.key, mode);
  }

  /// Signs in a request vouched for by a trusted proxy's identity header.
  IssuedSession proxySession(String identity) =>
      _issue('proxy:${_clip(identity, 80)}', SessionMode.short);

  IssuedSession _issue(String deviceId, SessionMode mode) {
    final String token = randomToken();
    final DateTime now = _now();
    final Session s = Session(
      deviceId: deviceId,
      csrf: randomToken(24),
      mode: mode,
      created: now,
      lastUsed: now,
    );
    _store.update<void>('sessions', (Map<String, dynamic> all) {
      all.removeWhere((String _, dynamic v) =>
          Session.fromJson((v as Map).cast<String, dynamic>()).expiredAt(now),);
      all[hashToken(token)] = s.toJson();
    });
    return IssuedSession(token, s);
  }

  /// The live session for [token], renewed, or null.
  ///
  /// Renewal is written at most once a minute so a busy page does not
  /// rewrite the store on every request.
  Session? sessionFor(String? token) {
    if (token == null || token.isEmpty) return null;
    final String key = hashToken(token);
    final Object? raw = _store.read('sessions')[key];
    if (raw is! Map) return null;
    final Session s = Session.fromJson(raw.cast<String, dynamic>());
    final DateTime now = _now();
    if (s.expiredAt(now)) {
      _store.update<void>('sessions', (Map<String, dynamic> a) => a.remove(key));
      return null;
    }
    if (!s.deviceId.startsWith('proxy:') &&
        !_devices.containsKey(s.deviceId)) {
      return null; // device revoked
    }
    if (now.difference(s.lastUsed) > const Duration(minutes: 1)) {
      s.lastUsed = now;
      _store.update<void>('sessions', (Map<String, dynamic> a) {
        a[key] = s.toJson();
      });
    }
    return s;
  }

  void logout(String? token) {
    if (token == null) return;
    _store.update<void>(
      'sessions',
      (Map<String, dynamic> a) => a.remove(hashToken(token)),
    );
  }

  /// Enrolled devices, without key material.
  List<Map<String, dynamic>> devices() => <Map<String, dynamic>>[
        for (final MapEntry<String, dynamic> e in _devices.entries)
          <String, dynamic>{
            'id': e.key,
            'name': (e.value as Map)['name'],
            'created': (e.value as Map)['created'],
            'lastUsed': (e.value as Map)['lastUsed'],
          },
      ];

  /// Removes a device and every session it holds. Refuses to remove the
  /// last one, which would leave nobody able to enrol a replacement
  /// without restarting the gateway.
  void revoke(String deviceId) {
    if (!_devices.containsKey(deviceId)) {
      throw const AuthException('unknown-device', 404);
    }
    if (_devices.length == 1) {
      throw const AuthException('last-device', 409);
    }
    _store.update<void>('devices', (Map<String, dynamic> d) => d.remove(deviceId));
    _store.update<void>('sessions', (Map<String, dynamic> a) {
      a.removeWhere((String _, dynamic v) => (v as Map)['deviceId'] == deviceId);
    });
    _log('Revoked device $deviceId');
  }

  void _requireTicket(String ticket) {
    final DateTime? exp = _tickets[ticket];
    if (exp == null || _now().isAfter(exp)) {
      _tickets.remove(ticket);
      throw const AuthException('bad-ticket', 403);
    }
  }

  String _challenge(_Purpose purpose, String? ticket) {
    final DateTime now = _now();
    _challenges.removeWhere((String _, _Challenge c) => now.isAfter(c.expires));
    if (_challenges.length > 200) {
      throw const AuthException('busy', 429);
    }
    final String c = randomToken();
    _challenges[c] = _Challenge(purpose, now.add(_challengeLife), ticket);
    return c;
  }

  void _takeChallenge(String challenge, _Purpose purpose, String? ticket) {
    final _Challenge? c = _challenges.remove(challenge.replaceAll('=', ''));
    if (c == null ||
        c.purpose != purpose ||
        c.ticket != ticket ||
        _now().isAfter(c.expires)) {
      throw const AuthException('bad-challenge', 400);
    }
  }

  static String _clip(String s, int n) {
    final String t = s.replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
    return t.length > n ? t.substring(0, n) : t;
  }
}

enum _Purpose { register, login }

class _Challenge {
  _Challenge(this.purpose, this.expires, this.ticket);
  final _Purpose purpose;
  final DateTime expires;
  final String? ticket;
}
