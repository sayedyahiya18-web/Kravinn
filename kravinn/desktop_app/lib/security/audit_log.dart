import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Security-relevant things that are worth being able to look back on.
enum AuditEvent {
  devicePaired,
  pairingRejected,
  pairingLockedOut,
  deviceRevoked,
  requestRejected,
  rateLimited,
  exportFiltered,
  exportRejected,
  secretDetected,
  sandboxViolation,
  agentActionRequested,
  agentActionRejected,
  settingChanged,
  projectSelected,
  dataDeleted,
}

extension AuditEventId on AuditEvent {
  String get id => toString().split('.').last;
}

class AuditEntry {
  final DateTime at;
  final AuditEvent event;
  final String detail;

  const AuditEntry({required this.at, required this.event, required this.detail});

  Map<String, dynamic> toJson() => {
        'at': at.toIso8601String(),
        'event': event.id,
        'detail': detail,
      };
}

/// A local record of security events, held in memory only.
///
/// The point of the log is to answer "what happened", not "what was in it", so
/// entries carry a description and never a payload. Writing the rejected body
/// or the withheld value into the log would recreate the exposure the control
/// just prevented.
///
/// Nothing is written to disk: a security log on disk is one more file that can
/// leak, and the questions it answers are all about the current session.
class AuditLog {
  AuditLog._();

  static final AuditLog instance = AuditLog._();

  static const int _capacity = 500;

  final Queue<AuditEntry> _entries = Queue<AuditEntry>();

  UnmodifiableListView<AuditEntry> get entries =>
      UnmodifiableListView(_entries.toList().reversed.toList());

  void record(AuditEvent event, String detail) {
    // Truncate rather than trust: a caller could pass something long and
    // unexpected, and the log is not a place for bulk content.
    final safe = detail.length > 200 ? '${detail.substring(0, 197)}...' : detail;

    _entries.addLast(AuditEntry(at: DateTime.now(), event: event, detail: safe));
    while (_entries.length > _capacity) {
      _entries.removeFirst();
    }

    // Console output is the one place a developer might paste a log publicly,
    // so it carries the event name and nothing else.
    if (kDebugMode) debugPrint('[audit] ${event.id}: $safe');
  }

  void clear() => _entries.clear();

  List<Map<String, dynamic>> toJson() =>
      entries.map((e) => e.toJson()).toList();
}
