import 'dart:io';

import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/project_data_store.dart';
import 'package:desktop_app/security/security_config.dart';
import 'package:desktop_app/security/telemetry_dto.dart';
import 'package:desktop_app/services/project_scanner_service.dart';

void main() {
  // Scanning writes what it works out to Kravinn's settings directory. Left
  // alone, a test run fills the real one with folders for temp projects.
  late Directory _dataStore;
  setUp(() {
    _dataStore = Directory.systemTemp.createTempSync('kravinn-data');
    ProjectDataStore.storeDirectoryOverride = _dataStore.path;
  });
  tearDown(() {
    ProjectDataStore.storeDirectoryOverride = null;
    if (_dataStore.existsSync()) _dataStore.deleteSync(recursive: true);
  });

  test('what a paired device actually receives', () async {
    SecurityConfig.apply(const SecurityConfig());
    final details = await ProjectScannerService.scanProject(
        r'e:\kravinn whole frontend\kravinn\backend');

    final before = jsonEncode(details.toJson());
    final after = jsonEncode(TelemetryDto.projectSummary(details));

    print('internal object : ${before.length} bytes');
    print('sent to device  : ${after.length} bytes');
    print('reduction       : ${(100 - after.length * 100 / before.length).round()}%');

    // Raw manifest contents must not travel.
    expect(before.contains('pubspec_raw') || before.contains('"package"'), isTrue,
        reason: 'test premise: the old payload carried raw manifests');
    expect(after.contains('pubspec_raw'), isFalse);
    expect(after.contains('"packageConfig"'), isFalse);

    // Absolute filesystem paths must not travel.
    expect(after.contains('e:\kravinn'), isFalse);
    expect(after.contains('projectPath'), isFalse);

    // The complete file listing must not travel.
    expect(after.contains('fileTree'), isFalse);

    // Memory travels to the paired device by default: both machines belong to
    // the same person, and the Memory tab is the feature. What matters is that
    // the switch works, so here it is exercised in both positions.
    expect(jsonDecode(after)['memoryExportDisabled'], isNull,
        reason: 'memory export is on, so nothing should be marked withheld');

    SecurityConfig.apply(const SecurityConfig(allowMemoryExport: false));
    final withheld = jsonEncode(TelemetryDto.projectSummary(details));
    expect(jsonDecode(withheld)['autoMemories'], isEmpty,
        reason: 'memory was exported with the setting turned off');
    expect(jsonDecode(withheld)['memoryExportDisabled'], isTrue,
        reason: 'the device cannot tell "no memory" from "memory withheld"');
    SecurityConfig.apply(const SecurityConfig());

    // The dashboard still has what it needs.
    final decoded = jsonDecode(after) as Map<String, dynamic>;
    for (final field in [
      'projectName', 'techStack', 'totalFiles', 'totalLinesOfCode',
      'gitInfo', 'progressFiles', 'progressTimeline', 'exactDecisions',
      'completionAudit', 'dependencies',
    ]) {
      expect(decoded.containsKey(field), isTrue, reason: 'dashboard lost $field');
    }
    print('\nfields sent: ${decoded.keys.join(", ")}');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
