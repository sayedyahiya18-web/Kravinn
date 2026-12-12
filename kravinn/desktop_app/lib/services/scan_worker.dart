import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../models/project_details.dart';
import '../security/audit_log.dart';
import 'project_scanner_service.dart';

/// Runs project scans on a background isolate.
///
/// Scanning is the heaviest thing Kravinn does, and it used to run on the
/// isolate that draws the window. Picking a folder called it immediately, so
/// the first thing a new user did was freeze the app: a cold scan of this
/// repository measured 9.2 seconds, and a scan is allowed 45 by
/// `SecurityConfig.maxScanDuration`. Windows marks a window that stops pumping
/// messages for a few seconds as unresponsive, which is what Store
/// certification saw when a tester selected a folder and reported the product
/// as crashed.
///
/// The isolate is long-lived rather than one per scan. The scanner keeps
/// caches — line counts, git origin lookups, the source index fingerprint, and
/// the byte offsets that let agent transcripts be tailed rather than re-read —
/// and they are worth keeping: the scan that costs 9.2 seconds cold costs 0.6
/// warm. Spawning a fresh isolate for every scan would pay the cold price
/// forever.
///
/// If the isolate cannot be spawned the work runs inline, exactly as it did
/// before. A scan that is slow is worth more than a scan that never happens.
class ScanWorker {
  ScanWorker._();

  static final ScanWorker instance = ScanWorker._();

  static const String opScan = 'scan';
  static const String opFingerprint = 'fingerprint';

  Isolate? _isolate;
  SendPort? _toWorker;
  Future<SendPort?>? _starting;

  /// Set once spawning has failed, so every later scan goes straight inline
  /// rather than paying for another failed spawn.
  bool _unavailable = false;

  int _nextId = 0;
  final Map<int, Completer<Object?>> _pending = {};

  /// True while a background isolate is carrying the scans.
  @visibleForTesting
  bool get isOffloaded => _toWorker != null;

  /// A full scan of [projectPath].
  Future<ProjectDetails> scan(String projectPath) async {
    final port = await _ensureWorker();
    if (port == null) return ProjectScannerService.scanProject(projectPath);

    final payload = await _request(port, opScan, projectPath);
    if (payload == null) return ProjectScannerService.scanProject(projectPath);

    return ProjectDetails.fromJson(Map<String, dynamic>.from(payload as Map));
  }

  /// The cheap check for whether the folder has changed at all.
  ///
  /// It walks the tree and stats every file, so it belongs off the UI isolate
  /// for the same reason the scan does.
  Future<String> changeFingerprint(String projectPath) async {
    final port = await _ensureWorker();
    if (port == null) {
      return ProjectScannerService.changeFingerprint(projectPath);
    }

    final payload = await _request(port, opFingerprint, projectPath);
    if (payload == null) {
      return ProjectScannerService.changeFingerprint(projectPath);
    }
    return payload as String;
  }

  /// Sends one request and waits for its reply.
  ///
  /// Returns null when the worker failed, which puts the caller back on the
  /// inline path rather than losing the scan.
  Future<Object?> _request(SendPort port, String op, String projectPath) async {
    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;

    try {
      port.send([id, op, projectPath]);
    } catch (e) {
      _pending.remove(id);
      debugPrint('Kravinn: the scan worker could not be reached: $e');
      _dropWorker();
      return null;
    }

    return completer.future;
  }

  Future<SendPort?> _ensureWorker() {
    if (_unavailable) return Future.value(null);

    final existing = _toWorker;
    if (existing != null) return Future.value(existing);

    return _starting ??= _spawn();
  }

