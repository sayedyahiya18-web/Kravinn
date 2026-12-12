import 'audit_log.dart';

/// Caps how often one caller may hit an endpoint.
///
/// The server answers anything on the local network that holds a session. A
/// stolen or misbehaving client should not be able to poll the scanner into the
/// ground, and an attacker probing for a working token should run out of
/// attempts long before they run out of guesses.
class RateLimiter {
  RateLimiter({
    this.maxRequests = 120,
    this.window = const Duration(minutes: 1),
  });

  final int maxRequests;
  final Duration window;

  final Map<String, List<DateTime>> _hits = {};

  /// Whether [caller] may make another request now.
  bool allow(String caller) {
    final now = DateTime.now();
    final cutoff = now.subtract(window);

    final timestamps = _hits.putIfAbsent(caller, () => <DateTime>[])
      ..removeWhere((t) => t.isBefore(cutoff));

    if (timestamps.length >= maxRequests) {
      AuditLog.instance.record(
        AuditEvent.rateLimited,
        'Rate limit reached for a client on $caller',
      );
      return false;
    }

    timestamps.add(now);
    return true;
  }

  /// Drops bookkeeping for callers that have gone quiet, so the map cannot
  /// grow without bound over a long session.
  void prune() {
    final cutoff = DateTime.now().subtract(window);
    _hits.removeWhere((_, timestamps) {
      timestamps.removeWhere((t) => t.isBefore(cutoff));
      return timestamps.isEmpty;
    });
  }

  void reset() => _hits.clear();
}
