import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Publishes Kravinn's decision memory into the scanned project so that any
/// coding agent the user prompts reads it before it starts work.
///
/// Agents do not know about Kravinn. What they do know is a small set of
/// instruction files they open at the start of a session. So the canonical
/// memory is written to `.kravinn/memory.md`, and every well-known agent file
/// gets a short managed block pointing at it.
///
/// Nothing the user wrote is ever overwritten: shared files are edited only
/// between Kravinn's own markers, and files Kravinn owns outright live under
/// their own names.
class AgentMemoryService {
  static const String _beginMarker =
      '<!-- KRAVINN:BEGIN — managed by Kravinn, edits inside this block are overwritten -->';
  static const String _endMarker = '<!-- KRAVINN:END -->';

  /// Shared instruction files that get a managed block appended or refreshed.
  static const List<String> _sharedAgentFiles = [
    'AGENTS.md',
    'CLAUDE.md',
    'GEMINI.md',
  ];

  static const String _memoryRelativePath = '.kravinn/memory.md';
  static const String _cursorRuleRelativePath = '.cursor/rules/kravinn-memory.mdc';
  static const String _recordedRelativePath = '.kravinn/recorded_decisions.json';

  // Remembers the last bytes written per path so an unchanged scan does not
  // touch the disk and set every file watcher off.
  static final Map<String, String> _lastWritten = {};

  /// Whether the user has agreed to Kravinn writing into their project.
  ///
  /// Publishing creates AGENTS.md, CLAUDE.md, GEMINI.md and .cursor/ rules in
  /// the scanned repository — files that get committed and shipped. Modifying
  /// someone's codebase is not something to assume permission for, so this
  /// starts off and nothing is written until the user turns it on.
  static bool _publishingEnabled = false;

  static bool get publishingEnabled => _publishingEnabled;

  static void setPublishingEnabled(bool value) => _publishingEnabled = value;

  /// True for a file Kravinn writes into the project itself.
  ///
  /// The scanner uses this to keep our own output out of the project's recent
  /// activity — otherwise every scan reports Kravinn's files as the newest
  /// thing the user changed, and buries their real work.
  static bool isManagedProjectFile(String relativePath) {
    final path = relativePath
        .replaceAll(Platform.pathSeparator, '/')
        .replaceFirst(RegExp(r'^/+'), '');
    if (path.startsWith('.kravinn/')) return true;
    if (path == _cursorRuleRelativePath) return true;
    // Only at the project root: a CLAUDE.md deeper in the tree is the user's.
    return !path.contains('/') && _sharedAgentFiles.contains(path);
  }

  static String _path(String projectPath, String relative) =>
      '$projectPath${Platform.pathSeparator}'
      '${relative.replaceAll('/', Platform.pathSeparator)}';

  // --- Recorded decisions store ---------------------------------------------

