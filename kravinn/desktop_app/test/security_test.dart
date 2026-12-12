import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/security/audit_log.dart';
import 'package:desktop_app/security/export_gate.dart';
import 'package:desktop_app/security/project_sandbox.dart';
import 'package:desktop_app/security/rate_limiter.dart';
import 'package:desktop_app/security/security_config.dart';
import 'package:desktop_app/services/decision_models.dart' show SecretRedactor;
import 'package:desktop_app/services/pairing_service.dart';

void main() {
  setUp(() {
    SecurityConfig.apply(const SecurityConfig());
    AuditLog.instance.clear();
  });

  // ---------------------------------------------------------------- pairing --

  group('authentication', () {
    test('no token means no access', () {
      final p = PairingService()..setPairingCode('482913');
      expect(p.isAuthorised(null), isFalse);
      expect(p.isAuthorised(''), isFalse);
      expect(p.isAuthorised('guessed'), isFalse);
    });

    test('a wrong code never issues a session', () {
      final p = PairingService()..setPairingCode('482913');
      expect(p.authenticate('000000'), isNull);
      expect(p.hasActiveSession, isFalse);
    });

    test('brute force is locked out', () {
      final p = PairingService()..setPairingCode('482913');
      for (var i = 0; i < PairingService.maxAttempts; i++) {
        p.authenticate('111111');
      }
      expect(p.isLockedOut, isTrue);
      expect(p.authenticate('482913'), isNull,
          reason: 'lockout was bypassed by the correct code');
    });

    test('a revoked device cannot come back', () {
      final p = PairingService()..setPairingCode('482913');
      final token = p.authenticate('482913')!;
      p.revoke(token);
      expect(p.isAuthorised(token), isFalse);
    });

    test('rotating the code retires old sessions', () {
      final p = PairingService()..setPairingCode('482913');
      final token = p.authenticate('482913')!;
      p.setPairingCode('777111');
      expect(p.isAuthorised(token), isFalse);
    });

    test('a replayed token from another session is not accepted', () {
      final a = PairingService()..setPairingCode('482913');
      final b = PairingService()..setPairingCode('482913');
      final token = a.authenticate('482913')!;
      expect(b.isAuthorised(token), isFalse,
          reason: 'a token minted elsewhere was accepted');
    });
  });

  // ------------------------------------------------------------ rate limits --

  group('rate limiting', () {
    test('a flood is cut off', () {
      final limiter = RateLimiter(maxRequests: 5, window: const Duration(minutes: 1));
      for (var i = 0; i < 5; i++) {
        expect(limiter.allow('10.0.0.5'), isTrue);
      }
      expect(limiter.allow('10.0.0.5'), isFalse);
    });

    test('one noisy caller does not block another', () {
      final limiter = RateLimiter(maxRequests: 2);
      limiter.allow('10.0.0.5');
      limiter.allow('10.0.0.5');
      expect(limiter.allow('10.0.0.5'), isFalse);
      expect(limiter.allow('10.0.0.6'), isTrue);
    });
  });

  // ---------------------------------------------------------------- sandbox --

  group('filesystem sandbox', () {
    late Directory root;
    late Directory outside;
    late ProjectSandbox sandbox;

    setUp(() {
      root = Directory.systemTemp.createTempSync('kravinn_root_');
      outside = Directory.systemTemp.createTempSync('kravinn_outside_');
      File('${root.path}${Platform.pathSeparator}main.dart')
          .writeAsStringSync('void main() {}');
      File('${outside.path}${Platform.pathSeparator}id_rsa')
          .writeAsStringSync('PRIVATE KEY');
      sandbox = ProjectSandbox.forProject(root.path);
    });

    tearDown(() {
      root.deleteSync(recursive: true);
      outside.deleteSync(recursive: true);
    });

    test('files inside the project are allowed', () {
      expect(sandbox.allows('${root.path}${Platform.pathSeparator}main.dart'),
          isTrue);
    });

    test('traversal out of the project is refused', () {
      final escape =
          '${root.path}${Platform.pathSeparator}..${Platform.pathSeparator}'
          '${outside.path.split(Platform.pathSeparator).last}'
          '${Platform.pathSeparator}id_rsa';
      expect(sandbox.allows(escape), isFalse,
          reason: '../ escaped the project boundary');
    });

    test('an absolute path elsewhere is refused', () {
      expect(
        sandbox.allows('${outside.path}${Platform.pathSeparator}id_rsa'),
        isFalse,
      );
    });

    test('UNC and device paths are refused', () {
      expect(sandbox.allows(r'\\server\share\secrets.txt'), isFalse);
      expect(sandbox.allows(r'\\?\C:\Windows\System32\config\SAM'), isFalse);
    });

    test('a sibling folder with the same prefix is refused', () {
      final sibling = Directory('${root.path}-secrets')..createSync();
      addTearDown(() => sibling.deleteSync(recursive: true));
      final file = File('${sibling.path}${Platform.pathSeparator}k.txt')
        ..writeAsStringSync('x');
      expect(sandbox.allows(file.path), isFalse,
          reason: 'prefix match let a sibling directory through');
    });

    test('credential folders inside the project are refused', () {
      final ssh = Directory('${root.path}${Platform.pathSeparator}.ssh')
        ..createSync();
      final key = File('${ssh.path}${Platform.pathSeparator}id_rsa')
        ..writeAsStringSync('PRIVATE KEY');
      expect(sandbox.allows(key.path), isFalse);
    });

    test('a symlink pointing out of the project is refused', () {
      final link = Link('${root.path}${Platform.pathSeparator}escape');
      try {
        link.createSync(outside.path);
      } on FileSystemException {
        return; // needs privilege on Windows; the absolute-path test covers it
      }
      expect(
        sandbox.allows('${link.path}${Platform.pathSeparator}id_rsa'),
        isFalse,
        reason: 'a symlink escaped the project boundary',
      );
    });

    test('a missing path is refused rather than assumed safe', () {
      expect(sandbox.allows('${root.path}${Platform.pathSeparator}nope.txt'),
          isFalse);
      expect(sandbox.allows(''), isFalse);
    });
  });

  // ------------------------------------------------------------- export gate --

  group('export gate', () {
    test('secrets never leave, whatever the settings', () {
      SecurityConfig.apply(const SecurityConfig(
        allowSourceExport: true,
        allowAuthorExport: true,
        allowMemoryExport: true,
      ));

      final out = ExportGate.sanitiseMap({
        'pubspec_raw': 'name: app\napi_key: sk_live_AAAAAAAAAAAA',
        'token': 'ghp_AAAAAAAAAAAAAAAAAAAAAAAA',
        'projectName': 'shop',
      });

      expect(out.containsKey('pubspec_raw'), isFalse);
      expect(out.containsKey('token'), isFalse);
      expect(out['projectName'], 'shop');
    });

    test('source content is blocked by default', () {
      final out = ExportGate.sanitiseMap({
        'content': 'const password = "abc";',
        'fileName': 'auth.ts',
      });
      expect(out.containsKey('content'), isFalse);
      expect(out['fileName'], 'auth.ts');
    });

    test('author names are pseudonymised, consistently', () {
      final a = ExportGate.sanitiseMap({'author': 'Asha Rao'});
      final b = ExportGate.sanitiseMap({'author': 'Asha Rao'});
      expect(a.containsKey('author'), isFalse,
          reason: 'author export is off by default');

      expect(ExportGate.pseudonym('Asha Rao'), ExportGate.pseudonym('Asha Rao'));
      expect(ExportGate.pseudonym('Asha Rao').contains('Asha'), isFalse);
      expect(b, a);
    });

    test('credential-shaped values are caught even under a harmless name', () {
      final out = ExportGate.sanitiseMap({
        'note': 'deploy key AKIAIOSFODNN7EXAMPLE rotated',
      });
      expect(out['note'].toString().contains('AKIAIOSFODNN7EXAMPLE'), isFalse);
    });

    test('nested structures are gated too', () {
      final out = ExportGate.sanitiseMap({
        'commits': [
          {'hash': 'abc123', 'token': 'ghp_BBBBBBBBBBBBBBBBBBBBBB'},
        ],
      });
      final commit = (out['commits'] as List).first as Map;
      expect(commit['hash'], 'abc123');
      expect(commit.containsKey('token'), isFalse);
    });

    test('an oversized response is withheld rather than truncated', () {
      SecurityConfig.apply(const SecurityConfig());
      final huge = {'blob': 'x' * (SecurityConfig.current.maxResponseBytes + 10)};
      final encoded = ExportGate.encodeResponse(huge);
      expect(encoded.contains('response too large'), isTrue);
    });

    test('withholding is recorded without recording the value', () {
      ExportGate.sanitiseMap({'token': 'ghp_CCCCCCCCCCCCCCCCCCCCCC'});
      final entries = AuditLog.instance.entries;
      expect(entries, isNotEmpty);
      for (final entry in entries) {
        expect(entry.detail.contains('ghp_'), isFalse,
            reason: 'the audit log leaked the secret it blocked');
      }
    });
  });

  // ------------------------------------------------------------ secret scan --

  group('secret detection', () {
    test('common credential shapes are caught', () {
      const samples = [
        'AKIAIOSFODNN7EXAMPLE',
        'ghp_AbCdEfGhIjKlMnOpQrStUvWxYz1234',
        'sk_live_9fJ2kLmNpQrStUvWxYz',
        'password=SuperSecret123',
        'postgres://admin:s3cretpass@db/app',
        'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcdefghijklmno',
      ];
      for (final sample in samples) {
        expect(SecretRedactor.looksSensitive(sample), isTrue,
            reason: 'missed: $sample');
      }
    });

    test('ordinary telemetry is not mangled', () {
      const safe = [
        'lib/main.dart imports go_router',
        'pubspec.yaml — riverpod: ^2.5.1',
        'branch main @ a1b2c3d',
      ];
      for (final sample in safe) {
        expect(SecretRedactor.scrub(sample), sample);
      }
    });
  });

  // ------------------------------------------------------------------ audit --

  group('audit log', () {
    test('entries are capped and never unbounded', () {
      for (var i = 0; i < 800; i++) {
        AuditLog.instance.record(AuditEvent.requestRejected, 'probe $i');
      }
      expect(AuditLog.instance.entries.length, lessThanOrEqualTo(500));
    });

    test('long details are truncated', () {
      AuditLog.instance.record(AuditEvent.requestRejected, 'y' * 5000);
      expect(AuditLog.instance.entries.first.detail.length, lessThanOrEqualTo(200));
    });
  });

  // ----------------------------------------------------------- policy floor --

  group('policy', () {
    test('arbitrary command execution cannot be switched on', () {
      final relaxed = const SecurityConfig().copyWith(allowSourceExport: true);
      expect(relaxed.allowArbitraryCommands, isFalse);
    });

    test('defaults are restrictive', () {
      const config = SecurityConfig();
      expect(config.allowSourceExport, isFalse);
      // Deliberately on: memory goes from the user's PC to the user's own
      // phone, over their own network, and it is what the Memory tab shows.
      // The switch is honoured by TelemetryDto, so anyone who wants it off
      // flips this one constant and the payload changes accordingly.
      expect(config.allowMemoryExport, isTrue);
      expect(config.allowAiExport, isFalse);
      expect(config.allowAuthorExport, isFalse);
      expect(config.allowRemoteAgentControl, isFalse);
      expect(config.followSymlinks, isFalse);
      expect(config.requirePairing, isTrue);
    });
  });
}
