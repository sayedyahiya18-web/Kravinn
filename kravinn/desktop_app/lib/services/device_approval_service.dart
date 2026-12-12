import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// A device asking to connect, waiting for the person at the desktop to decide.
class PendingDevice {
  final String requestId;

  /// Shown on both screens so the person approves the request they started.
  ///
  /// Without it, a device that asks at the same moment could be approved by
  /// mistake — the prompt would look identical. Matching two digits is the same
  /// trick Bluetooth pairing uses, and it costs the user nothing.
  final String confirmation;

  /// Stable for one install of the app, so an approved phone is remembered.
  final String deviceId;

  /// What the phone reported about itself: "OnePlus · CPH2449 · Android 14".
  final String label;

  final String address;
  final DateTime requestedAt;

  PendingDevice({
    required this.requestId,
    required this.confirmation,
    required this.deviceId,
    required this.label,
    required this.address,
    required this.requestedAt,
  });

  /// A request nobody answered is dropped rather than left on screen forever.
  bool get isStale =>
      DateTime.now().difference(requestedAt) > const Duration(minutes: 2);

  Map<String, dynamic> toJson() => {
        'requestId': requestId,
        'confirmation': confirmation,
        'label': label,
        'requestedAt': requestedAt.toIso8601String(),
      };
}

/// A device the person has approved before.
class TrustedDevice {
  final String deviceId;
  final String label;
  String address;
  final DateTime approvedAt;
  DateTime lastSeenAt;

  TrustedDevice({
    required this.deviceId,
    required this.label,
    required this.address,
    required this.approvedAt,
    required this.lastSeenAt,
  });

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'label': label,
        'address': address,
        'approvedAt': approvedAt.toIso8601String(),
        'lastSeenAt': lastSeenAt.toIso8601String(),
      };

  static TrustedDevice? fromJson(Map<String, dynamic> json) {
    final id = json['deviceId']?.toString();
    if (id == null || id.isEmpty) return null;
    return TrustedDevice(
      deviceId: id,
      label: json['label']?.toString() ?? 'Unknown device',
      address: json['address']?.toString() ?? '',
      approvedAt:
          DateTime.tryParse(json['approvedAt']?.toString() ?? '') ?? DateTime.now(),
      lastSeenAt:
          DateTime.tryParse(json['lastSeenAt']?.toString() ?? '') ?? DateTime.now(),
    );
  }
}

/// Who is allowed to connect to this desktop.
///
/// The pairing code alone used to be enough, which meant anybody who saw the
/// screen — a photo, a glance, a screen share — could pair silently and the
/// person would never know. Now a correct code only earns a place in a queue,
/// and somebody at the desktop has to say yes.
///
/// This is a different guarantee from the certificate pinning in
/// `ServerIdentity`. Pinning stops the traffic being read or impersonated;
/// approval stops an unwanted device joining in the first place. Neither
/// replaces the other, and the two failures they prevent are unrelated.
class DeviceApprovalService {
  static const String _storeName = 'trusted_devices.json';

  /// Where trusted devices are remembered, when it must not be the real config
  /// directory. Set by tests only.
  static String? storeDirectoryOverride;

  PendingDevice? _pending;
  final Map<String, TrustedDevice> _trusted = {};

  /// Requests that have been decided, kept briefly so the phone's next poll
  /// learns the answer. Request id -> the token, or null when denied.
  final Map<String, String?> _decided = {};

  PendingDevice? get pending {
    final current = _pending;
    if (current != null && current.isStale) {
      _pending = null;
      return null;
    }
    return current;
  }

  List<TrustedDevice> get trusted {
    final all = _trusted.values.toList()
      ..sort((a, b) => b.lastSeenAt.compareTo(a.lastSeenAt));
    return List.unmodifiable(all);
  }

  bool isTrusted(String? deviceId) =>
      deviceId != null && deviceId.isNotEmpty && _trusted.containsKey(deviceId);

