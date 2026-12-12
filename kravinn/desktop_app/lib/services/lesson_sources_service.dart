import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../security/audit_log.dart';
import 'agent_memory_service.dart';
import 'decision_models.dart' show SecretRedactor;

/// The one path by which file contents may leave the desktop.
///
/// Kravinn's promise is that a paired phone sees metadata — names, counts,
/// history — and never code. Lessons are the exception, and an opt-in one:
/// to explain the code the agents wrote, the model has to read it. So the
/// user turns this on, here, on the machine the files live on. It is off on
/// every install until they do.
///
/// Even on, what leaves is bounded: only source files, only up to a size, a
/// bounded number per request, and every one of them run through the same
/// redactor that scrubs pasted keys out of prompts. A lesson may ask for the
/// recently changed files or walk the whole codebase a batch at a time,
/// skipping what earlier lessons already covered; either way the same limits
/// hold and anything else in the folder stays where it is.
class LessonSourcesService {
  LessonSourcesService._();

  static const String _storeName = 'lesson_sources.json';

  /// Files changed longer ago than this are not lesson material.
  static const Duration recentWindow = Duration(days: 7);

  /// The most a single file may be. Larger files are the ones least likely
  /// to be one clear idea, and the most likely to be generated.
  static const int maxFileBytes = 40 * 1024;

  /// The most the whole response may carry.
  static const int maxTotalBytes = 300 * 1024;
  static const int maxFiles = 25;

  /// Source, not assets or data: what a lesson can be about.
  static const Set<String> _sourceExtensions = {
    'dart', 'ts', 'tsx', 'js', 'jsx', 'mjs', 'py', 'rs', 'go', 'java', 'kt',
    'swift', 'rb', 'php', 'cs', 'c', 'h', 'cpp', 'hpp', 'css', 'scss', 'html',
    'sql', 'sh',
  };

  static const Set<String> _ignoredDirectories = {
    'node_modules', '.git', 'build', '.dart_tool', 'dist', '.next', 'out',
    'vendor', '__pycache__', '.venv', 'venv', 'target', '.gradle', 'pods',
    'coverage', '.idea', '.vscode', 'ephemeral', '.kravinn',
  };

  /// Names that hold credentials by convention, whatever their extension.
  static const Set<String> _neverShared = {
    '.env', '.env.local', '.env.production', 'secrets.json', 'credentials.json',
    'service-account.json', 'firebase_options.dart', 'google-services.json',
    'googleservice-info.plist', 'id_rsa', 'id_ed25519',
  };

  @visibleForTesting
  static String? storeDirectoryOverride;

  // --- The switch --------------------------------------------------------------

  static Directory _storeDirectory() {
    final override = storeDirectoryOverride;
    if (override != null) {
      final dir = Directory(override);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return dir;
    }
    final env = Platform.environment;
    final home = env['APPDATA'] ?? env['USERPROFILE'] ?? env['HOME'] ?? '.';
    final dir = Directory('$home${Platform.pathSeparator}.kravinn');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static File _storeFile() =>
      File('${_storeDirectory().path}${Platform.pathSeparator}$_storeName');

  /// Whether the user has allowed source files to be read for lessons.
  /// False until they say otherwise; false again if the record is unreadable.
  static bool isEnabled() {
    try {
      final file = _storeFile();
      if (!file.existsSync()) return false;
      final decoded = jsonDecode(file.readAsStringSync());
      return decoded is Map && decoded['enabled'] == true;
    } catch (_) {
      return false;
    }
  }

  static void setEnabled(bool enabled) {
    try {
      _storeFile().writeAsStringSync(jsonEncode({
        'enabled': enabled,
        'changedAt': DateTime.now().toIso8601String(),
      }));
    } catch (e) {
      debugPrint('Kravinn: could not save the lesson sources switch: $e');
    }
    AuditLog.instance.record(
      AuditEvent.settingChanged,
      enabled
          ? 'Sharing source files for lessons was turned on'
          : 'Sharing source files for lessons was turned off',
    );
  }

  // --- The files -----------------------------------------------------------------

  /// Source files under [projectPath], bounded and scrubbed. Empty when the
  /// switch is off.
  ///
  /// With [recentOnly], only files changed inside [recentWindow], newest
  /// first. Otherwise the whole codebase in path order — a stable walk, so a
  /// series of lessons covers it without repeating — minus [exclude], the
  /// paths earlier lessons already taught.
  static Future<Map<String, dynamic>> collect(
    String projectPath, {
    bool recentOnly = true,
    Set<String> exclude = const {},
  }) async {
    if (!isEnabled()) {
      return {'status': 'source_export_off', 'files': const []};
    }

    final root = Directory(projectPath);
    if (!await root.exists()) {
      return {'status': 'no_project', 'files': const []};
    }

    final cutoff = DateTime.now().subtract(recentWindow);
    final candidates = <({String rel, File file, DateTime modified, int size})>[];

    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;

      final rel = entity.path
          .substring(projectPath.length)
          .replaceAll('\\', '/')
          .replaceFirst(RegExp(r'^/+'), '');
      final segments = rel.split('/');
      if (segments.any((s) => _ignoredDirectories.contains(s.toLowerCase()))) continue;

      final name = segments.last.toLowerCase();
      if (_neverShared.contains(name)) continue;
      if (AgentMemoryService.isManagedProjectFile(rel)) continue;

      final extension = name.contains('.') ? name.split('.').last : '';
      if (!_sourceExtensions.contains(extension)) continue;

      FileStat stat;
      try {
        stat = await entity.stat();
      } catch (_) {
        continue;
      }
      if (recentOnly && stat.modified.isBefore(cutoff)) continue;
      if (stat.size > maxFileBytes || stat.size == 0) continue;
      if (exclude.contains(rel)) continue;

      candidates.add((rel: rel, file: entity, modified: stat.modified, size: stat.size));
    }

    if (recentOnly) {
      candidates.sort((a, b) => b.modified.compareTo(a.modified));
    } else {
      candidates.sort((a, b) => a.rel.compareTo(b.rel));
    }

    final files = <Map<String, dynamic>>[];
    var total = 0;
    var truncated = false;

    for (final c in candidates) {
      if (files.length >= maxFiles || total + c.size > maxTotalBytes) {
        truncated = true;
        break;
      }
      String content;
      try {
        content = await c.file.readAsString();
      } catch (_) {
        continue;
      }
      // The same scrub that keeps pasted keys out of captured prompts.
      content = SecretRedactor.scrub(content);
      total += c.size;
      files.add({
        'path': c.rel,
        'modified': c.modified.toIso8601String(),
        'size': c.size,
        'content': content,
      });
    }

    AuditLog.instance.record(
      AuditEvent.exportFiltered,
      'Served ${files.length} source files for a lesson',
    );

    return {
      'status': 'ok',
      'scope': recentOnly ? 'recent' : 'all',
      'window': recentOnly ? recentWindow.inDays : null,
      'truncated': truncated,
      // How many eligible files were left after this batch, so the phone can
      // say how far through the codebase the lessons have got.
      'remaining': candidates.length - files.length,
      'files': files,
    };
  }
}
