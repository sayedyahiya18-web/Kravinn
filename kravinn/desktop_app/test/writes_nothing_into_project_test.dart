import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/agent_memory_service.dart';
import 'package:desktop_app/services/project_data_store.dart';
import 'package:desktop_app/services/project_scanner_service.dart';

/// Kravinn writes nothing inside a folder you point it at.
///
/// It used to write a `.kravinn/` directory into every project it scanned —
/// decisions, the deployment record, recorded decisions — and could also write
/// AGENTS.md, CLAUDE.md, GEMINI.md and .cursor/rules behind a consent switch.
/// All of it is gone: the agent files entirely, the rest moved to Kravinn's own
/// settings directory. The privacy notice now says nothing in a project is
/// created or modified, and this is what keeps that true.
void main() {
  late Directory project;
  late Directory store;

  setUp(() {
    project = Directory.systemTemp.createTempSync('kravinn-writes');
    // Never the real settings directory. A run without this left seven folders
    // in it, which is the same mistake that once pointed a live install at a
    // project that did not exist.
    store = Directory.systemTemp.createTempSync('kravinn-store');
    ProjectDataStore.storeDirectoryOverride = store.path;

    File('${project.path}${Platform.pathSeparator}pubspec.yaml')
        .writeAsStringSync('name: sample\ndependencies:\n  http: ^1.0.0\n');
    final lib = Directory('${project.path}${Platform.pathSeparator}lib')
      ..createSync();
    File('${lib.path}${Platform.pathSeparator}main.dart')
        .writeAsStringSync('void main() {}\n');
  });

  tearDown(() {
    ProjectDataStore.storeDirectoryOverride = null;
    for (final dir in [project, store]) {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });

  /// Every path in the project, relative and slash-normalised.
  Set<String> contents() => project
      .listSync(recursive: true)
      .map((e) => e.path
          .substring(project.path.length)
          .replaceAll(Platform.pathSeparator, '/')
          .replaceFirst(RegExp(r'^/+'), ''))
      .where((p) => p.isNotEmpty)
      .toSet();

  test('a scan leaves the project byte-for-byte as it found it', () async {
    final before = contents();
    await ProjectScannerService.scanProject(project.path);
    final after = contents();

    expect(after.difference(before), isEmpty,
        reason: 'a scan wrote into the project: ${after.difference(before)}');
    expect(
      Directory('${project.path}${Platform.pathSeparator}.kravinn').existsSync(),
      isFalse,
      reason: 'a .kravinn folder was created inside the project',
    );
  });

  test('what it works out is kept in its own settings directory', () async {
    await ProjectScannerService.scanProject(project.path);

    final files = ProjectDataStore.directoryFor(project.path)
        .listSync()
        .map((e) => e.path.split(Platform.pathSeparator).last)
        .toSet();

    expect(files, contains('decisions.json'),
        reason: 'the decisions went nowhere at all');
  });

  test('a project scanned by an older build keeps its history', () async {
    // The migration. Anything already in the project's .kravinn/ is moved out
    // on first read rather than abandoned.
    final legacy = Directory('${project.path}${Platform.pathSeparator}.kravinn')
      ..createSync();
    File('${legacy.path}${Platform.pathSeparator}recorded_decisions.json')
        .writeAsStringSync('[{"statement":"kept","explanation":"from before"}]');

    final recorded =
        await AgentMemoryService.readRecordedDecisions(project.path);

    expect(recorded, hasLength(1));
    expect(recorded.first['statement'], 'kept');
    // Moved, not deleted: it is the user's file.
    expect(
      File('${legacy.path}${Platform.pathSeparator}recorded_decisions.json')
          .existsSync(),
      isTrue,
    );
  });

  test('a scan does not touch agent instruction files that already exist',
      () async {
    const mine = '# My own instructions\nDo not reformat anything.\n';
    for (final name in ['AGENTS.md', 'CLAUDE.md', 'GEMINI.md']) {
      File('${project.path}${Platform.pathSeparator}$name')
          .writeAsStringSync(mine);
    }

    await ProjectScannerService.scanProject(project.path);

    for (final name in ['AGENTS.md', 'CLAUDE.md', 'GEMINI.md']) {
      expect(
        File('${project.path}${Platform.pathSeparator}$name').readAsStringSync(),
        mine,
        reason: '$name was modified',
      );
    }
    expect(
      Directory('${project.path}${Platform.pathSeparator}.cursor').existsSync(),
      isFalse,
    );
  });

  test('the publishing entry points are gone', () {
    final source =
        File('lib/services/agent_memory_service.dart').readAsStringSync();
    for (final gone in [
      'publish(',
      'setPublishingEnabled',
      'publishingEnabled',
      '_sharedAgentFiles',
      '_renderCursorRule',
    ]) {
      expect(source.contains(gone), isFalse, reason: '$gone came back');
    }
  });

  test('two paths differing only in case are one project', () {
    expect(
      ProjectDataStore.keyFor(r'E:\Work\Alpha\'),
      ProjectDataStore.keyFor('e:/work/alpha'),
    );
  });
}
