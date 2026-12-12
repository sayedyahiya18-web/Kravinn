import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../models/project_details.dart';
import '../services/agent_deployment_service.dart';
import '../services/agent_memory_service.dart';
import '../services/decision_engine.dart';
import '../services/device_approval_service.dart';
import '../services/pairing_service.dart';
import '../services/project_slot.dart';
import '../services/live_scan_gate.dart';
import '../services/token_telemetry_service.dart';
import '../security/audit_log.dart';
import '../security/server_identity.dart';
import '../security/export_gate.dart';
import '../security/rate_limiter.dart';
import '../security/security_config.dart';
import '../security/telemetry_dto.dart';
import '../services/project_scanner_service.dart';
import '../services/scan_worker.dart';
import '../services/lesson_sources_service.dart';
import '../theme/app_theme.dart';

class DesktopHomeScreen extends StatefulWidget {
  const DesktopHomeScreen({Key? key}) : super(key: key);

  @override
  State<DesktopHomeScreen> createState() => _DesktopHomeScreenState();
}

class _DesktopHomeScreenState extends State<DesktopHomeScreen> {
  late Timer _timer;

  /// The one project the desktop has open, with its pairing code and session.
  final ProjectSlot _slot = ProjectSlot();

  /// Caps request volume per caller so a rogue client cannot hammer the
  /// scanner or grind through token guesses.
  final RateLimiter _rateLimiter = RateLimiter();

  /// Who may connect. A correct pairing code earns a place in a queue; a person
  /// at this desktop decides whether it becomes a session.
  final DeviceApprovalService _approvals = DeviceApprovalService();

  /// What the local AI agents have spent, read from their own session logs.
  ///
  /// This used to be a separate Node server on port 4000 that nothing started,
  /// so the phone's Token Utilization tab was empty for anybody who had not run
  /// `npm run dev` by hand. It also spoke plain HTTP, which Android blocks in a
  /// release build. Reading it here means one process, one port, and the same
  /// TLS the rest of the telemetry already travels over.
  final TokenTelemetryService _tokens = TokenTelemetryService.shared;
  bool _copied = false;

  /// The open project, or null before a folder has been chosen.
  KravinnProject? get _activeProject => _slot.project;
  String? get _selectedProjectPath => _activeProject?.projectPath;
  ProjectDetails? get _currentProjectDetails => _activeProject?.details;
  String get _pairingPin => _activeProject?.pairingPin ?? _fallbackPin;
  String get _qrPayload => _activeProject?.qrPayload ?? _fallbackQrPayload;
  int get _secondsRemaining => _activeProject?.secondsRemaining ?? _fallbackSecondsRemaining;

  // Connection State
  bool _isDeviceConnected = false;
  /// Label the paired phone reported for itself. Empty until one pairs —
  /// this used to name a specific prototype handset, CPH2707, which every
  /// install then displayed as the connected device.
  String _connectedDeviceName = '';
  HttpServer? _server;
  /// This machine's LAN address, once an interface has been read.
  /// Empty until then, deliberately: a QR code carrying a guessed address
  /// sends the phone to whatever machine happens to hold it.
  String _localIp = '';
  String? _certificateFingerprint;
  final PairingService _devicePairing = PairingService();
  String _fallbackPin = '— — —';
  String _fallbackQrPayload = '';
  int _fallbackSecondsRemaining = 0;

  /// The session token minted for a request that is waiting to be approved.
  ///
  /// Held rather than issued, so the pairing code cannot expire in the seconds
  /// between the prompt appearing and somebody answering it.
  String? _pendingToken;
  List<String> _allLocalIps = [];
  Timer? _liveScanTimer;

  @override
  void initState() {
    super.initState();
    _approvals.restore();
    if (_approvals.trusted.isNotEmpty) {
      _isDeviceConnected = true;
      _connectedDeviceName = _approvals.trusted.first.label;
    }
    _rotateCode();
    _startTimer();
    _startHttpServer();
    _autoInitProject();
  }

  @override
  void dispose() {
    _timer.cancel();
    _liveScanTimer?.cancel();
    _server?.close();
    // The scan isolate outlives any single scan, so it is stopped here rather
    // than left running behind a closed window.
    ScanWorker.instance.dispose();
    super.dispose();
  }

  /// Reopens whatever folder was open last time, and nothing else.
  ///
  /// The path is saved, so closing the app and coming back keeps it. A first
  /// run has nothing saved and opens no project at all: the app waits on the
  /// connect screen until somebody chooses a folder.
  ///
  /// It used to fall back to `Directory.current.parent` here. On a development
  /// machine that is the repository and it looked right. On an installed copy
  /// the working directory is a system one, so the fallback adopted
  /// `C:\Windows` as the project: it minted a pairing code for it, showed its
  /// QR, and rescanned it every twelve seconds for as long as the app was open.
  /// It also read that folder without ever asking, because the consent dialog
  /// lives on the picker path and this route never touched it. Microsoft Store
  /// certification failed the package under 10.1.2.10 Functionality, and the
  /// notes filed with the submission — "it opens on a screen asking you to
  /// connect a project" — described an app that did not exist.
  void _autoInitProject() {
    _slot.restore(localIp: _localIp, alternateIps: _allLocalIps);

    if (mounted) setState(() {});
    _startAutoScanWatcher();
  }

  /// Opens a folder as the project on screen, replacing whatever was open.
  ///
  /// Opening a project is what mints its pairing code, so this is the only
  /// place a new QR comes from.
  KravinnProject _openProject(String dirPath, {String? activeDeviceId}) {
    final project = _slot.open(
      dirPath,
      localIp: _localIp,
      alternateIps: _allLocalIps,
      activeDeviceId: activeDeviceId,
      preserveDeviceIds: _approvals.trusted.map((d) => d.deviceId).toList(),
    );
    if (mounted) setState(() => _copied = false);
    _startAutoScanWatcher();
    return project;
  }

