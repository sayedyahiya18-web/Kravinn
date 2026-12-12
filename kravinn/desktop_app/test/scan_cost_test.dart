import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/project_data_store.dart';
import 'package:desktop_app/services/project_scanner_service.dart';

/// A throwaway project on disk.
class _Project {
  _Project() : dir = Directory.systemTemp.createTempSync('kravinn-scan');

  final Directory dir;
  String get path => dir.path;

  File file(String relative, String contents) {
    final f = File('${dir.path}${Platform.pathSeparator}'
        '${relative.replaceAll('/', Platform.pathSeparator)}');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(contents);
    return f;
  }

  void dispose() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

void main() {
  late _Project project;

  // Scanning writes what it works out to Kravinn's settings directory.
  // Left alone, a test run fills the real one with folders for temp
  // projects.
  late Directory dataStore;

  setUp(() {
    dataStore = Directory.systemTemp.createTempSync('kravinn-data');
    ProjectDataStore.storeDirectoryOverride = dataStore.path;
    project = _Project();
    project.file('pubspec.yaml', 'name: sample\ndependencies:\n  http: ^1.0.0\n');
    project.file('lib/main.dart', 'void main() {}\n');
  });

  tearDown(() {
    ProjectDataStore.storeDirectoryOverride = null;
    if (dataStore.existsSync()) dataStore.deleteSync(recursive: true);
    project.dispose();
  });

  group('the scan does not pay for dependencies it ignores', () {
    test('a manifest inside node_modules is not read as the project\'s own', () async {
      // The scan used to enumerate the whole tree and filter afterwards, so
      // every package.json under node_modules was parsed as a manifest of the
      // project itself: 1,026 dependencies reported where there were 45.
      project.file('node_modules/left-pad/package.json',
          '{"name":"left-pad","dependencies":{"ghost-dep":"1.0.0"}}');
      project.file('node_modules/other/package.json',
          '{"name":"other","dependencies":{"another-ghost":"2.0.0"}}');

      final details = await ProjectScannerService.scanProject(project.path);
      final deps =
          (details.packageConfig['detectedDependencies'] as List).join(' ');

      expect(deps, contains('http'));
      expect(deps, isNot(contains('ghost-dep')));
      expect(deps, isNot(contains('another-ghost')));
    });

    test('files under an ignored directory are not counted', () async {
      final before = await ProjectScannerService.scanProject(project.path);

      for (var i = 0; i < 40; i++) {
        project.file('node_modules/pkg$i/index.js', 'module.exports = $i;\n');
        project.file('build/artifact$i.dart', 'final x = $i;\n');
      }

      final after = await ProjectScannerService.scanProject(project.path);
      expect(after.totalFiles, before.totalFiles,
          reason: 'node_modules and build must not reach the file count');
      expect(after.totalLinesOfCode, before.totalLinesOfCode);
    });

    test('an ignored directory does not slow the scan down', () async {
      // The point of pruning: cost tracks the size of the user's own code, not
      // the size of what they installed.
      for (var i = 0; i < 400; i++) {
        project.file('node_modules/pkg$i/index.js', 'module.exports = $i;\n');
      }

      await ProjectScannerService.scanProject(project.path); // warm
      final sw = Stopwatch()..start();
      await ProjectScannerService.scanProject(project.path);
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(2000),
          reason: 'a pruned walk should not notice 400 installed packages');
    });
  });

  group('the change fingerprint', () {
    test('is stable while the folder is untouched', () async {
      final first = await ProjectScannerService.changeFingerprint(project.path);
      final second = await ProjectScannerService.changeFingerprint(project.path);
      expect(second, first,
          reason: 'an unchanged folder must not trigger a full scan');
    });

    test('changes when a file is added', () async {
      final before = await ProjectScannerService.changeFingerprint(project.path);
      project.file('lib/extra.dart', 'const a = 1;\n');
      final after = await ProjectScannerService.changeFingerprint(project.path);
      expect(after, isNot(before));
    });

    test('changes when a file grows', () async {
      final before = await ProjectScannerService.changeFingerprint(project.path);
      project.file('lib/main.dart', 'void main() {}\n// one more line\n');
      final after = await ProjectScannerService.changeFingerprint(project.path);
      expect(after, isNot(before));
    });

    test('ignores churn inside an ignored directory', () async {
      final before = await ProjectScannerService.changeFingerprint(project.path);
      project.file('node_modules/pkg/index.js', 'module.exports = 1;\n');
      final after = await ProjectScannerService.changeFingerprint(project.path);
      expect(after, before,
          reason: 'installing a package is not a change to the project');
    });

    test('reports a missing folder rather than throwing', () async {
      final gone = await ProjectScannerService.changeFingerprint(
          '${project.path}${Platform.pathSeparator}not-there');
      expect(gone, 'missing');
    });
  });

  group('cached line counts stay correct', () {
    test('an edited file is re-read, not served from the cache', () async {
      final first = await ProjectScannerService.scanProject(project.path);

      // A new modification time is what invalidates the entry, and a same-size
      // rewrite within the filesystem's timestamp resolution is the case most
      // likely to slip through.
      final target = project.file('lib/main.dart',
          'void main() {}\nconst a = 1;\nconst b = 2;\nconst c = 3;\n');
      target.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 2)));

      final second = await ProjectScannerService.scanProject(project.path);
      expect(second.totalLinesOfCode, greaterThan(first.totalLinesOfCode),
          reason: 'the cache must not outlive the file it measured');
    });
  });

  test('tasklist is never spawned synchronously', () {
    // Four synchronous process spawns per scan, on the thread that draws the
    // window, was most of the cost of a warm scan.
    final source =
        File('lib/services/project_scanner_service.dart').readAsStringSync();
    final runSyncTasklist = RegExp(
      r"Process\.runSync\(\s*\n?\s*'tasklist'",
      multiLine: true,
    );
    expect(runSyncTasklist.hasMatch(source), isFalse);
    expect(source, contains('_tasklistFor('));
  });
}
