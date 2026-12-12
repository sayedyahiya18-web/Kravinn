import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Where Kravinn keeps what it works out about a project.
///
/// Outside the project. Kravinn used to write a `.kravinn/` folder into every
/// folder it scanned — decisions, the deployment record, recorded decisions —
/// on the reasoning that notes about a project belong beside the project and
/// get backed up with it. That reasoning was sound, but it made one sentence
/// impossible to say: that Kravinn only reads. It appeared in `git status`, and
/// got committed by anyone who did not notice.
///
/// So each project now has a folder of its own under the app's own settings
/// directory, keyed by a hash of its path. Kravinn writes nothing inside a
/// folder you point it at.
///
/// Anything already in a project's `.kravinn/` is migrated on first read and
/// then left alone — it is the user's file, and deleting it is not this class's
/// decision to make.
class ProjectDataStore {
  const ProjectDataStore._();

  /// Overrides the settings directory. Tests set this so they never touch the
  /// real one; a run that did left a live install pointing at a fake project.
  static String? storeDirectoryOverride;

  /// A stable, filesystem-safe name for a project path.
  ///
  /// The same derivation as the telemetry project key: lower-cased, separators
  /// normalised, trailing slash dropped, then hashed. Two paths that differ
  /// only in case or slash direction are the same project.
  static String keyFor(String projectPath) {
    final normalised = projectPath
        .replaceAll(r'\', '/')
        .replaceAll(RegExp(r'/+$'), '')
        .toLowerCase();
    return sha256.convert(utf8.encode(normalised)).toString().substring(0, 16);
  }

  /// The directory holding this project's files, created if needed.
  static Directory directoryFor(String projectPath) {
    final root = storeDirectoryOverride ?? _defaultRoot();
    final dir = Directory('$root${Platform.pathSeparator}projects'
        '${Platform.pathSeparator}${keyFor(projectPath)}');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  /// The full path of one of this project's files.
  static String pathFor(String projectPath, String fileName) =>
      '${directoryFor(projectPath).path}${Platform.pathSeparator}$fileName';

  /// The file, after moving any copy that still sits inside the project.
  ///
  /// Called instead of constructing the File directly, so an install that
  /// predates this class keeps its decisions and its recorded instructions.
  static File migratedFile(String projectPath, String fileName) {
    final target = File(pathFor(projectPath, fileName));
    if (target.existsSync()) return target;

    final legacy = File('$projectPath${Platform.pathSeparator}.kravinn'
        '${Platform.pathSeparator}$fileName');
    if (!legacy.existsSync()) return target;

    try {
      target.writeAsStringSync(legacy.readAsStringSync());
      debugPrint('Kravinn: moved $fileName out of the project to ${target.path}');
    } catch (e) {
      // A failed migration costs the history, not the run.
      debugPrint('Kravinn: could not migrate $fileName: $e');
    }
    return target;
  }

  static String _defaultRoot() {
    final env = Platform.environment;
    final home = env['APPDATA'] ?? env['USERPROFILE'] ?? env['HOME'] ?? '.';
    final dir = Directory('$home${Platform.pathSeparator}.kravinn');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir.path;
  }
}
