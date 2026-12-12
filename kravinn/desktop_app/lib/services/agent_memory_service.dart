import 'dart:convert';
import 'dart:io';

import 'project_data_store.dart';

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
  static const String _recordedFileName = 'recorded_decisions.json';

  /// True for a file Kravinn writes into the project itself.
  ///
  /// The scanner uses this to keep our own output out of the project's recent
  /// activity — otherwise every scan reports Kravinn's files as the newest
  /// thing the user changed, and buries their real work.
  ///
  /// Only `.kravinn/`, and only because a project scanned by an older build
  /// still has that folder in it. Kravinn writes nothing inside a project now —
  /// its files live in its own settings directory — so this is here to keep a
  /// leftover folder out of the recent-activity list, not to hide new writes.
  ///
  /// It also used to cover AGENTS.md, CLAUDE.md, GEMINI.md and .cursor/rules,
  /// because Kravinn wrote those; it no longer does, so those files belong to
  /// whoever did write them and an edit to one is the user's own activity.
  static bool isManagedProjectFile(String relativePath) {
    final path = relativePath
        .replaceAll(Platform.pathSeparator, '/')
        .replaceFirst(RegExp(r'^/+'), '');
    return path.startsWith('.kravinn/');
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
      final file = ProjectDataStore.migratedFile(projectPath, _recordedFileName);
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
      final file = ProjectDataStore.migratedFile(projectPath, _recordedFileName);
      await file.parent.create(recursive: true);
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(decisions));
    } catch (e) {
      debugPrint('Kravinn: could not write recorded decisions: $e');
    }
  }

  // --- Publishing ------------------------------------------------------------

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
}
