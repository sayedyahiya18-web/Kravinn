import 'dart:convert';
import 'dart:math';

/// Guards everything the desktop serves over the local network.
///
/// The scanner exposes a project's entire source inventory, git history and
/// dependency list on `0.0.0.0:8080`. Anything reachable on the same Wi-Fi can
/// therefore reach it, so a device has to prove it knows the pairing code the
/// user is looking at before it is given a session, and every later request has
/// to present that session.
class PairingService {
  /// How long a paired session stays valid without re-pairing.
  /// How long a session lasts without being renewed.
  ///
  /// Shorter than it looks like it should be on purpose. The phone polls every
  /// two seconds while it is open, and each authorised request renews the
  /// session, so an app in use never expires. Twelve hours meant a token lifted
  /// once stayed useful for half a day; thirty minutes means it dies shortly
  /// after the phone stops asking.
  static const Duration sessionLifetime = Duration(minutes: 30);

  /// Wrong codes tolerated before pairing is locked.
  ///
  /// A six-digit code is a million possibilities, which is nothing to a script
  /// on the same network. Locking after a handful of misses is what makes the
  /// code meaningful rather than decorative.
  static const int maxAttempts = 5;
  static const Duration lockout = Duration(minutes: 5);

  static final Random _random = Random.secure();

  String? _activeCode;
  final Map<String, DateTime> _sessions = {};

  int _failedAttempts = 0;
  DateTime? _lockedUntil;

  /// Replaces the code a device must present. Any existing session is dropped,
  /// so a rotated code cannot be bypassed by an older pairing.
  void setPairingCode(String code) {
    _activeCode = _normalise(code);
    _failedAttempts = 0;
    _lockedUntil = null;
    _sessions.clear();
    _sessionDevices.clear();
  }

  bool get isLockedOut {
    final until = _lockedUntil;
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;

    _lockedUntil = null;
    _failedAttempts = 0;
    return false;
  }

  Duration get lockoutRemaining {
    final until = _lockedUntil;
    if (until == null) return Duration.zero;
    final left = until.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  /// True once at least one device holds a valid session.
  bool get hasActiveSession {
    _expireStaleSessions();
    return _sessions.isNotEmpty;
  }

  /// Checks a presented code and, if it matches, issues a session token.
  ///
  /// Returns null when the code is wrong, missing or the caller is locked out.
  String? authenticate(String? presented, {String? deviceId}) {
    if (isLockedOut) return null;

    final expected = _activeCode;
    if (expected == null || expected.isEmpty) return null;

    final candidate = _normalise(presented ?? '');
    if (candidate.isEmpty || !_constantTimeEquals(candidate, expected)) {
      _failedAttempts++;
      if (_failedAttempts >= maxAttempts) {
        _lockedUntil = DateTime.now().add(lockout);
      }
      return null;
    }

    _failedAttempts = 0;
    _lockedUntil = null;

    final token = _newToken();
    _sessions[token] = DateTime.now().add(sessionLifetime);
    if (deviceId != null && deviceId.isNotEmpty) {
      _sessionDevices[token] = deviceId;
    }
    return token;
  }

  /// Directly issues a session token for an approved device.
  String issueSession({required String deviceId}) {
    final token = _newToken();
    _sessions[token] = DateTime.now().add(sessionLifetime);
    if (deviceId.isNotEmpty) {
      _sessionDevices[token] = deviceId;
    }
    return token;
  }

  /// Whether a request carries a session that is still valid.
  ///
  /// The token must be one this service issued and has not expired or revoked.
  /// It is checked against this instance's own sessions, which is what lets one
  /// project's token be refused by another project.
  bool isAuthorised(String? token, {String? deviceId}) {
    if (token == null || token.isEmpty) return false;
    _expireStaleSessions();
    if (!_sessions.containsKey(token)) return false;

    // A session belongs to the device it was issued to. Without this, a token
    // read off the wire or lifted from a backup works from anywhere; with it,
    // the thief also has to be the device the owner approved.
    //
    // A session recorded without a device predates this and is accepted, so an
    // upgrade does not silently unpair a phone that is mid-session.
    final boundTo = _sessionDevices[token];
    if (boundTo != null && deviceId != boundTo) return false;

    // Any authorised request renews the session, so a phone in use stays
    // connected and an idle one falls out on its own.
    _sessions[token] = DateTime.now().add(sessionLifetime);
    return true;
  }

  /// Device ids the issued sessions belong to, keyed by token.
  final Map<String, String> _sessionDevices = {};

  void revoke(String? token) {
    if (token == null) return;
    _sessions.remove(token);
    _sessionDevices.remove(token);
  }

  void revokeAll() {
    _sessions.clear();
    _sessionDevices.clear();
  }

  void _expireStaleSessions() {
    final now = DateTime.now();
    _sessions.removeWhere((token, expiry) {
      final expired = now.isAfter(expiry);
      if (expired) _sessionDevices.remove(token);
      return expired;
    });
  }

  /// Accepts the code however the user's device sent it: a bare PIN, spaced
  /// digits, or the full `kravinn-pairing://host:port/PIN-timestamp` payload
  /// produced by the QR code.
  static String _normalise(String raw) {
    var value = raw.trim();

    if (value.contains('kravinn-pairing://')) {
      final withoutQuery = value.split('?').first;
      final lastSegment = withoutQuery.split('/').last;
      value = lastSegment.split('-').first;
    }

    return value.replaceAll(RegExp(r'[^0-9]'), '');
  }

  static String _newToken() {
    final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Compares without leaking, through timing, how much of the code matched.
  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return difference == 0;
  }
}
