import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/security/export_gate.dart';
import 'package:desktop_app/services/token_telemetry_service.dart';

void main() {
  group('the gate tells a token count from a token', () {
    test('every figure the Token Utilization tab reads survives', () {
      // The bug this exists for. 'token' is a secret field matched by
      // substring, so all nine counts were dropped at every level of the
      // payload while estimatedCostUsd went through. The tab rendered a dollar
      // amount and nothing else.
      final counts = {
        'inputTokens': 2600,
        'outputTokens': 1408151,
        'cacheWrite5mTokens': 0,
        'cacheWrite1hTokens': 4324707,
        'cacheReadTokens': 673025148,
        'promptTokens': 4327307,
        'completionTokens': 1408151,
        'cachedTokens': 673025148,
        'totalTokens': 5735458,
        'estimatedCostUsd': 414.673227,
      };

      final out = ExportGate.sanitiseMap(counts);
      expect(out, equals(counts),
          reason: 'a token count is a metric and must reach the phone');
    });

    test('a capability flag mentioning tokens survives', () {
      final out = ExportGate.sanitiseMap({'tokenReportingSupported': true});
      expect(out['tokenReportingSupported'], isTrue);
    });

    test('an actual credential is still withheld', () {
      final out = ExportGate.sanitiseMap({
        'token': 'nX8k2Lq9vB4mZ7wR',
        'sessionToken': 'aGVsbG8gd29ybGQ',
        'accessToken': 'ya29.a0AfH6SM',
        'totalTokens': 5735458,
      });
      expect(out.containsKey('token'), isFalse);
      expect(out.containsKey('sessionToken'), isFalse);
      expect(out.containsKey('accessToken'), isFalse);
      expect(out['totalTokens'], 5735458,
          reason: 'the count beside a credential must still come through');
    });

    test('a token count nested in a breakdown survives', () {
      final out = ExportGate.sanitiseMap({
        'bySection': {
          'kravinn/mobile': {'totalTokens': 100, 'turnCount': 3},
        },
        'byModel': {
          'claude-opus-5': {'promptTokens': 7, 'token': 'secret-value'},
        },
      });

      final section = (out['bySection'] as Map)['kravinn/mobile'] as Map;
      expect(section['totalTokens'], 100);

      final model = (out['byModel'] as Map)['claude-opus-5'] as Map;
      expect(model['promptTokens'], 7);
      expect(model.containsKey('token'), isFalse,
          reason: 'depth must not weaken the credential rule');
    });

    test('a string that happens to hold digits is still not a count', () {
      // Guards the shape of the rule: it turns on the value being a number,
      // not on the name looking harmless.
      final out = ExportGate.sanitiseMap({'refreshToken': '840271'});
      expect(out.containsKey('refreshToken'), isFalse);
    });
  });

  test('the served payload carries the counts end to end', () async {
    // The gate is the last thing between the service and the wire, so the
    // service being right is not evidence the phone receives anything.
    final service = TokenTelemetryService(homeDirectory: '/nonexistent-home');
    final summary = await service.summary();
    final served = ExportGate.sanitiseMap(summary, context: 'token telemetry');

    for (final key in const [
      'totalTokens',
      'promptTokens',
      'completionTokens',
      'cachedTokens',
      'inputTokens',
      'outputTokens',
    ]) {
      expect(served.containsKey(key), isTrue,
          reason: '$key never reached the phone');
    }
  });
}
