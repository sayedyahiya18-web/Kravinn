import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/security/telemetry_dto.dart';

/// The project key is a contract between two processes: the desktop derives it
/// from the folder the user picked, and the Node token-telemetry service
/// derives it from the `cwd` an agent recorded in its own session log. If the
/// two ever disagree, a paired device silently sees an empty Token Utilization
/// section, so the expected values below are pinned rather than recomputed.
///
/// Reference implementation (backend/src/services/token_telemetry_service.ts):
///   sha256(path.replace(/\\/g,'/').replace(/\/+$/,'').toLowerCase())
///     .slice(0, 16)
void main() {
  test('project key matches the token telemetry service', () {
    expect(
      TelemetryDto.projectKey(r'E:\kravinn whole frontend'),
      '76b49ff8d4699da3',
    );
    expect(
      TelemetryDto.projectKey(r'F:\multiemployee'),
      'd5301227588c6120',
    );
    expect(
      TelemetryDto.projectKey('/home/dev/proj'),
      'bb97ae4cdb5b0dd7',
    );
  });

  test('drive case and a trailing separator name the same project', () {
    const expected = '76b49ff8d4699da3';

    expect(TelemetryDto.projectKey(r'e:\kravinn whole frontend'), expected);
    expect(TelemetryDto.projectKey('E:/kravinn whole frontend'), expected);
    expect(TelemetryDto.projectKey(r'E:\kravinn whole frontend\'), expected);
    expect(TelemetryDto.projectKey('E:/kravinn whole frontend//'), expected);
  });

  test('different projects get different keys', () {
    expect(
      TelemetryDto.projectKey(r'E:\kravinn'),
      isNot(TelemetryDto.projectKey(r'E:\kravinn whole frontend')),
    );
  });
}