  Future<SendPort?> _spawn() async {
    final fromWorker = ReceivePort();
    final onExit = ReceivePort();
    final onError = ReceivePort();
    final ready = Completer<SendPort?>();

    fromWorker.listen((message) {
      // The worker's first message is the port to send requests on.
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      _handleReply(message);
    });

    // A worker that dies takes its pending scans with it. Failing them puts
    // their callers back on the inline path, and dropping the worker means the
    // next scan spawns a fresh one.
    void handleDeath(Object? detail) {
      if (detail != null) {
        debugPrint('Kravinn: the scan worker stopped: $detail');
      }
      if (!ready.isCompleted) ready.complete(null);
      _dropWorker();
    }

    onExit.listen(handleDeath);
    onError.listen(handleDeath);

    try {
      _isolate = await Isolate.spawn(
        _scanWorkerMain,
        fromWorker.sendPort,
        onExit: onExit.sendPort,
        onError: onError.sendPort,
        debugName: 'kravinn-scan',
        errorsAreFatal: false,
      );
    } catch (e) {
      // Nothing recoverable to do: scans carry on inline.
      debugPrint('Kravinn: no scan isolate could be started, '
          'scanning on the main isolate instead: $e');
      fromWorker.close();
      onExit.close();
      onError.close();
      _unavailable = true;
      _starting = null;
      return null;
    }

    final port = await ready.future;
    _toWorker = port;
    _starting = null;
    return port;
  }

  /// A reply from the worker: `[id, ok, payload, auditEntries]`.
  void _handleReply(Object? message) {
    if (message is! List || message.length != 4) return;

    final id = message[0];
    final ok = message[1];
    final payload = message[2];
    final audit = message[3];

    // Security events recorded during the scan went into the worker's own log,
    // which nothing reads. Replaying them keeps the log this isolate shows
    // complete. `toJson` hands back newest first, so they are replayed in
    // reverse to land in the order they happened.
    if (audit is List) {
      for (final entry in audit.reversed) {
        if (entry is! Map) continue;
        final event = _eventNamed(entry['event']?.toString());
        if (event == null) continue;
        AuditLog.instance.record(event, entry['detail']?.toString() ?? '');
      }
    }

    if (id is! int) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;

    if (ok == true) {
      completer.complete(payload);
    } else {
      debugPrint('Kravinn: a scan failed on the worker isolate: $payload');
      completer.complete(null);
    }
  }

  static AuditEvent? _eventNamed(String? id) {
    if (id == null) return null;
    for (final event in AuditEvent.values) {
      if (event.id == id) return event;
    }
    return null;
  }

  /// Forgets the worker and fails anything still waiting on it.
  void _dropWorker() {
    _toWorker = null;
    _starting = null;
    _isolate = null;

    final waiting = _pending.values.toList();
    _pending.clear();
    for (final completer in waiting) {
      if (!completer.isCompleted) completer.complete(null);
    }
  }

  /// Stops the worker. Used when the app shuts down, and by tests.
  void dispose() {
    _isolate?.kill(priority: Isolate.immediate);
    _dropWorker();
  }
}

/// The worker's side: one request at a time, forever.
///
/// `await for` finishes each request before taking the next, which is what
/// stops two scans reading and writing the scanner's static caches at once.
Future<void> _scanWorkerMain(SendPort toMain) async {
  final inbox = ReceivePort();
  toMain.send(inbox.sendPort);

  await for (final message in inbox) {
    if (message is! List || message.length != 3) continue;

    final id = message[0];
    final op = message[1];
    final projectPath = message[2];
    if (id is! int || op is! String || projectPath is! String) continue;

    try {
      final Object payload = op == ScanWorker.opScan
          ? (await ProjectScannerService.scanProject(projectPath)).toJson()
          : await ProjectScannerService.changeFingerprint(projectPath);
      toMain.send([id, true, payload, _drainAudit()]);
    } catch (e) {
      // The reply still carries the audit entries: a scan that failed after
      // refusing a path outside the folder must not lose that record.
      toMain.send([id, false, e.toString(), _drainAudit()]);
    }
  }
}

/// Takes the security events this scan recorded, so they can be replayed on
/// the isolate that owns the log the app actually shows.
List<Map<String, dynamic>> _drainAudit() {
  final entries = AuditLog.instance.toJson();
  AuditLog.instance.clear();
  return entries;
}
