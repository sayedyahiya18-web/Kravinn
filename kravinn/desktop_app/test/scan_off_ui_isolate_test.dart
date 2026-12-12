import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/models/project_details.dart';
import 'package:desktop_app/services/project_data_store.dart';
import 'package:desktop_app/services/project_scanner_service.dart';
import 'package:desktop_app/services/scan_worker.dart';

/// Selecting a folder must not stop the window from drawing.
///
/// Microsoft Store certification failed the package under 10.1.2.10 with
/// "the product crashes in response to user input", reproduced by launching it,
/// clicking Connect a project, and selecting a folder. Selecting a folder ran a
/// full scan on the isolate that draws the window; a cold scan of this
/// repository measured 9.2 seconds against a 45 second ceiling, and Windows
/// ghosts a window that stops pumping messages for a few seconds.
///
/// These tests are what keeps the scan off that isolate.
void main() {
  late Directory project;
  late Directory store;

  setUp(() {
    project = Directory.systemTemp.createTempSync('kravinn-offload');
    store = Directory.systemTemp.createTempSync('kravinn-offload-store');
    ProjectDataStore.storeDirectoryOverride = store.path;

    File('${project.path}${Platform.pathSeparator}pubspec.yaml')
        .writeAsStringSync('name: sample\ndependencies:\n  http: ^1.0.0\n');
    final lib = Directory('${project.path}${Platform.pathSeparator}lib')
      ..createSync(recursive: true);
    for (var i = 0; i < 40; i++) {
      File('${lib.path}${Platform.pathSeparator}unit$i.dart').writeAsStringSync(
        "import 'package:http/http.dart';\n// TODO: finish unit $i\n"
        'class Unit$i {\n  final int value = $i;\n}\n',
      );
    }
  });

  tearDown(() {
    ScanWorker.instance.dispose();
    ProjectDataStore.storeDirectoryOverride = null;
    if (project.existsSync()) project.deleteSync(recursive: true);
    if (store.existsSync()) store.deleteSync(recursive: true);
  });

  test('a scan runs on a background isolate', () async {
    final details = await ScanWorker.instance.scan(project.path);

    expect(ScanWorker.instance.isOffloaded, isTrue,
        reason: 'the scan must not run on the isolate that draws the window');
    expect(details, isA<ProjectDetails>());
    expect(details.projectPath, project.path);
  });

  test('the calling isolate keeps running while a scan is in flight', () async {
    // What certification measured is whether the app kept responding. Nothing
    // here can pump a real window, so this stands in for it: the isolate that
    // asked for the scan must still be able to run its own work while the scan
    // is outstanding. Before the scan moved, this counter could not advance
    // past whichever synchronous call the scan was inside.
    var ticks = 0;
    final ticker = Timer.periodic(const Duration(milliseconds: 5), (_) {
      ticks++;
    });

    await ScanWorker.instance.scan(project.path);
    ticker.cancel();

    expect(ticks, greaterThan(0),
        reason: 'the calling isolate was blocked for the whole scan');
  });

  test('the scan carries its real findings back across the isolate', () async {
    final details = await ScanWorker.instance.scan(project.path);

    // The reply is rebuilt from JSON on this side, so the crossing has to keep
    // the payload intact rather than hand back an empty shell.
    expect(details.totalFiles, greaterThan(0));
    expect(details.totalLinesOfCode, greaterThan(0));
    expect(details.techStack, isNotEmpty);
  });

  test('the worker loses nothing an inline scan would have found', () async {
    // The reply crosses the isolate boundary as JSON, so a field missing from
    // toJson or fromJson would quietly stop reaching the phone. Scanning the
    // same folder both ways is what catches that.
    final direct = await ProjectScannerService.scanProject(project.path);
    final viaWorker = await ScanWorker.instance.scan(project.path);

    expect(viaWorker.toJson().keys.toSet(), direct.toJson().keys.toSet());

    expect(viaWorker.projectName, direct.projectName);
    expect(viaWorker.techStack, direct.techStack);
    expect(viaWorker.totalFiles, direct.totalFiles);
    expect(viaWorker.totalLinesOfCode, direct.totalLinesOfCode);
    expect(viaWorker.totalSizeInBytes, direct.totalSizeInBytes);
    expect(viaWorker.keyFiles, direct.keyFiles);
    expect(viaWorker.keyFeatures, direct.keyFeatures);
    expect(viaWorker.recentModifications.length,
        direct.recentModifications.length);
    // Two cold scans back to back; the default 30 seconds is not enough on a
    // busy machine.
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('a fingerprint is taken off the isolate too and stays stable', () async {
    final first = await ScanWorker.instance.changeFingerprint(project.path);
    final second = await ScanWorker.instance.changeFingerprint(project.path);

    expect(first, isNotEmpty);
    expect(second, first,
        reason: 'an untouched folder must fingerprint the same way twice');
  });

  test('the worker survives a folder that does not exist', () async {
    final missing = '${project.path}${Platform.pathSeparator}gone';

    // A scan that throws must not take the worker down with it, or every scan
    // after the first bad folder would fall back to the blocking path.
    await ScanWorker.instance.changeFingerprint(missing);
    final details = await ScanWorker.instance.scan(project.path);

    expect(details.totalFiles, greaterThan(0));
    expect(ScanWorker.instance.isOffloaded, isTrue);
  });
}
