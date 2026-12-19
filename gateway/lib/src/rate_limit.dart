/// Token buckets per key (client address), for the gateway's own limits.
class RateLimiter {
  RateLimiter({
    required this.capacity,
    required this.refillPerSecond,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final double capacity;
  final double refillPerSecond;
  final DateTime Function() _now;
  final Map<String, (double, DateTime)> _buckets = <String, (double, DateTime)>{};

  /// Takes one token for [key]; false when none is left.
  bool allow(String key) {
    final DateTime now = _now();
    if (_buckets.length > 10000) {
      _buckets.removeWhere((String _, (double, DateTime) b) =>
          now.difference(b.$2) > const Duration(minutes: 10),);
    }
    final (double, DateTime) b = _buckets[key] ?? (capacity, now);
    final double elapsed = now.difference(b.$2).inMicroseconds / 1e6;
    final double tokens =
        (b.$1 + elapsed * refillPerSecond).clamp(0, capacity).toDouble();
    if (tokens < 1) {
      _buckets[key] = (tokens, now);
      return false;
    }
    _buckets[key] = (tokens - 1, now);
    return true;
  }
}
