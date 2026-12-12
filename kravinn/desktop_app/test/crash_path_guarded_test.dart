import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The path Store certification crashed on stays guarded.
///
/// The package failed 10.1.2.10 Functionality with "the product crashes in
/// response to user input", reproduced by launching it, clicking Connect a
/// project, and selecting a folder. Two things made that path able to end the
/// process: the folder's first scan ran on the isolate that draws the window,
/// and the app installed no error handling of any kind above the widget tree.
///
/// Both are fixed. These tests are what stops either coming back.
void main() {
  String read(String path) => File(path).readAsStringSync();

  /// [source] with its comments removed, so a rule cannot be satisfied by a
  /// sentence describing it.
  String code(String source) {
    final out = StringBuffer();
    var inBlock = false;
    for (var line in source.split('\n')) {
      if (inBlock) {
        final end = line.indexOf('*/');
        if (end == -1) continue;
        line = line.substring(end + 2);
        inBlock = false;
      }
      final start = line.indexOf('/*');
      if (start != -1) {
        inBlock = true;
        line = line.substring(0, start);
      }
      out.writeln(line.split('//').first);
    }
    return out.toString();
  }

  group('the app can survive an error anywhere', () {
    late String main;

    setUp(() => main = code(read('lib/main.dart')));

    test('errors the framework catches are handled', () {
      expect(main, contains('FlutterError.onError'),
          reason: 'a build, layout or gesture failure must not end the run');
    });

    test('errors that reach the engine are handled', () {
      expect(main, contains('PlatformDispatcher.instance.onError'),
          reason: 'an unawaited future or a timer callback lands here, and '
              'this is the path a scan started by opening a folder takes');
    });

    test('a widget that cannot build shows a screen, not a red panel', () {
      expect(main, contains('ErrorWidget.builder'),
          reason: 'a tester who sees a red diagnostic panel files the same '
              'report as one whose window vanished');
    });

    test('everything runs inside a guarded zone', () {
      expect(main, contains('runZonedGuarded'),
          reason: 'the last resort for an error with no other handler');
    });

    test('runApp is inside that zone', () {
      final zoneAt = main.indexOf('runZonedGuarded');
      final runAppAt = main.indexOf('runApp(');
      expect(zoneAt, greaterThanOrEqualTo(0));
      expect(runAppAt, greaterThan(zoneAt),
          reason: 'an app started outside the zone is not covered by it');
    });
  });

  group('scanning stays off the isolate that draws the window', () {
    late String screen;

    setUp(() =>
        screen = code(read('lib/screens/desktop_home_screen.dart')));

    test('the screen never calls the scanner directly', () {
      // Selecting a folder called this, and a cold scan of this repository
      // measured 9.2 seconds against the 45 second ceiling the scan is allowed.
      // Windows ghosts a window that stops pumping messages for a few seconds.
      expect(screen, isNot(contains('ProjectScannerService.scanProject')),
          reason: 'a scan on this isolate freezes the window; go through '
              'ScanWorker');
      expect(screen, isNot(contains('ProjectScannerService.changeFingerprint')),
          reason: 'the fingerprint walks and stats the whole tree, so it '
              'belongs off this isolate too');
    });

    test('the screen scans through the worker', () {
      expect(screen, contains('ScanWorker.instance.scan'));
      expect(screen, contains('ScanWorker.instance.changeFingerprint'));
    });
  });

  group('selecting a folder never fails silently', () {
    late String screen;

    setUp(() =>
        screen = code(read('lib/screens/desktop_home_screen.dart')));

    test('a folder that cannot be opened tells the user', () {
      // A button that does nothing is the same certification failure as one
      // that crashes: the product did not respond to user input.
      final picker = screen.substring(screen.indexOf('_pickProjectDirectory'));
      final body = picker.substring(0, picker.indexOf('_reportProblem(String'));

      expect(body, contains('_reportProblem'),
          reason: 'every failure on this path has to reach the screen');
    });
  });
}