  /// Reads the decisions the user recorded on their phone for this project.
  static Future<List<Map<String, dynamic>>> readRecordedDecisions(
    String projectPath,
  ) async {
    try {
      final file = File(_path(projectPath, _recordedRelativePath));
      if (!await file.exists()) return [];

      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];

      return decoded.whereType<Map>().map(Map<String, dynamic>.from).toList();
    } catch (e) {
      debugPrint('Kravinn: could not read recorded decisions: $e');
      return [];
    }
  }

  /// Mirrors the phone's full list. The phone always sends everything it has,
  /// so a dropped request self-heals on the next save instead of drifting.
  static Future<void> writeRecordedDecisions(
    String projectPath,
    List<Map<String, dynamic>> decisions,
  ) async {
    try {
      final file = File(_path(projectPath, _recordedRelativePath));
      await file.parent.create(recursive: true);
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(decisions));
    } catch (e) {
      debugPrint('Kravinn: could not write recorded decisions: $e');
    }
  }

  // --- Publishing ------------------------------------------------------------

  /// Writes the memory file and refreshes every agent instruction file.
  ///
  /// Safe to call on every scan: each file is written only when its content
  /// actually changes.
  static Future<void> publish({
    required String projectPath,
    required String projectName,
    required List<Map<String, dynamic>> minedDecisions,
    required List<Map<String, dynamic>> recordedDecisions,
    required List<Map<String, dynamic>> projectMemories,
  }) async {
    // Without consent nothing touches the user's repository.
    if (!_publishingEnabled) return;

    try {
      final memory = _renderMemoryDocument(
        projectName: projectName,
        minedDecisions: minedDecisions,
        recordedDecisions: recordedDecisions,
        projectMemories: projectMemories,
      );

      await _writeIfChanged(_path(projectPath, _memoryRelativePath), memory);

      final block = _renderManagedBlock();

      for (final name in _sharedAgentFiles) {
        await _upsertManagedBlock(_path(projectPath, name), block);
      }

      await _writeIfChanged(
        _path(projectPath, _cursorRuleRelativePath),
        _renderCursorRule(),
      );
    } catch (e) {
      debugPrint('Kravinn: could not publish agent memory: $e');
    }
  }

  static Future<void> _writeIfChanged(String path, String content) async {
    if (_lastWritten[path] == content) return;

    try {
      final file = File(path);
      await file.parent.create(recursive: true);

      if (await file.exists() && await file.readAsString() == content) {
        _lastWritten[path] = content;
        return;
      }

      await file.writeAsString(content);
      _lastWritten[path] = content;
    } catch (e) {
      debugPrint('Kravinn: could not write $path: $e');
    }
  }

  /// Inserts or refreshes Kravinn's block in a file that may already hold the
  /// user's own instructions.
  static Future<void> _upsertManagedBlock(String path, String block) async {
    try {
      final file = File(path);
      final exists = await file.exists();
      final existing = exists ? await file.readAsString() : '';

      final beginIndex = existing.indexOf(_beginMarker);
      final endIndex = existing.indexOf(_endMarker);

      String updated;
      if (beginIndex != -1 && endIndex > beginIndex) {
        updated = existing.replaceRange(
          beginIndex,
          endIndex + _endMarker.length,
          block,
        );
      } else if (existing.trim().isEmpty) {
        updated = '$block\n';
      } else {
        // Prepend, so an agent reading top-down meets the decisions first.
        updated = '$block\n\n${existing.trimLeft()}';
      }

      await _writeIfChanged(path, updated);
    } catch (e) {
      debugPrint('Kravinn: could not update $path: $e');
    }
  }

  // --- Rendering -------------------------------------------------------------

  /// True for files Kravinn writes itself — reporting them back as project
  /// activity would be noise about our own output.
  static bool _isKravinnManaged(String title) {
    final lower = title.toLowerCase();
    return lower.contains('agents.md') ||
        lower.contains('claude.md') ||
        lower.contains('gemini.md') ||
        lower.contains('kravinn-memory') ||
        lower.contains('recorded_decisions');
  }

  /// Deliberately free of counts or dates.
  ///
  /// Anything that moves would rewrite all four agent files on the scan that
  /// changed it, and every rewrite shows up as project activity.
  static String _renderManagedBlock() {
    return '''$_beginMarker

## Read Kravinn's decisions before you change anything

**Before writing or editing any code in this project, open `$_memoryRelativePath` and read it.**
It records the decisions behind how this codebase is built. Some were found by
scanning the project; some the user wrote down by hand, and those are explicit
instructions rather than observations.

Treat those decisions as binding constraints on your work:

- Follow them by default. They describe how this project has already settled a question.
- If the user's request conflicts with a recorded decision, say so and ask before you proceed — do not silently override it.
- If your change makes a recorded decision out of date, tell the user so they can update it.

## Record every user instruction

Whenever the user gives you an instruction, decision, preference, or constraint
about how this project should be built, you MUST append it to `$_memoryRelativePath`
as a new binding rule in the format:

`- [Binding Rule - YYYY-MM-DD]: <instruction text>`

Never skip recording a user instruction. The Memory section of Kravinn's mobile
app reads this file, so every instruction must be persisted here to stay accurate.

$_endMarker''';
  }

  static String _renderCursorRule() {
    return '''---
description: Kravinn project decisions — read before changing any code
alwaysApply: true
---

Before writing or editing any code in this project, open `$_memoryRelativePath` and read it.
It records the decisions behind how this codebase is built.

Treat those decisions as binding constraints:

- Follow them by default.
- If a request conflicts with a recorded decision, say so and ask before proceeding.
- If a change makes a decision out of date, tell the user.

When the user gives any instruction, decision, or preference about this project,
append it to `$_memoryRelativePath` as a binding rule in the format:
`- [Binding Rule - YYYY-MM-DD]: <instruction text>`
Never skip recording a user instruction.
''';
  }

  static String _renderMemoryDocument({
    required String projectName,
    required List<Map<String, dynamic>> minedDecisions,
    required List<Map<String, dynamic>> recordedDecisions,
    required List<Map<String, dynamic>> projectMemories,
  }) {
    final out = StringBuffer()
      ..writeln('# Kravinn memory — $projectName')
      ..writeln()
      ..writeln('Decisions that govern this codebase. Read this before making changes.')
      ..writeln('Follow these by default; if a request conflicts with one, raise it')
      ..writeln('with the user rather than quietly working around it.')
      ..writeln();

    if (recordedDecisions.isNotEmpty) {
      out
        ..writeln('## Decisions the user recorded')
        ..writeln()
        ..writeln('Stated deliberately by the user. These carry the most weight —')
        ..writeln('they are instructions, not observations.')
        ..writeln();

      for (int i = 0; i < recordedDecisions.length; i++) {
        final decision = recordedDecisions[i];
        final statement = decision['statement']?.toString() ?? 'Untitled decision';
        final explanation = decision['explanation']?.toString() ?? '';
        final recordedAt = decision['recordedAt']?.toString() ?? '';

        out
          ..writeln('### ${i + 1}. $statement')
          ..writeln();
        if (explanation.isNotEmpty) out..writeln('**Why:** $explanation')..writeln();
        if (recordedAt.isNotEmpty) {
          out
            ..writeln('**Evidence:** Recorded by the user on '
                '${recordedAt.length >= 16 ? recordedAt.substring(0, 16).replaceFirst("T", " ") : recordedAt}.')
            ..writeln();
        }
      }
    }

    if (minedDecisions.isNotEmpty) {
      out
        ..writeln('## Decisions already visible in the code')
        ..writeln()
        ..writeln('Found by scanning the project. Each one cites the file that proves it.')
        ..writeln();

      for (int i = 0; i < minedDecisions.length; i++) {
        final decision = minedDecisions[i];
        final highlight = decision['highlight']?.toString() ?? 'Decision';
        final chosen = decision['chosenOption']?.toString() ?? '';
        final explanation = decision['explanation']?.toString() ?? '';

        out
          ..writeln('### ${i + 1}. $highlight${chosen.isEmpty ? '' : ' — $chosen'}')
          ..writeln();
        if (explanation.isNotEmpty) out..writeln(explanation)..writeln();

        final evidence = (decision['evidence'] as List?) ?? const [];
        if (evidence.isNotEmpty) {
          out.writeln('**Evidence:**');
          out.writeln();
          for (final item in evidence) {
            if (item is! Map) continue;
            final title = item['title']?.toString() ?? '';
            final desc = item['desc']?.toString() ?? '';
            out.writeln('- `$title` — $desc');
          }
          out.writeln();
        }
      }
    }

    // Project facts (auto-generated codebase stats) are deliberately excluded
    // from memory.md to keep it strictly for user-recorded decisions.

    if (recordedDecisions.isEmpty && minedDecisions.isEmpty) {
      out
        ..writeln('No decisions have been recorded for this project yet.')
        ..writeln();
    }

    // Deliberately carries no generation timestamp: a value that changes every
    // minute would rewrite this file constantly, and every rewrite would show
    // up as project activity in the next scan.
    out
      ..writeln('---')
      ..writeln()
      ..writeln('Generated by Kravinn from live project telemetry. '
          'Do not edit by hand — this file is rewritten automatically.');

    return out.toString();
  }
}
