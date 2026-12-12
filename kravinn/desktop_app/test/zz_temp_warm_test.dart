import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/project_data_store.dart';
import 'package:desktop_app/services/project_scanner_service.dart';

void main() {
  test('cold vs warm scan', () async {
    final store = Directory.systemTemp.createTempSync('kravinn-warm');
    ProjectDataStore.storeDirectoryOverride = store.path;
    const target = r'E:\kravinn whole frontend';

    for (var i = 1; i <= 3; i++) {
      final sw = Stopwatch()..start();
      await ProjectScannerService.scanProject(target);
      sw.stop();
      // ignore: avoid_print
      print('SCAN #$i  ms=${sw.elapsedMilliseconds}');
    }
    store.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