  /// Queues a request and returns it, or hands back the one already waiting.
  ///
  /// Only one request is held at a time: two prompts on screen at once is how
  /// the wrong one gets approved.
  ///
  /// Asking twice for the same device returns the same request, unchanged. The
  /// phone pairs by firing at every address it can think of at once — both
  /// `/pair` and `/api/pair`, the address from the QR, and the loopback
  /// fallbacks — and several of those reach this desktop. Minting a fresh
  /// number for each arrival meant the desktop displayed the last one while the
  /// phone displayed the first, so the two never matched; and the phone then
  /// polled a request this service had already thrown away, so approving it
  /// did nothing and the phone waited until it timed out.
  PendingDevice open({
    required String deviceId,
    required String label,
    required String address,
  }) {
    final waiting = pending;
    if (waiting != null && waiting.deviceId == deviceId) return waiting;

    final random = Random.secure();
    final request = PendingDevice(
      requestId: 'req_${random.nextInt(1 << 32).toRadixString(16)}',
      confirmation: (10 + random.nextInt(90)).toString(),
      deviceId: deviceId,
      label: label,
      address: address,
      requestedAt: DateTime.now(),
    );
    _pending = request;
    return request;
  }

  /// Approves the waiting request. [token] is what the phone will collect.
  void approve(String requestId, String token) {
    final request = _pending;
    if (request == null || request.requestId != requestId) return;

    _trusted[request.deviceId] = TrustedDevice(
      deviceId: request.deviceId,
      label: request.label,
      address: request.address,
      approvedAt: DateTime.now(),
      lastSeenAt: DateTime.now(),
    );
    _decided[requestId] = token;
    _pending = null;
    _persist();
  }

  void deny(String requestId) {
    final request = _pending;
    if (request == null || request.requestId != requestId) return;
    _decided[requestId] = null;
    _pending = null;
  }

  /// The outcome of a request, and whether it has been decided at all.
  ///
  /// Reading it consumes it, so a token is handed over once.
  ({bool decided, String? token}) collect(String requestId) {
    if (!_decided.containsKey(requestId)) {
      return (decided: false, token: null);
    }
    final token = _decided.remove(requestId);
    return (decided: true, token: token);
  }

  /// Notes that a trusted device is still around, for the "last seen" column.
  void touch(String deviceId, String address) {
    final device = _trusted[deviceId];
    if (device == null) return;
    device.lastSeenAt = DateTime.now();
    if (address.isNotEmpty) device.address = address;
  }

  /// Withdraws trust. The device has to ask again, and be approved again.
  void revoke(String deviceId) {
    if (_trusted.remove(deviceId) != null) _persist();
  }

  // --- Persistence ----------------------------------------------------------

  static Directory _storeDirectory() {
    final override = storeDirectoryOverride;
    if (override != null) {
      final dir = Directory(override);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return dir;
    }
    final env = Platform.environment;
    final home = env['APPDATA'] ?? env['USERPROFILE'] ?? env['HOME'] ?? '.';
    final dir = Directory('$home${Platform.pathSeparator}.kravinn');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static File _storeFile() =>
      File('${_storeDirectory().path}${Platform.pathSeparator}$_storeName');

  void restore() {
    try {
      final file = _storeFile();
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! List) return;

      for (final entry in decoded) {
        if (entry is! Map) continue;
        final device = TrustedDevice.fromJson(Map<String, dynamic>.from(entry));
        if (device != null) _trusted[device.deviceId] = device;
      }
    } catch (e) {
      debugPrint('Kravinn: could not read the trusted device list: $e');
    }
  }

  void _persist() {
    try {
      _storeFile().writeAsStringSync(
        const JsonEncoder.withIndent('  ')
            .convert(_trusted.values.map((d) => d.toJson()).toList()),
      );
    } catch (e) {
      debugPrint('Kravinn: could not save the trusted device list: $e');
    }
  }
}