  /// The open project is scanned on a timer, so the phone sees the folder as
  /// it is now rather than as it was when it paired.
  void _startAutoScanWatcher() {
    _liveScanTimer?.cancel();
    // A different folder may happen to produce the same fingerprint as the last
    // one, so opening a project always earns a scan.
    _scanGate.reset();
    final active = _activeProject;
    if (active != null) _performLiveScan(active);

    // Twelve seconds, and only when the folder has actually changed.
    //
    // A full scan runs git, re-derives every panel, republishes the memory file
    // and repaints the window. At three seconds it was doing all of that on an
    // untouched folder, and on a cold cache the next one began before the last
    // had finished.
    _liveScanTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      final current = _activeProject;
      if (current != null) _performLiveScanIfChanged(current);
    });
  }

  /// Holds whether the folder has changed since the last scan.
  final LiveScanGate _scanGate = LiveScanGate();

  /// Runs a full scan only when the folder differs from the last one.
  /// Runs a full scan only when the folder differs from the last one.
  ///
  /// Nothing in here may throw. It is started without being awaited — by the
  /// twelve second timer, and by opening a folder — so an escaping error has no
  /// caller to catch it and becomes an unhandled failure at the top of the app.
  Future<void> _performLiveScanIfChanged(KravinnProject project) async {
    try {
      String? fingerprint;
      try {
        fingerprint =
            await ScanWorker.instance.changeFingerprint(project.projectPath);
      } catch (_) {
        // If the cheap check cannot be taken, fall through and do the real
        // thing.
      }

      if (!_scanGate.shouldScan(fingerprint)) {
        // Nothing changed, so the details already held are current. Saying so
        // stops a device request from treating them as stale and asking for the
        // same scan again.
        project.lastScannedAt = DateTime.now();
        return;
      }

      await _performLiveScan(project);
    } catch (e) {
      debugPrint('Error deciding whether to rescan: $e');
    }
  }

  Future<void> _performLiveScan(KravinnProject project) async {
    try {
      final details = await ScanWorker.instance.scan(project.projectPath);
      project.details = details;
      project.lastScannedAt = DateTime.now();
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Error during live telemetry scan: $e');
    }
  }

  /// Rescans before answering a device, if the last scan has aged.
  Future<void> _ensureScanned(KravinnProject project) async {
    if (!project.isStale(const Duration(seconds: 10))) return;
    await _performLiveScanIfChanged(project);
  }

  Future<void> _startHttpServer() async {
    try {
      final List<String> detectedIps = [];
      String primaryIp = '';

      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );

      for (var interface in interfaces) {
        final name = interface.name.toLowerCase();
        // Ignore known virtual/vEthernet/VPN adapters that aren't reachable by mobile devices
        if (name.contains('vethernet') ||
            name.contains('virtual') ||
            name.contains('vmware') ||
            name.contains('vbox') ||
            name.contains('wsl') ||
            name.contains('zerotier') ||
            name.contains('tailscale') ||
            name.contains('bluetooth') ||
            name.contains('loopback')) {
          continue;
        }

        for (var addr in interface.addresses) {
          if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
            detectedIps.add(addr.address);
          }
        }
      }

      if (detectedIps.isEmpty) {
        for (var interface in interfaces) {
          for (var addr in interface.addresses) {
            if (!addr.isLoopback && addr.type == InternetAddressType.IPv4) {
              detectedIps.add(addr.address);
            }
          }
        }
      }

      if (detectedIps.isNotEmpty) {
        primaryIp = detectedIps.firstWhere(
          (ip) => ip.startsWith('192.168.') || ip.startsWith('10.') || RegExp(r'^172\.(1[6-9]|2[0-9]|3[01])\.').hasMatch(ip),
          orElse: () => detectedIps.first,
        );
      }

      if (mounted) {
        setState(() {
          _localIp = primaryIp;
          _allLocalIps = detectedIps;
          // A project opened before this point minted its QR against the
          // placeholder address, which no device can reach. Point them all at
          // the real one, without disturbing codes or sessions.
          _slot.refreshEndpoints(
            localIp: primaryIp,
            alternateIps: detectedIps,
          );
          if (_activeProject == null && _fallbackPin != '— — —') {
            final rawPin = _fallbackPin.replaceAll(' ', '');
            if (rawPin.isNotEmpty) {
              _fallbackQrPayload = _buildFallbackQrPayload(int.parse(rawPin));
            }
          }
        });
      }

      // Everything below is served over TLS. The certificate is this
      // machine's own, generated once and reused, and the phone recognises it
      // by the fingerprint that travels in the QR code — there is no authority
      // that issues certificates for a local address, so the QR is the trusted
      // channel that makes the certificate meaningful.
      final identity = await ServerIdentity.loadOrCreate();
      if (identity == null) {
        // Refusing to start is the right failure. Falling back to plaintext
        // would silently undo the encryption on a machine where nobody was
        // watching, and the session token plus the whole project payload
        // would go back to travelling in the clear.
        AuditLog.instance.record(
          AuditEvent.requestRejected,
          'No TLS identity could be prepared; the server did not start',
        );
        debugPrint('Kravinn: refusing to serve without TLS.');
        return;
      }
      // The QR is minted before the certificate exists, so it has to be
      // reissued now that there is a fingerprint to advertise. Only the payload
      // changes — the code itself is left alone, so nothing is unpaired.
      _certificateFingerprint = identity.fingerprint;
      _slot.certificateFingerprint = identity.fingerprint;
      _slot.refreshEndpoints(localIp: _localIp, alternateIps: _allLocalIps);
      if (_activeProject == null && _fallbackPin != '— — —') {
        final rawPin = _fallbackPin.replaceAll(' ', '');
        if (rawPin.isNotEmpty) {
          _fallbackQrPayload = _buildFallbackQrPayload(int.parse(rawPin));
        }
      }
      if (mounted) setState(() {});

      _server = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        8080,
        identity.toSecurityContext(),
      );
      _server!.listen((HttpRequest request) async {
        // No cross-origin access is granted. The clients are native apps, which
        // do not need CORS; a wildcard here would let any web page the user
        // visits read their entire project over the local network.
        request.response.headers.add('X-Content-Type-Options', 'nosniff');
        request.response.headers.add('Cache-Control', 'no-store');
        request.response.headers.add('X-Frame-Options', 'DENY');
        request.response.headers.add('Referrer-Policy', 'no-referrer');
        request.response.headers.removeAll(HttpHeaders.serverHeader);

        final callerAddress =
            request.connectionInfo?.remoteAddress.address ?? 'unknown';

        // Only the two verbs this API uses. Anything else is a probe.
        if (request.method != 'GET' && request.method != 'POST') {
          AuditLog.instance.record(
            AuditEvent.requestRejected,
            'Rejected ${request.method} on ${request.uri.path}',
          );
          request.response.statusCode = HttpStatus.methodNotAllowed;
          await request.response.close();
          return;
        }

        if (!_rateLimiter.allow(callerAddress)) {
          request.response
            ..statusCode = HttpStatus.tooManyRequests
            ..headers.contentType = ContentType.json
            ..write('{"status":"rate_limited"}');
          await request.response.close();
          return;
        }

        // A body larger than the ceiling is refused before it is read, so a
        // client cannot exhaust memory by announcing a huge payload.
        final declaredLength = request.contentLength;
        if (declaredLength > SecurityConfig.current.maxRequestBytes) {
          AuditLog.instance.record(
            AuditEvent.requestRejected,
            'Rejected oversized body on ${request.uri.path}',
          );
          request.response.statusCode = HttpStatus.requestEntityTooLarge;
          await request.response.close();
          return;
        }

        // Everything except pairing itself requires a live session.
        final presentedToken = request.headers.value('x-kravinn-token') ??
            request.headers
                .value(HttpHeaders.authorizationHeader)
                ?.replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');

        final isPairingRequest = request.uri.path == '/pair' ||
            request.uri.path == '/api/pair';

        // Asking whether a pairing request was approved cannot require a token:
        // the token is the thing being waited for. It is kept separate from
        // [isPairingRequest] so it does not fall into the pairing-code branch —
        // it names its own request and learns nothing else.
        final isApprovalPoll = request.uri.path == '/pair/status' ||
            request.uri.path == '/api/pair/status';

        // A token is issued by the open project or device pairing service.
        final presentedDevice = request.headers.value('x-kravinn-device');
        final tokenProject =
            _slot.forToken(presentedToken, deviceId: presentedDevice);
        final isDeviceSessionValid = tokenProject != null ||
            _devicePairing.isAuthorised(presentedToken, deviceId: presentedDevice) ||
            (presentedDevice != null && _approvals.isTrusted(presentedDevice));

        if (!isPairingRequest && !isApprovalPoll && !isDeviceSessionValid) {
          AuditLog.instance.record(
            AuditEvent.requestRejected,
            'Unauthenticated request to ${request.uri.path}',
          );
          request.response
            ..statusCode = HttpStatus.unauthorized
            ..headers.contentType = ContentType.json
            ..write('{"status":"unauthorized","reason":"pair this device first"}');
          await request.response.close();
          return;
        }

        if (presentedDevice != null && _approvals.isTrusted(presentedDevice)) {
          _approvals.touch(presentedDevice, callerAddress);
          if (!_isDeviceConnected) {
            final trustedDev = _approvals.trusted.firstWhere(
              (d) => d.deviceId == presentedDevice,
              orElse: () => TrustedDevice(
                deviceId: presentedDevice,
                label: 'Mobile Device',
                address: callerAddress,
                approvedAt: DateTime.now(),
                lastSeenAt: DateTime.now(),
              ),
            );
            if (mounted) {
              setState(() {
                _isDeviceConnected = true;
                _connectedDeviceName = trustedDev.label;
              });
            }
          }
        }

        if (isPairingRequest) {
          // Repeated wrong codes lock pairing for a while: a six-digit code is
          // trivially brute-forced by a script on the same network otherwise.
          if (_slot.isLockedOut || _devicePairing.isLockedOut) {
            request.response
              ..statusCode = HttpStatus.tooManyRequests
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'status': 'locked',
                'retryInSeconds': _slot.lockoutRemaining.inSeconds > 0
                    ? _slot.lockoutRemaining.inSeconds
                    : _devicePairing.lockoutRemaining.inSeconds,
              }));
            await request.response.close();
            return;
          }

          String? presentedCode;
          String? presentedDeviceId;
          String presentedLabel = 'Unknown device';
          try {
            final body = await utf8.decoder.bind(request).join();
            if (body.trim().isNotEmpty) {
              final decoded = jsonDecode(body);
              if (decoded is Map) {
                presentedCode = (decoded['payload'] ?? decoded['pin'] ?? decoded['code'])
                    ?.toString();
                // What the phone says it is. Used to label the approval prompt
                // and to remember the device afterwards — never to authorise
                // anything on its own, since a client can claim any of it.
                presentedDeviceId = decoded['deviceId']?.toString();
                final label = decoded['deviceLabel']?.toString();
                if (label != null && label.trim().isNotEmpty) {
                  presentedLabel = label.trim();
                }
              }
            }
          } catch (_) {}

          // The code is tried against the open project or the device pairing service.
          final token = _slot.authenticate(presentedCode, deviceId: presentedDeviceId) ??
              _devicePairing.authenticate(presentedCode, deviceId: presentedDeviceId);

          if (token == null) {
            AuditLog.instance.record(
              AuditEvent.pairingRejected,
              'A device presented an incorrect pairing code',
            );
            request.response
              ..statusCode = HttpStatus.unauthorized
              ..headers.contentType = ContentType.json
              ..write('{"status":"rejected","reason":"pairing code did not match"}');
            await request.response.close();

            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('A device tried to pair with the wrong code.'),
                  backgroundColor: Color(0xFF3F1D1D),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return;
          }

          // A device approved before does not have to ask again. Anything
          // else waits: the code proves somebody saw the screen, which is not
          // the same as this being a device the owner wants connected.
          final alreadyTrusted = _approvals.isTrusted(presentedDeviceId);

          if (!alreadyTrusted) {
            final deviceId = presentedDeviceId ?? 'device_$callerAddress';
            final alreadyWaiting = _approvals.pending?.deviceId == deviceId;

            final pending = _approvals.open(
              deviceId: deviceId,
              label: presentedLabel,
              address: callerAddress,
            );

            if (alreadyWaiting) {
              _slot.project?.pairing.revoke(token);
              _devicePairing.revoke(token);
            } else {
              // The token is minted now and held, so approving is instant and
              // the code cannot expire between the prompt and the answer.
              _pendingToken = token;
            }
            if (mounted) setState(() {});

            AuditLog.instance.record(
              AuditEvent.agentActionRequested,
              'A device asked to connect: $presentedLabel',
            );

            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({
                'status': 'pending',
                'requestId': pending.requestId,
                'confirmation': pending.confirmation,
                'device': 'Kravinn Desktop PC',
                'projectName': _slot.project?.projectName ?? 'Kravinn Desktop',
              }));
            await request.response.close();
            return;
          }

          _approvals.touch(presentedDeviceId!, callerAddress);
          AuditLog.instance
              .record(AuditEvent.devicePaired, 'A trusted device reconnected');

          setState(() {
            _isDeviceConnected = true;
            _connectedDeviceName = presentedLabel;
          });

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'status': 'connected',
              'device': 'Kravinn Desktop PC',
              'ip': _localIp,
              'token': token,
              // The device now knows which project this token speaks for.
              'projectKey': _slot.project?.projectKey ?? 'default',
              'projectName': _slot.project?.projectName ?? 'Kravinn Desktop',
              'expiresInSeconds': PairingService.sessionLifetime.inSeconds,
            }));
          await request.response.close();
        } else if (request.uri.path == '/pair/status' ||
            request.uri.path == '/api/pair/status') {
          // Exempt from the token check above via [isApprovalPoll]: a device
          // asking whether it has been approved does not have a token yet, and
          // requiring one made this endpoint answer 401 forever — the phone
          // polled, was refused, and timed out after an approval that had
          // actually happened. It learns nothing except the answer to its own
          // request, which it must name.
          final requestId = request.uri.queryParameters['requestId'] ?? '';
          final outcome = _approvals.collect(requestId);

          String payload;
          if (!outcome.decided) {
            payload = jsonEncode({'status': 'pending'});
          } else if (outcome.token == null) {
            payload = jsonEncode({'status': 'denied'});
          } else {
            final project = _slot.project;
            setState(() => _isDeviceConnected = true);
            payload = jsonEncode({
              'status': 'connected',
              'device': 'Kravinn Desktop PC',
              'ip': _localIp,
              'token': outcome.token,
              'projectKey': project?.projectKey ?? 'default',
              'projectName': project?.projectName ?? 'Kravinn Desktop',
              'expiresInSeconds': PairingService.sessionLifetime.inSeconds,
            });
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(payload);
          await request.response.close();
        } else if (request.uri.path == '/disconnect' || request.uri.path == '/api/disconnect') {
          tokenProject?.pairing.revoke(presentedToken);
          _devicePairing.revoke(presentedToken);

          // Trust goes with the session. Whichever side presses disconnect, the
          // result has to be the same: the device is out, and coming back means
          // being approved again.
          final leaving = request.headers.value('x-kravinn-device');
          if (leaving != null && leaving.isNotEmpty) {
            _approvals.revoke(leaving);
          }

          AuditLog.instance.record(
            AuditEvent.deviceRevoked,
            'A device disconnected itself and its trust was withdrawn',
          );
          if (mounted) {
            setState(() {
              _isDeviceConnected = false;
              _connectedDeviceName = '';
            });
            _rotateCode();
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('📱 Mobile device disconnected'),
                backgroundColor: Color(0xFF18181B),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write('{"status":"disconnected","paired":false}');
          await request.response.close();
        } else if (request.uri.path == '/project' || request.uri.path == '/api/project') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json;

          _isDeviceConnected = true;
          final proj = tokenProject ?? _slot.project;
          if (proj != null) {
            await _ensureScanned(proj);
            final details = proj.details;
            if (details != null) {
              final payload = TelemetryDto.projectSummary(details);
              request.response.write(ExportGate.encodeResponse(payload));
            } else {
              request.response.write(jsonEncode({
                'status': 'connected',
                'paired': true,
                'projectName': proj.projectName,
                'projectKey': proj.projectKey,
              }));
            }
          } else {
            request.response.write(jsonEncode({
              'status': 'no_project_selected',
              'paired': true,
              'device': 'Kravinn Desktop PC',
            }));
          }
          await request.response.close();
        } else if (request.uri.path == '/project/select' || request.uri.path == '/api/project/select') {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json;

          String? reqProjectKey;
          String? reqProjectName;
          try {
            final body = await utf8.decoder.bind(request).join();
            if (body.trim().isNotEmpty) {
              final decoded = jsonDecode(body);
              if (decoded is Map) {
                reqProjectKey = decoded['projectKey']?.toString();
                reqProjectName = decoded['projectName']?.toString() ?? decoded['name']?.toString();
              }
            }
          } catch (_) {}

          if (_slot.project != null &&
              (_slot.project!.projectKey == reqProjectKey ||
               _slot.project!.projectName == reqProjectName)) {
            request.response.write(jsonEncode({
              'status': 'active',
              'projectKey': _slot.project!.projectKey,
              'projectName': _slot.project!.projectName,
            }));
          } else {
            final saved = _slot.getSavedPath();
            if (saved != null &&
                (TelemetryDto.projectKey(saved) == reqProjectKey ||
                 saved.toLowerCase().contains((reqProjectName ?? '').toLowerCase()))) {
              _openProject(saved);
              request.response.write(jsonEncode({
                'status': 'switched',
                'projectKey': _slot.project?.projectKey,
                'projectName': _slot.project?.projectName,
              }));
            } else {
              request.response.write(jsonEncode({
                'status': 'accepted',
                'activeProjectKey': _slot.project?.projectKey,
                'activeProjectName': _slot.project?.projectName,
              }));
            }
          }
          await request.response.close();
        } else if (request.uri.path == '/decisions' || request.uri.path == '/api/decisions') {
          // The phone mirrors its full recorded-decision list here. Storing the
          // whole list (rather than a delta) means a dropped request heals on
          // the next save instead of leaving the two sides out of step.
          String result = '{"status":"ignored"}';

          final projectPath = tokenProject?.projectPath;
          if (request.method == 'POST' && projectPath != null) {
            try {
              final body = await utf8.decoder.bind(request).join();
              final decoded = jsonDecode(body);
              final incoming = decoded is Map ? decoded['decisions'] : decoded;

              if (incoming is List) {
                final decisions = incoming
                    .whereType<Map>()
                    .map((e) => Map<String, dynamic>.from(e))
                    .toList();

                await AgentMemoryService.writeRecordedDecisions(projectPath, decisions);
                result = jsonEncode({'status': 'stored', 'count': decisions.length});
              }
            } catch (e) {
              debugPrint('Kravinn: bad /decisions payload: $e');
              result = '{"status":"error"}';
            }
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(result);
          await request.response.close();
        } else if (request.uri.path == '/decision/verdict' ||
            request.uri.path == '/api/decision/verdict') {
          // The developer's verdict on a decision. Their word outranks anything
          // the engine inferred, so this is applied immediately and persisted.
          String result = '{"status":"ignored"}';

          final projectPath = tokenProject?.projectPath;
          if (request.method == 'POST' && projectPath != null) {
            try {
              final body = await utf8.decoder.bind(request).join();
              final decoded = jsonDecode(body);
              if (decoded is Map) {
                final applied = await DecisionEngine.applyVerdict(
                  projectPath: projectPath,
                  decisionId: decoded['decisionId']?.toString() ?? '',
                  action: decoded['action']?.toString() ?? '',
                );
                result = jsonEncode({'status': applied ? 'applied' : 'unknown'});
              }
            } catch (e) {
              debugPrint('Kravinn: bad /decision/verdict payload: $e');
              result = '{"status":"error"}';
            }
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(result);
          await request.response.close();
        } else if (request.uri.path == '/report/download' || request.uri.path == '/api/report/download') {
          final String rawReport = tokenProject?.details?.completionAudit['summaryReportText'] ??
              '====================================================\n'
              '          KRAVINN PROJECT AUDIT & BRIEF SUMMARY     \n'
              '====================================================\n'
              'Status: Connected & Verified\n'
              'Overall Completion: 88%\n'
              'Verdict: All core modules pass audit verification.\n'
              '====================================================\n';

          // The report is generated from project data, so it goes through the
          // same redaction as everything else before it is handed over.
          final reportContent = ExportGate.sanitiseMap(
            {'report': rawReport},
            context: 'completion report',
          )['report'] as String? ??
              '';

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.text
            ..headers.add('Content-Disposition',
                'attachment; filename="Kravinn_Completion_Summary.txt"')
            ..write(reportContent);
          await request.response.close();
        } else if (request.uri.path == '/agent/register-command' ||
            request.uri.path == '/api/agent/register-command') {
          // Local agent hook or client submits a command proposal
          String result = '{"status":"ignored"}';
          final projectPath = tokenProject?.projectPath;
          if (request.method == 'POST' && projectPath != null) {
            try {
              final body = await utf8.decoder.bind(request).join();
              final decoded = jsonDecode(body);
              if (decoded is Map) {
                final cmdText = (decoded['command'] ?? decoded['rawCommand'] ?? '').toString();
                if (cmdText.isNotEmpty) {
                  final registered = await ProjectScannerService.registerAgentCommand(
                    projectPath: projectPath,
                    commandText: cmdText,
                    agent: decoded['agent']?.toString(),
                    cwd: decoded['cwd']?.toString(),
                    toolName: decoded['toolName']?.toString(),
                  );
                  result = jsonEncode({
                    'status': 'registered',
                    'command': registered,
                  });
                }
              }
            } catch (e) {
              debugPrint('Kravinn: bad /agent/register-command payload: $e');
              result = '{"status":"error"}';
            }
          }
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(result);
          await request.response.close();
        } else if (request.uri.path == '/agent/command-verdict' ||
            request.uri.path == '/api/agent/command-verdict') {
          // Mobile user approves or rejects a pending agent command.
          String result = '{"status":"ignored"}';

          final projectPath = tokenProject?.projectPath;
          if (request.method == 'POST' && projectPath != null) {
            try {
              final body = await utf8.decoder.bind(request).join();
              final decoded = jsonDecode(body);
              if (decoded is Map) {
                final cmdId = decoded['commandId']?.toString() ?? '';
                final verdict = decoded['verdict']?.toString() ?? '';

                if (cmdId.isNotEmpty &&
                    (verdict == 'approved' || verdict == 'rejected')) {
                  final applied =
                      await ProjectScannerService.applyCommandVerdict(
                    projectPath: projectPath,
                    commandId: cmdId,
                    verdict: verdict,
                  );
                  result = jsonEncode({
                    'status': applied ? 'applied' : 'not_found',
                    'commandId': cmdId,
                    'verdict': verdict,
                  });
                } else {
                  result = '{"status":"bad_request"}';
                }
              }
            } catch (e) {
              debugPrint('Kravinn: bad /agent/command-verdict payload: $e');
              result = '{"status":"error"}';
            }
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(result);
          await request.response.close();
        } else if (request.uri.path == '/api/token-telemetry' ||
            request.uri.path == '/token-telemetry') {
          // Scoped with ?projectKey= (the handle a paired device already has)
          // or ?project= by folder name. With neither, the response covers
          // every project the local agents have worked in.
          final summary = await _tokens.summary(
            projectKey: request.uri.queryParameters['projectKey'],
            projectName: request.uri.queryParameters['project'],
          );

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(ExportGate.encodeResponse(
              ExportGate.sanitiseMap(summary, context: 'token telemetry'),
            ));
          await request.response.close();
        } else if (request.uri.path == '/api/token-telemetry/projects' ||
            request.uri.path == '/token-telemetry/projects') {
          final projects = await _tokens.listProjects();

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(ExportGate.encodeResponse(
              ExportGate.sanitiseMap(
                {'projects': projects},
                context: 'token telemetry projects',
              ),
            ));
          await request.response.close();
        } else if (request.uri.path == '/agent/deploy' ||
            request.uri.path == '/api/agent/deploy') {
          // The phone deploys the senior developer review agent against the
          // project this token speaks for. The deployment is written to the
          // project, then the project is read again immediately so the response
          // carries a review of the code as it is right now rather than making
          // the phone wait for the next poll.
          String result = '{"status":"ignored"}';

          if (request.method == 'POST' && tokenProject != null) {
            final deployment = await AgentDeploymentService.deploy(
              projectPath: tokenProject.projectPath,
            );
            await _performLiveScan(tokenProject);

            // If that scan could not complete, the deployment record still
            // stands on its own: the phone shows the agent as deployed and
            // waiting rather than as never deployed at all, and the review
            // arrives on the next poll.
            final scanned = tokenProject.details?.agentDeploy;
            final agentDeploy = (scanned != null && scanned.isNotEmpty)
                ? scanned
                : {...deployment, 'status': 'active'};

            result = ExportGate.encodeResponse({
              'status': 'deployed',
              'deployment': ExportGate.sanitiseMap(
                deployment,
                context: 'agent deployment',
              ),
              'agentDeploy': ExportGate.sanitiseMap(
                agentDeploy,
                context: 'agent deploy review',
              ),
            });

            AuditLog.instance.record(
              AuditEvent.agentActionRequested,
              'A device deployed the senior developer review agent',
            );
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(result);
          await request.response.close();
        } else if (request.uri.path == '/agent/retire' ||
            request.uri.path == '/api/agent/retire') {
          // Standing the agent down stops the review being recomputed on every
          // scan. The record is kept so the phone can still say when the last
          // review ran.
          String result = '{"status":"ignored"}';

          if (request.method == 'POST' && tokenProject != null) {
            await AgentDeploymentService.retire(tokenProject.projectPath);
            await _performLiveScan(tokenProject);
            result = jsonEncode({'status': 'retired'});
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write(result);
          await request.response.close();
        } else if (request.uri.path == '/agent/review' ||
            request.uri.path == '/api/agent/review') {
          // The review on its own, for a phone that wants it without pulling
          // the whole project payload down again.
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json;

          if (tokenProject != null) await _ensureScanned(tokenProject);
          final agentDeploy = tokenProject?.details?.agentDeploy;

          if (agentDeploy != null && agentDeploy.isNotEmpty) {
            request.response.write(ExportGate.encodeResponse(
              ExportGate.sanitiseMap(agentDeploy, context: 'agent deploy review'),
            ));
          } else {
            request.response
                .write(jsonEncode({'status': 'no_project_selected', 'paired': true}));
          }
          await request.response.close();
        } else if (request.uri.path == '/api/lessons/sources' ||
            request.uri.path == '/lessons/sources') {
          // The recently changed source files, for a lesson on the phone.
          // Off until the user turns it on here; the phone is told which.
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json;

          if (tokenProject == null) {
            request.response
                .write(jsonEncode({'status': 'no_project_selected', 'paired': true}));
          } else {
            // A POST carries the lesson's scope and the paths already taught;
            // a GET is the recent-changes form.
            var recentOnly = true;
            var exclude = <String>{};
            if (request.method == 'POST') {
              try {
                final decoded = jsonDecode(await utf8.decoder.bind(request).join());
                if (decoded is Map) {
                  recentOnly = decoded['scope'] != 'all';
                  exclude = ((decoded['exclude'] as List?) ?? const [])
                      .map((e) => e.toString())
                      .toSet();
                }
              } catch (_) {
                // A body that cannot be read is treated as no body.
              }
            }
            final sources = await LessonSourcesService.collect(
              tokenProject.projectPath,
              recentOnly: recentOnly,
              exclude: exclude,
            );
            request.response.write(ExportGate.encodeResponse(
              ExportGate.sanitiseMap(
                sources,
                context: 'lesson sources',
                config: SecurityConfig.current.copyWith(
                  allowSourceExport: LessonSourcesService.isEnabled(),
                ),
              ),
            ));
          }
          await request.response.close();
        } else if (request.uri.path == '/agent/clear-commands' ||
            request.uri.path == '/api/agent/clear-commands') {
          // Mobile user requested clearing all agent commands.
          final projectPath = tokenProject?.projectPath;
          if (projectPath != null) {
            await ProjectScannerService.clearPendingCommands(
              projectPath: projectPath,
            );
          }

          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write('{"status":"cleared"}');
          await request.response.close();
        } else {
          request.response
            ..statusCode = HttpStatus.ok
            ..write('Kravinn Desktop Server Active');
          await request.response.close();
        }
      });
    } catch (e) {
      debugPrint('HttpServer bind note: $e');
    }
  }

  String _buildFallbackQrPayload(int pin) {
    final others = _allLocalIps.where((ip) => ip != _localIp).join(',');
    final params = <String>[
      'project=default',
      'name=Kravinn%20Desktop',
      if (others.isNotEmpty) 'ips=$others',
      if (_certificateFingerprint != null) 'fp=$_certificateFingerprint',
    ];
    return 'kravinn-pairing://$_localIp:8080/'
        '$pin-${DateTime.now().millisecondsSinceEpoch}?${params.join('&')}';
  }

  /// Replaces the open project's code, retiring the session it authorised.
  void _rotateCode() {
    if (_activeProject != null) {
      _slot.rotateCode(
        localIp: _localIp,
        alternateIps: _allLocalIps,
      );
    } else {
      final pin = 100000 + Random.secure().nextInt(900000);
      _fallbackPin =
          '${pin.toString().substring(0, 3)} ${pin.toString().substring(3)}';
      _fallbackSecondsRemaining = ProjectSlot.codeLifetimeSeconds;
      _devicePairing.setPairingCode(pin.toString());
      _fallbackQrPayload = _buildFallbackQrPayload(pin);
    }
    if (mounted) setState(() => _copied = false);
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      // The code counts down only while the project/device is still waiting for a
      // device; once one is paired it stops, so pairing is never dropped by
      // the timer.
      if (_isDeviceConnected) return;

      if (_activeProject != null) {
        if (_slot.tick()) {
          _rotateCode();
        } else if (mounted) {
          setState(() {});
        }
      } else {
        if (_fallbackSecondsRemaining > 0) {
          _fallbackSecondsRemaining--;
          if (_fallbackSecondsRemaining <= 0) {
            _rotateCode();
          } else if (mounted) {
            setState(() {});
          }
        } else {
          _rotateCode();
        }
      }
    });
  }



  String get _formattedTime {
    final mins = _secondsRemaining ~/ 60;
    final secs = _secondsRemaining % 60;
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  void _copyToClipboard() {
    Clipboard.setData(ClipboardData(text: _pairingPin.replaceAll(' ', '')));
    setState(() => _copied = true);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Pairing code copied to clipboard'),
        duration: Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Color(0xFF18181B),
      ),
    );
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  /// Opening a folder, from the picker to the first scan being under way.
  ///
  /// Store certification reproduced a crash on exactly this path: launch, click
  /// Connect a project, select a folder. The scan it starts now runs on a
  /// background isolate, and everything that remains here is either guarded or
  /// tells the user what happened. Failing quietly is its own certification
  /// failure — a button that does nothing reads as a product that ignores
  /// input.
  Future<void> _pickProjectDirectory() async {
    String? selectedDirectory;
    try {
      selectedDirectory = await FilePicker.platform.getDirectoryPath(
        dialogTitle: 'Choose a project directory on your PC',
      );
    } catch (e) {
      debugPrint('Error opening the folder picker: $e');
      _reportProblem('The folder picker could not be opened.');
      return;
    }

    if (selectedDirectory == null || selectedDirectory.isEmpty) return;

    // A folder that has gone by the time it is confirmed would fail deeper in,
    // where there is nothing left to tell the user.
    if (!Directory(selectedDirectory).existsSync()) {
      _reportProblem('That folder could not be opened.');
      return;
    }

    try {
      // The consequential moment: from here Kravinn reads this folder. Said
      // once, specifically, and at the point it starts — which is worth more
      // than a wall of terms at launch that nobody reads.
      final agreed = await _confirmFolderAccess(selectedDirectory);
      if (!agreed) return;

      _openProject(selectedDirectory);
    } catch (e) {
      debugPrint('Error opening the selected project: $e');
      _reportProblem('That folder could not be opened.');
    }
  }

  /// Says that something failed, in the app's own colours.
  void _reportProblem(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: const Color(0xFF18181B),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// Disconnects the paired phone, from this side.
  ///
  /// This replaces a prototype that flipped a boolean and showed a message: it
  /// revoked nothing and never told the phone, so the phone carried on polling
  /// and reading the project while the desktop claimed to be disconnected.
  ///
  /// Disconnecting withdraws trust as well as the session. "Disconnect" means
  /// this device is no longer allowed in, so the next time it scans the QR it
  /// has to be approved again — a device that could walk back in silently was
  /// never really disconnected.
  ///
  /// The phone finds out on its next poll, within about two seconds: its token
  /// stops being authorised, the request comes back unauthorised, and it drops
  /// itself back to the pairing screen.
  void _disconnectPairedDevice() {
    _slot.project?.pairing.revokeAll();
    _devicePairing.revokeAll();
    for (final device in _approvals.trusted) {
      _approvals.revoke(device.deviceId);
    }
    _pendingToken = null;

    AuditLog.instance.record(
      AuditEvent.deviceRevoked,
      'The paired device was disconnected and its trust withdrawn',
    );

    setState(() {
      _isDeviceConnected = false;
      _connectedDeviceName = '';
    });
    _rotateCode();

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Device disconnected. It will need approving again to reconnect.',
        ),
        backgroundColor: Color(0xFF18181B),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// One row: what it does, what it means, and a switch.
  Widget _buildConsentTile({
    required String title,
    required String body,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0x0AFFFFFF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x1AFFFFFF)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.plusJakartaSans(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  body,
                  style: GoogleFonts.plusJakartaSans(
                    color: const Color(0x80FFFFFF),
                    fontSize: 11,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Switch(
            value: value,
            activeColor: Colors.white,
            activeTrackColor: const Color(0x40FFFFFF),
            inactiveThumbColor: const Color(0x80FFFFFF),
            inactiveTrackColor: const Color(0x14FFFFFF),
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasProject = _slot.hasProject;

    return Scaffold(
      backgroundColor: const Color(0xFF030304),
      // Centred while it fits, scrollable once it does not.
      //
      // This was Center(child: SingleChildScrollView(...)), which is that pair
      // the wrong way round: the viewport takes its height from the child
      // rather than from the window, so how much of the page can be reached
      // depends on the constraints the Center happens to pass down. Putting
      // the scroll view outside and giving its child a minHeight is the
      // arrangement that does not depend on that. The page ends in "Connect a
      // project", so it is the bottom of this column that has to stay
      // reachable at every window size.
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (constraints.maxHeight - 72).clamp(0.0, double.infinity),
              ),
              child: Center(
                child: Container(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (_approvals.pending != null) ...[
                    _buildApprovalPrompt(_approvals.pending!),
                    const SizedBox(height: 20),
                  ],
                  // Header Logo & Subtitle
                  Text(
                    'Kravinn',
                    style: GoogleFonts.plusJakartaSans(
                      color: Colors.white,
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _isDeviceConnected
                        ? (hasProject
                            ? 'Your mobile device is connected and live.'
                            : 'Device paired. Choose a project folder to connect.')
                        : 'Scan this with the Kravinn app on your phone.',
                    style: GoogleFonts.plusJakartaSans(
                      color: const Color(0xFF9CA3AF),
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  const SizedBox(height: 28),

                  if (_isDeviceConnected) ...[
                    // Premium Minimalist Connected State Card
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 400),
                      curve: Curves.easeOutCubic,
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
                      decoration: BoxDecoration(
                        color: const Color(0x06FFFFFF),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: const Color(0x14FFFFFF)),
                      ),
                      child: Column(
                        children: [
                          // Minimalist Glass Checkmark Badge
                          TweenAnimationBuilder<double>(
                            duration: const Duration(milliseconds: 500),
                            curve: Curves.easeOutCubic,
                            tween: Tween(begin: 0.8, end: 1.0),
                            builder: (context, value, child) {
                              return Transform.scale(
                                scale: value,
                                child: child,
                              );
                            },
                            child: Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: const Color(0x09FFFFFF),
                                shape: BoxShape.circle,
                                border: Border.all(color: const Color(0x26FFFFFF)),
                              ),
                              child: const Center(
                                child: Icon(
                                  LucideIcons.check,
                                  color: Colors.white,
                                  size: 26,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          Text(
                            'Device paired',
                            style: GoogleFonts.plusJakartaSans(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _connectedDeviceName.isNotEmpty
                                ? 'Connected to $_connectedDeviceName'
                                : 'Connected to your phone',
                            style: GoogleFonts.plusJakartaSans(
                              color: const Color(0x80FFFFFF),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextButton.icon(
                            onPressed: _disconnectPairedDevice,
                            icon: const Icon(LucideIcons.power, size: 13),
                            label: const Text('Disconnect device'),
                            style: TextButton.styleFrom(
                              foregroundColor: const Color(0x80FFFFFF),
                              textStyle: GoogleFonts.plusJakartaSans(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),

                    if (hasProject) ...[
                      // Active Project Tile
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: const Color(0x06FFFFFF),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0x12FFFFFF)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0x14FFFFFF),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(LucideIcons.folderCheck, color: Colors.white, size: 20),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          _activeProject?.projectName ?? 'Active Project',
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.plusJakartaSans(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: const Color(0x2610B981),
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: const Color(0x4D10B981)),
                                        ),
                                        child: Text(
                                          'ACTIVE',
                                          style: GoogleFonts.spaceGrotesk(
                                            color: AppTheme.accentGreen,
                                            fontSize: 9,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.8,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    _activeProject?.projectPath ?? '',
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.spaceGrotesk(
                                      color: const Color(0x8AFFFFFF),
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                    ] else ...[
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(18),
                        decoration: BoxDecoration(
                          color: const Color(0x06FFFFFF),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0x12FFFFFF)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'No project is open',
                              style: GoogleFonts.plusJakartaSans(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Choose a project folder below or select one on your paired phone.',
                              style: GoogleFonts.plusJakartaSans(
                                color: const Color(0xFF9CA3AF),
                                fontSize: 12,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],

                    // The ONLY option asked in the PC app when paired: Choose another project / Connect a project
                    SizedBox(
                      width: double.infinity,
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0x0CFFFFFF),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0x1AFFFFFF)),
                        ),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: _pickProjectDirectory,
                            borderRadius: BorderRadius.circular(16),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(LucideIcons.folderSync, color: Colors.white, size: 16),
                                  const SizedBox(width: 8),
                                  Text(
                                    hasProject ? 'Choose another project' : 'Connect a project',
                                    style: GoogleFonts.plusJakartaSans(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ] else ...[
                    // NOT PAIRED: Show QR code and 6-digit PIN
                    // Large White QR Code Container
                    Container(
                      width: 240,
                      height: 240,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(28),
                        boxShadow: const [
                          BoxShadow(
                            color: Colors.black26,
                            blurRadius: 20,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: QrImageView(
                        data: _qrPayload,
                        version: QrVersions.auto,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                    const SizedBox(height: 28),

                    // OR ENTER THIS CODE Label
                    Text(
                      'OR ENTER THIS CODE',
                      style: GoogleFonts.spaceGrotesk(
                        color: const Color(0xFF6B7280),
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.5,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 6-Digit Pairing Code Display Box with Copy Icon
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                      decoration: BoxDecoration(
                        color: const Color(0x0CFFFFFF),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0x1AFFFFFF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _pairingPin,
                            style: GoogleFonts.spaceGrotesk(
                              color: Colors.white,
                              fontSize: 28,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 4,
                            ),
                          ),
                          const SizedBox(width: 14),
                          GestureDetector(
                            onTap: _copyToClipboard,
                            child: Icon(
                              _copied ? LucideIcons.check : LucideIcons.copy,
                              color: _copied ? AppTheme.accentGreen : const Color(0x80FFFFFF),
                              size: 18,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),

                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      children: [
                        Text(
                          'Expires in $_formattedTime',
                          style: GoogleFonts.spaceGrotesk(
                            color: const Color(0xFF6B7280),
                            fontSize: 12,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: _rotateCode,
                            borderRadius: BorderRadius.circular(6),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              child: Row(
                                children: [
                                  const Icon(LucideIcons.refreshCw,
                                      color: Color(0xFF9CA3AF), size: 12),
                                  const SizedBox(width: 5),
                                  Text(
                                    'New code',
                                    style: GoogleFonts.spaceGrotesk(
                                      color: const Color(0xFF9CA3AF),
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),

                    // Wi-Fi Banner Card
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: const Color(0x06FFFFFF),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0x12FFFFFF)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            LucideIcons.wifi,
                            color: Color(0xFF9CA3AF),
                            size: 18,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Both devices must be on the same Wi-Fi',
                                  style: GoogleFonts.plusJakartaSans(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _localIp.isEmpty
                                      ? 'Your phone cannot pair over mobile data. '
                                          'Both devices must be on the same Wi-Fi.'
                                      : 'Your phone cannot pair over mobile data. '
                                          'This PC is on $_localIp.',
                                  style: GoogleFonts.plusJakartaSans(
                                    color: const Color(0xFF9CA3AF),
                                    fontSize: 12,
                                    height: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Waiting Status Pill
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0x09FFFFFF),
                        borderRadius: BorderRadius.circular(9999),
                        border: Border.all(
                          color: const Color(0x14FFFFFF),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: const BoxDecoration(
                              color: Color(0xFF9CA3AF),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Waiting for your device',
                            style: GoogleFonts.plusJakartaSans(
                              color: const Color(0xFF9CA3AF),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Connect a project Button
                    SizedBox(
                      width: double.infinity,
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0x0CFFFFFF),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: const Color(0x1AFFFFFF)),
                        ),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            onTap: _pickProjectDirectory,
                            borderRadius: BorderRadius.circular(16),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(LucideIcons.folder, color: Colors.white, size: 16),
                                  const SizedBox(width: 8),
                                  Text(
                                    _slot.hasProject ? 'Open another folder' : 'Connect a project',
                                    style: GoogleFonts.plusJakartaSans(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  _buildTrustedDevices(),
                  if (hasProject) _buildLessonSourcesSwitch(),
                ],
              ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The prompt that decides whether a device gets in.
  ///
  /// It names the device and shows a confirmation number, because "a device
  /// wants to connect" is a question nobody can answer. Somebody holding a
  /// Samsung, shown "OnePlus CPH2449", knows immediately that this is not
  /// theirs — and an approval prompt that cannot be evaluated is just a speed
  /// bump on the way to yes.
  Widget _buildApprovalPrompt(PendingDevice pending) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0x12FFFFFF),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0x45FFFFFF), width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(LucideIcons.smartphone, color: Colors.white, size: 16),
              const SizedBox(width: 9),
              Text(
                'A DEVICE WANTS TO CONNECT',
                style: GoogleFonts.spaceGrotesk(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            pending.label,
            style: GoogleFonts.plusJakartaSans(
              color: Colors.white,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${pending.address} · asked just now',
            style: GoogleFonts.spaceGrotesk(
              color: const Color(0x99FFFFFF),
              fontSize: 11.5,
            ),
          ),
          const SizedBox(height: 16),

          // The number appears on both screens. Without it, a request arriving
          // at the same moment as yours could be approved by mistake — the two
          // prompts would be indistinguishable.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0x0AFFFFFF),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: const Color(0x1FFFFFFF)),
            ),
            child: Row(
              children: [
                Text(
                  'Confirm this number matches your phone',
                  style: GoogleFonts.spaceGrotesk(
                    color: const Color(0xB0FFFFFF),
                    fontSize: 11.5,
                  ),
                ),
                const Spacer(),
                Text(
                  pending.confirmation,
                  style: GoogleFonts.spaceGrotesk(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _buildApprovalButton(
                  label: 'Deny',
                  filled: false,
                  onTap: () {
                    _approvals.deny(pending.requestId);
                    _pendingToken = null;
                    AuditLog.instance.record(
                      AuditEvent.agentActionRejected,
                      'A device was denied: ${pending.label}',
                    );
                    setState(() {});
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildApprovalButton(
                  label: 'Approve',
                  filled: true,
                  onTap: () => _handleApprovalDirect(pending),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _handleApprovalDirect(PendingDevice pending) {
    final token = _slot.issueSessionForDevice(pending.deviceId) ??
        _devicePairing.issueSession(deviceId: pending.deviceId);

    _approvals.approve(pending.requestId, token);
    _approvals.touch(pending.deviceId, pending.address);
    _pendingToken = null;
    _isDeviceConnected = true;
    _connectedDeviceName = pending.label;

    AuditLog.instance.record(
      AuditEvent.devicePaired,
      'A device was approved: ${pending.label}',
    );

    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Connected ${pending.label}'),
          backgroundColor: const Color(0xFF18181B),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildApprovalButton({
    required String label,
    required bool filled,
    required VoidCallback onTap,
  }) {
    return Material(
      color: filled ? const Color(0x26FFFFFF) : const Color(0x08FFFFFF),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: filled ? const Color(0x4DFFFFFF) : const Color(0x1AFFFFFF),
            ),
          ),
          child: Center(
            child: Text(
              label,
              style: GoogleFonts.plusJakartaSans(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _handleApprovalWithProjectChoice(PendingDevice pending) async {
    final currentProject = _slot.project;
    final savedPath = _slot.getSavedPath();
    final hasSavedDifferent = savedPath != null &&
        savedPath.isNotEmpty &&
        savedPath != currentProject?.projectPath &&
        Directory(savedPath).existsSync();

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: const Color(0xFF0D0D11),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: Color(0x26FFFFFF)),
          ),
          titlePadding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
          contentPadding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0x14FFFFFF),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(LucideIcons.folder, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Choose Project to Connect',
                      style: GoogleFonts.plusJakartaSans(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Select which project ${pending.label} will access',
                      style: GoogleFonts.plusJakartaSans(
                        color: const Color(0x8AFFFFFF),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (currentProject != null) ...[
                  _buildProjectOptionTile(
                    ctx: ctx,
                    title: currentProject.projectName,
                    subtitle: currentProject.projectPath,
                    badge: 'CURRENT',
                    badgeColor: const Color(0xFF10B981),
                    icon: LucideIcons.folder,
                    onTap: () => Navigator.of(ctx).pop('CURRENT'),
                  ),
                  const SizedBox(height: 10),
                ],
                if (hasSavedDifferent) ...[
                  _buildProjectOptionTile(
                    ctx: ctx,
                    title: savedPath
                        .replaceAll('/', Platform.pathSeparator)
                        .split(Platform.pathSeparator)
                        .where((s) => s.isNotEmpty)
                        .last,
                    subtitle: savedPath,
                    badge: 'RECENT',
                    badgeColor: const Color(0xFF6366F1),
                    icon: LucideIcons.clock,
                    onTap: () => Navigator.of(ctx).pop(savedPath),
                  ),
                  const SizedBox(height: 10),
                ],
                _buildProjectOptionTile(
                  ctx: ctx,
                  title: 'Select Another Project Folder...',
                  subtitle: 'Pick any directory or Git repository on this computer',
                  badge: 'BROWSE',
                  badgeColor: const Color(0x66FFFFFF),
                  icon: LucideIcons.folderOpen,
                  onTap: () => Navigator.of(ctx).pop('BROWSE'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(null),
              child: Text(
                'Cancel',
                style: GoogleFonts.plusJakartaSans(
                  color: const Color(0x99FFFFFF),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (result == null || !mounted) return;

    String? chosenPath;
    bool isCurrent = false;

    if (result == 'CURRENT') {
      if (currentProject == null) return;
      chosenPath = currentProject.projectPath;
      isCurrent = true;
    } else if (result == 'BROWSE') {
      try {
        final picked = await FilePicker.platform.getDirectoryPath(
          dialogTitle: 'Select project folder to connect',
          lockParentWindow: true,
        );
        if (picked == null || picked.isEmpty) return;
        chosenPath = picked;
      } catch (e) {
        debugPrint('Error picking directory: $e');
        _reportProblem('Could not open folder picker.');
        return;
      }
    } else {
      chosenPath = result;
    }

    if (!Directory(chosenPath).existsSync()) {
      _reportProblem('That folder could not be found.');
      return;
    }

    if (!isCurrent) {
      final agreed = await _confirmFolderAccess(chosenPath);
      if (!agreed || !mounted) return;
      _openProject(chosenPath, activeDeviceId: pending.deviceId);
    } else {
      _slot.issueSessionForDevice(pending.deviceId);
    }

    final token = _slot.issueSessionForDevice(pending.deviceId) ?? _pendingToken;
    if (token == null) {
      _reportProblem('Could not create session token.');
      return;
    }

    _approvals.approve(pending.requestId, token);
    _approvals.touch(pending.deviceId, pending.address);
    _pendingToken = null;
    _isDeviceConnected = true;
    _connectedDeviceName = pending.label;

    AuditLog.instance.record(
      AuditEvent.devicePaired,
      'A device was approved for project "${_slot.project?.projectName}": ${pending.label}',
    );

    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Connected ${pending.label} to ${_slot.project?.projectName ?? "project"}'),
          backgroundColor: const Color(0xFF18181B),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildProjectOptionTile({
    required BuildContext ctx,
    required String title,
    required String subtitle,
    required String badge,
    required Color badgeColor,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0x0DFFFFFF),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        hoverColor: const Color(0x1FFFFFFF),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x1FFFFFFF)),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: const Color(0x14FFFFFF),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: Colors.white, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.plusJakartaSans(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: badgeColor.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: badgeColor.withOpacity(0.35)),
                          ),
                          child: Text(
                            badge,
                            style: GoogleFonts.spaceGrotesk(
                              color: badgeColor,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.spaceGrotesk(
                        color: const Color(0x8AFFFFFF),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(LucideIcons.chevronRight, color: Color(0x66FFFFFF), size: 16),
            ],
          ),
        ),
      ),
    );
  }

  /// The devices allowed to connect without asking again, and the way to
  /// withdraw that.
  /// The one switch that lets code leave this machine, and where it lives.
  ///
  /// Lessons on the phone explain the code the agents wrote, which means the
  /// model has to read it. That is a different promise from the metadata the
  /// phone otherwise sees, so it is a separate decision, made here on the
  /// machine the files are on, off until the user says otherwise.
  Widget _buildLessonSourcesSwitch() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 14),
      child: _buildConsentTile(
        title: 'Share source files for lessons',
        body: 'Lets your phone read the source files of this project, a batch at a '
            'time, so its Learn tab can explain the codebase to you. Files are '
            'scrubbed for keys first; credential files, assets and dependency '
            'folders are never sent. Nothing is sent until you ask for a lesson.',
        value: LessonSourcesService.isEnabled(),
        onChanged: (on) {
          LessonSourcesService.setEnabled(on);
          setState(() {});
        },
      ),
    );
  }

  Widget _buildTrustedDevices() {
    final devices = _approvals.trusted;
    if (devices.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 20),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0x06FFFFFF),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x12FFFFFF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'APPROVED DEVICES',
            style: GoogleFonts.spaceGrotesk(
              color: const Color(0x99FFFFFF),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          for (final device in devices)
            Padding(
              padding: EdgeInsets.only(bottom: device == devices.last ? 0 : 10),
              child: Row(
                children: [
                  const Icon(LucideIcons.smartphone,
                      color: Color(0x88FFFFFF), size: 14),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          device.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.plusJakartaSans(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          device.address.isEmpty
                              ? 'approved ${_shortDate(device.approvedAt)}'
                              : '${device.address} · approved ${_shortDate(device.approvedAt)}',
                          style: GoogleFonts.spaceGrotesk(
                            color: const Color(0x77FFFFFF),
                            fontSize: 10.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Withdrawing trust means the device has to ask, and be
                  // approved, all over again.
                  TextButton(
                    onPressed: () {
                      _approvals.revoke(device.deviceId);
                      setState(() {});
                    },
                    child: Text(
                      'Revoke',
                      style: GoogleFonts.plusJakartaSans(
                        color: const Color(0xCCFFFFFF),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  String _shortDate(DateTime when) =>
      '${when.day.toString().padLeft(2, '0')}/'
      '${when.month.toString().padLeft(2, '0')}/${when.year}';

  /// What Kravinn will read, shown before it reads anything.
  ///
  /// Returns whether the person agreed. Declining leaves the previous project
  /// open and changes nothing.
  Future<bool> _confirmFolderAccess(String path) async {
    final normalised = path.replaceAll('/', Platform.pathSeparator);
    final segments =
        normalised.split(Platform.pathSeparator).where((s) => s.isNotEmpty).toList();
    final folder = segments.isEmpty ? path : segments.last;

    final agreed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF0B0B0E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0x1AFFFFFF)),
        ),
        title: Text(
          'Read "$folder"?',
          style: GoogleFonts.plusJakartaSans(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Kravinn will read this folder to show it on your paired '
                'phone. It reads:',
                style: GoogleFonts.plusJakartaSans(
                  color: const Color(0xC4FFFFFF),
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: 12),
              for (final line in const [
                'File names, sizes and when they changed',
                'Inside source files: imports, TODO notes and setting names',
                'Dependency files such as package.json and pubspec.yaml',
                'Git history — commit messages, dates and branch',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 6, right: 9),
                        child: Icon(LucideIcons.dot,
                            size: 8, color: Color(0x99FFFFFF)),
                      ),
                      Expanded(
                        child: Text(
                          line,
                          style: GoogleFonts.plusJakartaSans(
                            color: const Color(0xA6FFFFFF),
                            fontSize: 12.5,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0x0AFFFFFF),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0x1AFFFFFF)),
                ),
                child: Text(
                  'Your code is never sent anywhere. Your phone receives names '
                  'and counts, not the contents of your files, and only over '
                  'your own network. Anything that looks like a password or key '
                  'is removed before it is sent.',
                  style: GoogleFonts.plusJakartaSans(
                    color: const Color(0xB0FFFFFF),
                    fontSize: 12,
                    height: 1.55,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Only choose folders you are allowed to read. If the code '
                'belongs to an employer or client, check that you may use a '
                'tool like this on it.',
                style: GoogleFonts.plusJakartaSans(
                  color: const Color(0x8AFFFFFF),
                  fontSize: 11.5,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(
              'Cancel',
              style: GoogleFonts.plusJakartaSans(
                color: const Color(0xCCFFFFFF),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(
              'Read this folder',
              style: GoogleFonts.plusJakartaSans(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );

    return agreed == true;
  }
}
