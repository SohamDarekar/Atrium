/// Where the gateway opens the TCP connection for an upstream host, when
/// that differs from what DNS says (`ATRIUM_UPSTREAM_OVERRIDES`).
///
/// Example: every `*.example.dev` name resolves to the server's own
/// Tailscale address, which a container on that server cannot reach, but
/// the reverse proxy serving those names is on the gateway's Docker
/// network:
///
///     pulse.example.dev=direct;*.example.dev=coolify-proxy:443
///
/// Only the socket goes elsewhere. TLS still uses the original name for SNI
/// and certificate validation, and the Host header is unchanged, so a
/// certificate that does not cover the name still fails. Overrides apply
/// only to registered instances, after the forwarder's allow-list check
/// (see `UpstreamClients`), so they cannot open a path to anything new.
library;

/// A connection target for one upstream host.
class UpstreamTarget {
  const UpstreamTarget(this.host, this.port);

  /// Host name or address to connect the socket to. A name is resolved on
  /// each connection (Docker DNS for a container name), never cached here.
  final String host;
  final int port;

  @override
  String toString() => '$host:$port';
}

class _Rule {
  _Rule(this.pattern, this.target);

  /// Lower case; `*.suffix` for a wildcard.
  final String pattern;

  /// Null for `direct`.
  final UpstreamTarget? target;

  bool get wildcard => pattern.startsWith('*.');
  String get suffix => pattern.substring(1); // ".example.dev"
}

/// Parsed `ATRIUM_UPSTREAM_OVERRIDES`. An exact name wins over a wildcard;
/// among wildcards, the longest suffix wins. `direct` means "connect as
/// DNS says", for a name a broader wildcard would otherwise catch.
class UpstreamOverrides {
  UpstreamOverrides._(this._rules);

  /// No overrides.
  static final UpstreamOverrides none = UpstreamOverrides._(<_Rule>[]);

  final List<_Rule> _rules;

  bool get isEmpty => _rules.isEmpty;

  static final RegExp _name = RegExp(r'^(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$');

  /// Reads `name=host:port` or `name=direct` rules separated by `;`.
  /// Throws [FormatException] naming the bad rule.
  factory UpstreamOverrides.parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return none;
    final List<_Rule> rules = <_Rule>[];
    for (final String part in raw.split(';')) {
      final String rule = part.trim();
      if (rule.isEmpty) continue;
      final int eq = rule.indexOf('=');
      if (eq <= 0) {
        throw FormatException('expected name=host:port or name=direct', rule);
      }
      final String pattern = rule.substring(0, eq).trim().toLowerCase();
      final String to = rule.substring(eq + 1).trim();
      if (!_name.hasMatch(pattern) || (pattern.startsWith('*.') && !pattern.substring(2).contains('.'))) {
        throw FormatException('not a host name or *.domain pattern', pattern);
      }
      if (rules.any((_Rule r) => r.pattern == pattern)) {
        throw FormatException('listed twice', pattern);
      }
      if (to.toLowerCase() == 'direct') {
        rules.add(_Rule(pattern, null));
        continue;
      }
      final int colon = to.lastIndexOf(':');
      final String host = colon > 0 ? to.substring(0, colon) : '';
      final int? port = colon > 0 ? int.tryParse(to.substring(colon + 1)) : null;
      if (host.isEmpty || port == null || port < 1 || port > 65535) {
        throw FormatException('target must be host:port or direct', to);
      }
      rules.add(_Rule(pattern, UpstreamTarget(host, port)));
    }
    return UpstreamOverrides._(rules);
  }

  /// Where to connect for [host], or null to connect as DNS says.
  UpstreamTarget? targetFor(String host) {
    final String h = host.toLowerCase();
    _Rule? best;
    for (final _Rule r in _rules) {
      if (!r.wildcard) {
        if (r.pattern == h) return r.target;
        continue;
      }
      if (h.endsWith(r.suffix) &&
          (best == null || r.suffix.length > best.suffix.length)) {
        best = r;
      }
    }
    return best?.target;
  }

  /// For the start-up log: patterns and targets, nothing secret.
  @override
  String toString() => _rules
      .map((_Rule r) => '${r.pattern}=${r.target ?? 'direct'}')
      .join(';');
}
