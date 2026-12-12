import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/security/export_gate.dart';
import 'package:desktop_app/security/security_config.dart';
import 'package:desktop_app/services/lesson_sources_service.dart';

/// The one path by which code may leave the desktop, held to its promises.
///
/// Lessons on the phone need to read the code the agents wrote. That is the
/// single exception to "the phone sees metadata, never code", and these tests
/// are what keep it an exception: off until the user turns it on, bounded to
/// recent source, and scrubbed of anything that looks like a credential.
void main() {
  late Directory project;
  late Directory store;

  File write(String relative, String contents, {DateTime? modified}) {
    final f = File('${project.path}${Platform.pathSeparator}'
        '${relative.replaceAll('/', Platform.pathSeparator)}');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(contents);
    if (modified != null) f.setLastModifiedSync(modified);
    return f;
  }

  setUp(() {
    project = Directory.systemTemp.createTempSync('kravinn-lessons');
    store = Directory.systemTemp.createTempSync('kravinn-lessons-store');
    LessonSourcesService.storeDirectoryOverride = store.path;
  });

  tearDown(() {
    LessonSourcesService.storeDirectoryOverride = null;
    if (project.existsSync()) project.deleteSync(recursive: true);
    if (store.existsSync()) store.deleteSync(recursive: true);
  });

  test('off on a fresh install, and says so', () async {
    write('lib/main.dart', 'void main() {}\n');
    expect(LessonSourcesService.isEnabled(), isFalse);

    final out = await LessonSourcesService.collect(project.path);
    expect(out['status'], 'source_export_off');
    expect(out['files'], isEmpty, reason: 'nothing leaves until the user says so');
  });

  test('on, it serves recently changed source and nothing older', () async {
    LessonSourcesService.setEnabled(true);
    write('lib/new.dart', 'class Fresh {}\n');
    write('lib/old.dart', 'class Stale {}\n',
        modified: DateTime.now().subtract(const Duration(days: 30)));

    final out = await LessonSourcesService.collect(project.path);
    expect(out['status'], 'ok');
    final paths = (out['files'] as List).map((f) => f['path']).toList();
    expect(paths, ['lib/new.dart']);
    expect((out['files'] as List).first['content'], 'class Fresh {}\n');
  });

  test('walks the whole codebase in a stable order, skipping what was taught', () async {
    LessonSourcesService.setEnabled(true);
    final past = DateTime.now().subtract(const Duration(days: 30));
    write('lib/b.dart', 'class B {}\n', modified: past);
    write('lib/a.dart', 'class A {}\n');
    write('lib/c.dart', 'class C {}\n');

    // Recent: the old file is left out.
    final recent = await LessonSourcesService.collect(project.path);
    expect((recent['files'] as List).map((f) => f['path']), isNot(contains('lib/b.dart')));

    // All: every file, in path order, so a series of lessons is predictable.
    final all = await LessonSourcesService.collect(project.path, recentOnly: false);
    expect((all['files'] as List).map((f) => f['path']).toList(),
        ['lib/a.dart', 'lib/b.dart', 'lib/c.dart']);
    expect(all['scope'], 'all');
    expect(all['remaining'], 0);

    // Taught files are not sent again, and the count says what is left.
    final next = await LessonSourcesService.collect(project.path,
        recentOnly: false, exclude: {'lib/a.dart', 'lib/b.dart'});
    expect((next['files'] as List).map((f) => f['path']).toList(), ['lib/c.dart']);
  });

  test('assets, data and dependency folders are not lesson material', () async {
    LessonSourcesService.setEnabled(true);
    write('lib/a.dart', 'class A {}\n');
    write('assets/logo.png', 'not really a png');
    write('data/rows.json', '{"a":1}');
    write('node_modules/left-pad/index.js', 'module.exports = 1;\n');
    write('build/app.js', 'compiled');

    final out = await LessonSourcesService.collect(project.path);
    final paths = (out['files'] as List).map((f) => f['path']).toList();
    expect(paths, ['lib/a.dart']);
  });

  test('credential files never leave, whatever they are named', () async {
    LessonSourcesService.setEnabled(true);
    write('lib/a.dart', 'class A {}\n');
    write('.env', 'API_KEY=sk-ant-api03-abcdefghijklmnopqrstuvwxyz\n');
    write('lib/firebase_options.dart', 'const apiKey = "AIzaSyABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";\n');
    write('config/credentials.json', '{"token":"abc"}');

    final out = await LessonSourcesService.collect(project.path);
    final paths = (out['files'] as List).map((f) => f['path']).toList();
    expect(paths, ['lib/a.dart']);
  });

  test('a key pasted into source is scrubbed before it leaves', () async {
    LessonSourcesService.setEnabled(true);
    write('lib/client.dart',
        "const key = 'sk-ant-api03-ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghij';\n");

    final out = await LessonSourcesService.collect(project.path);
    final content = (out['files'] as List).first['content'] as String;
    expect(content, isNot(contains('ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789')));
  });

  test('oversized files are skipped and the total is capped', () async {
    LessonSourcesService.setEnabled(true);
    write('lib/huge.dart', 'x' * (LessonSourcesService.maxFileBytes + 1));
    for (var i = 0; i < 40; i++) {
      write('lib/f$i.dart', 'class F$i {}\n' * 300);
    }

    final out = await LessonSourcesService.collect(project.path);
    final files = out['files'] as List;
    expect(files.map((f) => f['path']), isNot(contains('lib/huge.dart')));
    expect(files.length, lessThanOrEqualTo(LessonSourcesService.maxFiles));
    final total = files.fold<int>(0, (n, f) => n + (f['size'] as int));
    expect(total, lessThanOrEqualTo(LessonSourcesService.maxTotalBytes));
    expect(out['truncated'], isTrue);
  });

  test('the export gate lets content through only for this route', () {
    final payload = {
      'files': [
        {'path': 'lib/a.dart', 'content': 'class A {}', 'token': 'must-not-leave'},
      ],
    };

    // Everywhere else: the default policy drops content.
    final elsewhere = ExportGate.sanitiseMap(payload, context: 'telemetry');
    expect((elsewhere['files'] as List).first, isNot(contains('content')));

    // The lessons route: content allowed by the user's switch — secrets still never.
    final lessons = ExportGate.sanitiseMap(
      payload,
      context: 'lesson sources',
      config: SecurityConfig.current.copyWith(allowSourceExport: true),
    );
    final file = (lessons['files'] as List).first as Map;
    expect(file['content'], 'class A {}');
    expect(file, isNot(contains('token')), reason: 'no policy lets a credential field through');
  });
}
