import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/decision_models.dart';

void main() {
  test('credentials never survive into stored evidence', () {
    final cases = <String, String>{
      'API_KEY = sk_live_9fJ2kLmNpQrStUvWxYz': 'sk_live_9fJ2kLmNpQrStUvWxYz',
      '"secret": "hunter2supersecret"': 'hunter2supersecret',
      'password=P@ssw0rd12345': 'P@ssw0rd12345',
      'token: ghp_AbCdEfGhIjKlMnOpQrStUvWxYz1234': 'ghp_AbCdEfGhIjKlMnOpQrStUvWxYz1234',
      'aws key AKIAIOSFODNN7EXAMPLE here': 'AKIAIOSFODNN7EXAMPLE',
      'postgres://admin:s3cretpass@db.example.com/app': 's3cretpass',
      'auth eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcdefghijklmno':
          'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcdefghijklmno',
    };

    cases.forEach((input, secret) {
      final scrubbed = SecretRedactor.scrub(input);
      expect(scrubbed.contains(secret), isFalse,
          reason: 'secret leaked from: $input -> $scrubbed');
      expect(scrubbed.contains('[redacted]'), isTrue, reason: 'not masked: $input');
    });
  });

  test('the setting name survives so the evidence is still useful', () {
    final out = SecretRedactor.scrub('API_KEY = sk_live_9fJ2kLmNpQrStUvWx');
    expect(out.contains('API_KEY'), isTrue);
    expect(out.contains('sk_live_9fJ2kLmNpQrStUvWx'), isFalse);
  });

  test('ordinary text is left alone', () {
    for (final ok in [
      'pubspec.yaml — riverpod: ^2.5.1',
      'lib/main.dart imports go_router',
      '"adopt riverpod so cart state survives navigation" — Asha, 2026-08-21',
      '8 endpoints repeatedly access the same records',
    ]) {
      expect(SecretRedactor.scrub(ok), ok, reason: 'mangled safe text: $ok');
    }
  });

  test('evidence scrubs on construction, not just on display', () {
    final e = DecisionEvidence(
      sourceType: EvidenceSource.configuration,
      sourceId: '.env',
      description: 'STRIPE_SECRET=sk_live_ZZZZZZZZZZZZZZZZ',
      timestamp: DateTime.now(),
    );
    expect(e.description.contains('sk_live_ZZZZZZZZZZZZZZZZ'), isFalse);
    expect(e.toJson()['description'].toString().contains('sk_live'), isFalse);
  });
}
