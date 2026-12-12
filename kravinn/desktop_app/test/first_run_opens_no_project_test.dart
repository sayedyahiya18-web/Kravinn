import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/project_slot.dart';

/// A fresh install opens no project at all.
///
/// The desktop used to fall back to `Directory.current.parent` when nothing
/// was saved. On a development machine that is the repository, so it looked
/// like the app remembering where it was. On an installed copy the working
/// directory is a system one, and the fallback adopted `C:\Windows` as the
/// project: it minted a pairing code for it, displayed its QR, and rescanned
/// it every twelve seconds for as long as the app was open — reading a folder
/// nobody chose, because the consent dialog lives on the picker path and this
/// route never touched it.
///
/// Microsoft Store certification failed the package under 10.1.2.10
/// Functionality. The notes filed with that submission say "it opens on a
/// screen asking you to connect a project", and a tester who follows them has
/// to find that screen. These tests are what keeps the sentence true.
void main() {
  late Directory store;

  setUp(() {
    store = Directory.systemTemp.createTempSync('kravinn-firstrun');
    ProjectSlot.storeDirectoryOverride = store.path;
    addTearDown(() {
      ProjectSlot.storeDirectoryOverride = null;
      if (store.existsSync()) store.deleteSync(recursive: true);
    });
  });

  test('a first run with nothing saved opens no project', () {
    final slot = ProjectSlot();
    slot.restore(localIp: '192.168.1.6', alternateIps: const ['192.168.1.6']);

    expect(slot.hasProject, isFalse,
        reason: 'a fresh install must wait for a folder to be chosen');
    expect(slot.project, isNull);
  });

  test('with no project there is no pairing code and no QR to show', () {
    final slot = ProjectSlot();
    slot.restore(localIp: '192.168.1.6', alternateIps: const ['192.168.1.6']);

    // rotateCode and refreshEndpoints are both driven by timers that run
    // whether or not a folder is open. Neither may invent a project.
    slot.rotateCode(localIp: '192.168.1.6', alternateIps: const []);
    slot.refreshEndpoints(localIp: '192.168.1.6', alternateIps: const []);

    expect(slot.hasProject, isFalse);
    expect(slot.tick(), isFalse);
  });

  test('the screen never derives a project from the working directory', () {
    final source =
        File('lib/screens/desktop_home_screen.dart').readAsLinesSync();

    final offenders = <String>[];
    var inBlockComment = false;
    for (var i = 0; i < source.length; i++) {
      var line = source[i];
      if (inBlockComment) {
        final end = line.indexOf('*/');
        if (end == -1) continue;
        line = line.substring(end + 2);
        inBlockComment = false;
      }
      final start = line.indexOf('/*');
      if (start != -1) {
        inBlockComment = true;
        line = line.substring(0, start);
      }
      final code = line.split('//').first;
      if (code.contains('Directory.current')) {
        offenders.add('${i + 1}: ${source[i].trim()}');
      }
    }

    expect(offenders, isEmpty,
        reason: 'Directory.current is the install folder on a packaged build, '
            'never a project. Found:\n${offenders.join('\n')}');
  });
}
