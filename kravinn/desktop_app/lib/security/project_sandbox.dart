import 'dart:io';

import 'security_config.dart';

/// Confines every filesystem read to the folder the user actually chose.
///
/// A project being scanned is untrusted input. It can contain symlinks,
/// Windows junctions, `..` sequences and UNC paths that point at SSH keys,
/// browser profiles or another client's repository. Without a boundary check,
/// "scan this folder" quietly becomes "read anything this user can read".
///
/// Every path is resolved to its real location and then proven to sit inside
/// the approved root before it is opened.
class ProjectSandbox {
  /// The approved root, already canonical.
  final String root;

  ProjectSandbox._(this.root);

  /// Establishes a sandbox for [selectedPath].
  ///
  /// Throws if the folder does not exist, so a mistyped or vanished path can
  /// never widen into a broader read.
  static ProjectSandbox forProject(String selectedPath) {
    final directory = Directory(selectedPath);
    if (!directory.existsSync()) {
      throw SandboxViolation('Project folder does not exist: $selectedPath');
    }
    return ProjectSandbox._(_canonical(directory.resolveSymbolicLinksSync()));
  }

  /// Directories that are never scanned even when they sit inside the root.
  ///
  /// These hold credentials rather than project code, so there is no reading
  /// them "just in case" — the value is zero and the exposure is total.
  static const Set<String> forbiddenNames = {
    '.ssh',
    '.gnupg',
    '.aws',
    '.azure',
    '.kube',
    '.docker',
    '.npmrc',
    '.pypirc',
    '.netrc',
    'id_rsa',
    'id_ed25519',
    'credentials',
    'secrets',
  };

  /// Whether [candidate] may be read.
  ///
  /// Resolves links first: the check has to be on where a path really lands,
  /// not on how it is spelled.
  bool allows(String candidate) {
    try {
      return _resolveInside(candidate) != null;
    } catch (_) {
      return false;
    }
  }

  /// Resolves [candidate] and returns it, or throws if it escapes the root.
  String resolve(String candidate) {
    final resolved = _resolveInside(candidate);
    if (resolved == null) {
      // The message deliberately omits where the path pointed: telling a
      // caller "that resolved to C:\Users\me\.ssh" is itself a disclosure.
      throw const SandboxViolation('Path is outside the approved project folder.');
    }
    return resolved;
  }

  String? _resolveInside(String candidate) {
    if (candidate.isEmpty) return null;

    // UNC and device paths reach other machines and raw volumes; neither can
    // be part of a local project folder.
    final normalisedSeparators = candidate.replaceAll('\\', '/');
    if (normalisedSeparators.startsWith('//') ||
        normalisedSeparators.startsWith(r'\\') ||
        candidate.startsWith(r'\\?\') ||
        candidate.startsWith(r'\\.\')) {
      return null;
    }

    final entity = FileSystemEntity.typeSync(candidate, followLinks: false);
    if (entity == FileSystemEntityType.notFound) return null;

    final isLink = entity == FileSystemEntityType.link;
    if (isLink && !SecurityConfig.current.followSymlinks) return null;

    String real;
    try {
      // resolveSymbolicLinks collapses `..`, junctions and reparse points, so
      // the comparison below is against the true destination.
      real = _canonical(File(candidate).resolveSymbolicLinksSync());
    } catch (_) {
      try {
        real = _canonical(Directory(candidate).resolveSymbolicLinksSync());
      } catch (_) {
        return null;
      }
    }

    if (!_isInsideRoot(real)) return null;
    if (_hasForbiddenSegment(real)) return null;

    return real;
  }

  bool _isInsideRoot(String resolved) {
    if (resolved == root) return true;
    // The separator matters: `/projects/app-secrets` must not pass a check
    // against the root `/projects/app`.
    return resolved.startsWith('$root${Platform.pathSeparator}');
  }

  bool _hasForbiddenSegment(String resolved) {
    final relative = resolved.length > root.length
        ? resolved.substring(root.length)
        : '';
    for (final segment in relative.split(RegExp(r'[/\\]'))) {
      if (segment.isEmpty) continue;
      if (forbiddenNames.contains(segment.toLowerCase())) return true;
    }
    return false;
  }

  /// Case-folded on Windows, where two spellings name the same file.
  static String _canonical(String path) {
    var value = path;
    while (value.length > 1 && value.endsWith(Platform.pathSeparator)) {
      value = value.substring(0, value.length - 1);
    }
    return Platform.isWindows ? value.toLowerCase() : value;
  }
}

class SandboxViolation implements Exception {
  final String message;
  const SandboxViolation(this.message);

  @override
  String toString() => message;
}
