import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../models/project_details.dart';
import '../security/telemetry_dto.dart';
import 'pairing_service.dart';

/// The project the desktop has open, with its way in.
///
/// It carries its own pairing service — its own code, its own sessions and its
/// own lockout — so the code on screen is the code that pairs a device to this
/// folder and to nothing else.
class KravinnProject {
  final String projectKey;
  final String projectPath;
  final String projectName;
  final PairingService pairing = PairingService();

  String pairingPin = '';
  String qrPayload = '';
  int secondsRemaining = 0;

  /// The most recent scan. Null until this project has been scanned once.
  ProjectDetails? details;
  DateTime? lastScannedAt;

  KravinnProject({
    required this.projectKey,
    required this.projectPath,
    required this.projectName,
  });

  bool get isPaired => pairing.hasActiveSession;

  /// The code's remaining life as mm:ss.
  String get countdown {
    final minutes = (secondsRemaining ~/ 60).toString();
    final seconds = (secondsRemaining % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  /// True when the last scan is old enough to be worth redoing.
  bool isStale(Duration maxAge) {
    final at = lastScannedAt;
    return at == null || DateTime.now().difference(at) > maxAge;
  }
}

/// The one project the desktop scans, and the device paired to it.
///
/// The desktop holds a single project at a time by design: one folder open, one
/// pairing code, one scanner. Opening another folder replaces it, which retires
/// the paired session with it — the token was issued for the folder that is no
/// longer open, so continuing to honour it would serve one project's telemetry
/// under another project's name.
class ProjectSlot {
  /// How long a pairing code lives before it is replaced.
  static const int codeLifetimeSeconds = 154;

  /// Where the store lives, when it must not be the user's real config
  /// directory. Set by tests only: without it a test run rewrites the folder
  /// the desktop app reopens on launch.
  static String? storeDirectoryOverride;

  KravinnProject? _project;

  KravinnProject? get project => _project;

  bool get hasProject => _project != null;

  /// Where the open folder is remembered between runs.
  ///
  /// Only the path is stored. The pairing code and any live session are
  /// deliberately left out: a code is short-lived by design, and writing a
  /// session token to disk would let anyone who reads the file talk to the
  /// desktop as an already-paired device. The project gets a fresh code every
  /// time the app starts.
  static File _storeFile() {
    return File('${_storeDirectory().path}${Platform.pathSeparator}'
        'desktop_project.json');
  }

  /// The store written by builds that kept a list of projects.
  ///
  /// Read once on restore so updating the app keeps whatever folder was open,
  /// rather than dropping the user back on the fallback directory.
  static File _legacyStoreFile() {
    return File('${_storeDirectory().path}${Platform.pathSeparator}'
        'desktop_projects.json');
  }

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

  void _persist() {
    try {
      final project = _project;
      if (project == null) {
        final file = _storeFile();
        if (file.existsSync()) file.deleteSync();
        return;
      }

      _storeFile().writeAsStringSync(jsonEncode({
        'path': project.projectPath,
        'name': project.projectName,
      }));
    } catch (e) {
      // Losing the path is recoverable; the user reopens the folder.
      // ignore: avoid_print
      print('[KRAVINN] Could not save the open project: $e');
    }
  }

  /// Reopens whatever folder was open last time.
  ///
  /// A folder that has since been deleted or moved is dropped rather than kept
  /// as a project that cannot be scanned.
  void restore({required String localIp, required List<String> alternateIps}) {
    final path = _savedPath();
    if (path == null) return;
    if (!Directory(path).existsSync()) return;
    open(path, localIp: localIp, alternateIps: alternateIps);
  }

  String? _savedPath() {
    try {
      final file = _storeFile();
      if (file.existsSync()) {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          final path = decoded['path']?.toString();
          if (path != null && path.isNotEmpty) return path;
        }
      }

      // Fall back to the list an older build wrote, taking the first entry.
      // The list is consumed rather than read: leaving it in place would
      // resurrect a project on the next launch after the user closed it.
      final legacy = _legacyStoreFile();
      if (legacy.existsSync()) {
        String? migrated;
        final decoded = jsonDecode(legacy.readAsStringSync());
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final path = entry['path']?.toString();
            if (path != null && path.isNotEmpty) {
              migrated = path;
              break;
            }
          }
        }
        legacy.deleteSync();
        if (migrated != null) return migrated;
      }
    } catch (e) {
      // ignore: avoid_print
      print('[KRAVINN] Could not read the saved project: $e');
    }
    return null;
  }

  /// Opens [projectPath] as the project on screen.
  ///
  /// Reopening the folder already open is a no-op, so a device stays paired.
  /// Opening a different folder replaces this one and retires its sessions.
  /// Opening a project is what mints its pairing code, so this is the only
  /// place a new QR comes from.
  /// The certificate fingerprint advertised in the QR, if the server has one.
  ///
  /// Set by the screen once the TLS identity is ready. A QR minted before that
  /// carries no fingerprint, and a phone that scans it will ask the user to
  /// confirm the fingerprint by eye instead.
  String? certificateFingerprint;

  String? getSavedPath() => _savedPath();

  /// Directly issues a session for an approved device on the current project.
  String? issueSessionForDevice(String deviceId) {
    return _project?.pairing.issueSession(deviceId: deviceId);
  }

  KravinnProject open(
    String projectPath, {
    required String localIp,
    required List<String> alternateIps,
    String? activeDeviceId,
    List<String>? preserveDeviceIds,
  }) {
    final key = TelemetryDto.projectKey(projectPath);
    final existing = _project;
    if (existing != null && existing.projectKey == key) {
      if (activeDeviceId != null && activeDeviceId.isNotEmpty) {
        existing.pairing.issueSession(deviceId: activeDeviceId);
      }
      if (preserveDeviceIds != null) {
        for (final id in preserveDeviceIds) {
          if (id.isNotEmpty) existing.pairing.issueSession(deviceId: id);
        }
      }
      return existing;
    }

    existing?.pairing.revokeAll();

    final normalised = projectPath.replaceAll('/', r'\');
    final segments = normalised.split(r'\').where((s) => s.isNotEmpty).toList();

    final project = KravinnProject(
      projectKey: key,
      projectPath: projectPath,
      projectName: segments.isEmpty ? projectPath : segments.last,
    );

    _project = project;
    rotateCode(localIp: localIp, alternateIps: alternateIps);

    // Issue sessions for devices that should stay connected
    if (activeDeviceId != null && activeDeviceId.isNotEmpty) {
      project.pairing.issueSession(deviceId: activeDeviceId);
    }
    if (preserveDeviceIds != null) {
      for (final id in preserveDeviceIds) {
        if (id.isNotEmpty) project.pairing.issueSession(deviceId: id);
      }
    }

    _persist();
    return project;
  }

  /// Closes the open project and drops the device paired to it.
  void close() {
    _project?.pairing.revokeAll();
    _project = null;
    _persist();
  }

  /// Issues a fresh code, retiring any session the old one authorised.
  void rotateCode({
    required String localIp,
    required List<String> alternateIps,
  }) {
    final project = _project;
    if (project == null) return;

    // Random.secure: a predictable pairing code is the same as no code.
    final pin = 100000 + Random.secure().nextInt(900000);
    project.pairingPin =
        '${pin.toString().substring(0, 3)} ${pin.toString().substring(3)}';
    project.secondsRemaining = codeLifetimeSeconds;
    project.qrPayload = _buildPayload(project, pin, localIp, alternateIps);
    project.pairing.setPairingCode(pin.toString());
  }

  /// Rebuilds the QR against the current addresses.
  ///
  /// The machine's real IP is discovered asynchronously, so a project opened at
  /// startup can have minted its code against a placeholder address. The code
  /// itself is left alone — only where to reach it changes — so a device
  /// already paired stays paired.
  void refreshEndpoints({
    required String localIp,
    required List<String> alternateIps,
  }) {
    final project = _project;
    if (project == null) return;

    final pin = project.pairingPin.replaceAll(' ', '');
    if (pin.isEmpty) return;
    project.qrPayload = _buildPayload(project, int.parse(pin), localIp, alternateIps);
  }

  String _buildPayload(
    KravinnProject project,
    int pin,
    String localIp,
    List<String> alternateIps,
  ) {
    final others = alternateIps.where((ip) => ip != localIp).join(',');
    final params = <String>[
      // The project travels in the code so a phone that scans it knows which
      // folder it is now looking at, and can label its own telemetry with it.
      'project=${Uri.encodeQueryComponent(project.projectKey)}',
      'name=${Uri.encodeQueryComponent(project.projectName)}',
      if (others.isNotEmpty) 'ips=$others',
      // The phone pins this and refuses any other certificate, which is what
      // stops something else on the network answering in the desktop's place.
      if (certificateFingerprint != null) 'fp=$certificateFingerprint',
    ];

    return 'kravinn-pairing://$localIp:8080/'
        '$pin-${DateTime.now().millisecondsSinceEpoch}?${params.join('&')}';
  }

  /// The open project, if [token] is a session it issued.
  ///
  /// A token is issued by this project's pairing service and accepted by no
  /// other, so the token alone says whether a request is about the project that
  /// is actually open — the caller is never trusted to say.
  KravinnProject? forToken(String? token, {String? deviceId}) {
    if (token == null || token.isEmpty) return null;
    final project = _project;
    if (project == null) return null;
    return project.pairing.isAuthorised(token, deviceId: deviceId)
        ? project
        : null;
  }

  /// Tries a presented pairing code against the open project.
  ///
  /// Returns the session token it issued, or null when the code did not match.
  String? authenticate(String? presentedCode, {String? deviceId}) {
    final project = _project;
    if (project == null || project.pairing.isLockedOut) return null;
    return project.pairing.authenticate(presentedCode, deviceId: deviceId);
  }

  /// True when repeated wrong codes have locked pairing for now.
  bool get isLockedOut => _project?.pairing.isLockedOut ?? false;

  Duration get lockoutRemaining =>
      _project?.pairing.lockoutRemaining ?? Duration.zero;

  /// Ticks the countdown while the project is still waiting for a device.
  ///
  /// Returns true on the tick the code runs out. A code only exists to get a
  /// device connected, so once one is paired the countdown stops: rotating a
  /// code clears the session, so continuing to rotate after pairing would drop
  /// the connected device every time the timer ran out.
  bool tick() {
    final project = _project;
    if (project == null || project.isPaired) return false;
    if (project.secondsRemaining <= 0) return false;

    project.secondsRemaining--;
    return project.secondsRemaining == 0;
  }
}
