import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'decision_engine.dart' show ProjectSignals;

/// A senior developer's read of the connected project.
///
/// This is the agent the phone deploys. It reviews the repository the desktop
/// already scanned and reports what a senior developer would raise in a
/// walkthrough: where the code has outgrown its shape, what is untested, what
/// the build depends on that nobody imports, and what a new joiner would be
/// unable to run.
///
/// Every finding names the files, counts or commits it was drawn from, so a
/// claim can be checked against the repository instead of taken on trust. A
/// check the project cannot supply evidence for produces nothing — a short
/// review is a truthful one, and there is no filler anywhere in this file.
class SeniorReviewService {
  static const String agentName = 'Senior Developer Review Agent';
  static const String agentRole = 'Senior Developer';
  static const String reviewEngine = 'Kravinn Static Review Engine';
  static const int schemaVersion = 1;

  static const String severityCritical = 'CRITICAL';
  static const String severityHigh = 'HIGH';
  static const String severityMedium = 'MEDIUM';
  static const String severityLow = 'LOW';

  /// The most findings a single report carries. The checks below are bounded
  /// well under this; the cap exists so a pathological project cannot inflate
  /// the response served to the phone.
  static const int _maxFindings = 18;

  /// What each severity costs the overall score.
  static const Map<String, int> _severityWeight = {
    severityCritical: 20,
    severityHigh: 11,
    severityMedium: 5,
    severityLow: 2,
  };

  static const Map<String, int> _severityRank = {
    severityCritical: 0,
    severityHigh: 1,
    severityMedium: 2,
    severityLow: 3,
  };

  /// Packages that are legitimately absent from a manifest: language builtins,
  /// the SDK itself, and the Node standard library.
  static const Set<String> _implicitPackages = {
    'flutter', 'flutter_test', 'flutter_localizations', 'sky_engine',
    'fs', 'path', 'os', 'http', 'https', 'url', 'util', 'events', 'stream',
    'crypto', 'child_process', 'net', 'zlib', 'buffer', 'assert', 'querystring',
    'readline', 'string_decoder', 'timers', 'tls', 'dns', 'cluster', 'process',
    'worker_threads', 'perf_hooks', 'node',
  };

  /// Build-time packages that are expected never to appear in an import.
  static const Set<String> _buildOnlyPackages = {
    'flutter_lints', 'lints', 'build_runner', 'json_serializable',
    'eslint', 'prettier', 'typescript', 'tailwindcss', 'postcss', 'autoprefixer',
    'vite', 'webpack', 'babel', 'rollup', 'esbuild', 'nodemon', 'ts-node',
    'jest', 'vitest', 'mocha', 'chai', 'black', 'ruff', 'flake8', 'mypy',
    'cupertino_icons', 'flutter_launcher_icons', 'msix', 'concurrently',
  };

  /// Directories no review should walk into.
  static const Set<String> _ignoredDirectories = {
    'node_modules', '.git', 'build', '.dart_tool', 'dist', '.next', 'out',
    'vendor', '__pycache__', '.venv', 'venv', 'target', '.gradle', 'pods',
    'coverage', '.idea', '.vscode', 'ephemeral', '.kravinn',
  };

  /// Reviews [signals] and returns the report the phone renders.
  ///
  /// [todos], [hardcodedHosts], [configVarNames] and [filesByExtension] come
  /// from the single source pass the scanner already made, so reviewing costs
  /// no extra reads of the project's code.
  static Map<String, dynamic> buildReview({
    required ProjectSignals signals,
    required int totalFiles,
    required int totalLinesOfCode,
    required int totalSizeInBytes,
    required List<String> todos,
    required Set<String> hardcodedHosts,
    required Set<String> configVarNames,
    required Map<String, int> filesByExtension,
    Set<String> selfPackageNames = const {},
  }) {
    final startedAt = DateTime.now();

    final layout = _shallowFileIndex(signals.projectPath);
    final raised = <Map<String, dynamic>>[];
    final strengths = <Map<String, dynamic>>[];

    final testFiles = signals.testFiles.toSet();
    final sourceFiles = signals.locByFile.keys.toList();
    final productionFiles =
        sourceFiles.where((f) => !testFiles.contains(f)).toList();
    final reviewedLines =
        signals.locByFile.values.fold<int>(0, (sum, n) => sum + n);

    _reviewFileSize(signals, productionFiles, reviewedLines, raised);
    _reviewLayout(signals, raised, strengths);
    _reviewTesting(testFiles, productionFiles, raised, strengths);
    _reviewVersionControl(signals, layout, raised, strengths);
    _reviewDependencies(
        signals, layout, selfPackageNames, sourceFiles, raised, strengths);
    _reviewConfiguration(
        hardcodedHosts, configVarNames, layout, raised, strengths);
    _reviewToolingAndDocs(signals, layout, raised, strengths);
    _reviewDebtMarkers(todos, raised);

    raised.sort((a, b) {
      final bySeverity = _rank(a['severity']).compareTo(_rank(b['severity']));
      if (bySeverity != 0) return bySeverity;
      return (b['confidence'] as double).compareTo(a['confidence'] as double);
    });

    final findings = raised.take(_maxFindings).toList();

    final counts = <String, int>{
      'critical': 0,
      'high': 0,
      'medium': 0,
      'low': 0,
    };
    for (final finding in findings) {
      final key = (finding['severity'] as String).toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
    }

    final score = _score(findings);

    return {
      'schemaVersion': schemaVersion,
      'status': 'ready',
      'generatedAt': startedAt.toIso8601String(),
      'reviewDurationMs': DateTime.now().difference(startedAt).inMilliseconds,
      'agentName': agentName,
      'agentRole': agentRole,
      'engine': reviewEngine,
      'scope': _scope(
        signals: signals,
        totalFiles: totalFiles,
        totalLinesOfCode: totalLinesOfCode,
        totalSizeInBytes: totalSizeInBytes,
        sourceFiles: sourceFiles,
        reviewedLines: reviewedLines,
        filesByExtension: filesByExtension,
      ),
      'verdict': _verdict(signals, findings, counts, score),
      'severityCounts': counts,
      'findings': findings,
      'strengths': strengths,
      'actionPlan': _actionPlan(findings),
      'metrics': _metrics(
        signals: signals,
        totalFiles: totalFiles,
        totalLinesOfCode: totalLinesOfCode,
        sourceFiles: sourceFiles,
        productionFiles: productionFiles,
        testFiles: testFiles,
        reviewedLines: reviewedLines,
        todos: todos,
      ),
    };
  }

  /// The report shown before anything is deployed.
  ///
  /// Deliberately empty of findings: nothing has been reviewed yet, so there is
  /// nothing to say about the project.
  static Map<String, dynamic> idleReview() => {
        'schemaVersion': schemaVersion,
        'status': 'not_deployed',
        'agentName': agentName,
        'agentRole': agentRole,
        'engine': reviewEngine,
        'findings': const <Map<String, dynamic>>[],
        'strengths': const <Map<String, dynamic>>[],
        'actionPlan': const <Map<String, dynamic>>[],
        'metrics': const <Map<String, dynamic>>[],
        'severityCounts': const {
          'critical': 0,
          'high': 0,
          'medium': 0,
          'low': 0,
        },
      };

  // --- Code health -----------------------------------------------------------

  /// Files that have grown past what one person can hold in their head.
  static void _reviewFileSize(
    ProjectSignals signals,
    List<String> productionFiles,
    int reviewedLines,
    List<Map<String, dynamic>> findings,
  ) {
    if (productionFiles.isEmpty) return;

    final ranked = productionFiles.toList()
      ..sort((a, b) =>
          (signals.locByFile[b] ?? 0).compareTo(signals.locByFile[a] ?? 0));

    final largest = ranked.first;
    final largestLines = signals.locByFile[largest] ?? 0;

    final over1200 =
        ranked.where((f) => (signals.locByFile[f] ?? 0) >= 1200).toList();
    final over600 =
        ranked.where((f) => (signals.locByFile[f] ?? 0) >= 600).toList();

    if (over1200.isNotEmpty) {
      final severity = largestLines >= 3000 ? severityCritical : severityHigh;
      findings.add(_finding(
        id: 'code-health-file-size',
        area: 'Code health',
        severity: severity,
        title: 'Source files have grown past reviewable size',
        observation:
            '${_count(over1200.length, 'file')} here ${_verb(over1200.length)} '
            '1,200 lines or longer. The largest, $largest, is '
            '${_thousands(largestLines)} lines.',
        impact:
            'A file this size cannot be reviewed properly in a pull request, it '
            'collides on almost every branch, and no test can exercise one part '
            'of it without loading all of it. Changes here carry risk that never '
            'shows up in the diff.',
        recommendation:
            'Split $largest along its own seams, one responsibility per file, '
            'starting with the parts that change most often. Put each extracted '
            'piece behind its own test before the next feature lands on top of it.',
        evidence: over1200
            .take(5)
            .map((f) => '$f — ${_thousands(signals.locByFile[f] ?? 0)} lines')
            .toList(),
        confidence: 1.0,
      ));
    } else if (over600.length >= 3) {
      findings.add(_finding(
        id: 'code-health-file-size',
        area: 'Code health',
        severity: severityMedium,
        title: 'Several files are nearing the size where review breaks down',
        observation:
            '${_count(over600.length, 'file')} sit between 600 and 1,200 lines. '
            'The largest is $largest at ${_thousands(largestLines)} lines.',
        impact:
            'Nothing is broken yet, but files at this size are where merge '
            'conflicts and untested branches start to accumulate.',
        recommendation:
            'Agree a ceiling and split these before they cross it, rather than '
            'after.',
        evidence: over600
            .take(5)
            .map((f) => '$f — ${_thousands(signals.locByFile[f] ?? 0)} lines')
            .toList(),
        confidence: 0.9,
      ));
    }

    // One file carrying a large share of the codebase is a structural fact
    // separate from its absolute size.
    if (reviewedLines >= 2000 && largestLines / reviewedLines >= 0.20) {
      final share = ((largestLines / reviewedLines) * 100).round();
      findings.add(_finding(
        id: 'architecture-concentration',
        area: 'Architecture',
        severity: share >= 40 ? severityHigh : severityMedium,
        title: 'One file carries a disproportionate share of the codebase',
        observation:
            '$largest holds ${_thousands(largestLines)} of the '
            '${_thousands(reviewedLines)} lines read — $share per cent of the '
            'source in this project.',
        impact:
            'The project has a single point of change. Two people cannot work in '
            'it at once without conflict, and its blast radius covers most of the '
            'product.',
        recommendation:
            'Treat $share per cent in one file as the architecture problem it is: '
            'name the distinct concerns inside it and give each one a module with '
            'its own boundary.',
        evidence: [
          '$largest — ${_thousands(largestLines)} lines',
          'All source read — ${_thousands(reviewedLines)} lines across '
              '${signals.locByFile.length} files',
        ],
        confidence: 1.0,
      ));
    }
  }

  /// How the folders are holding up as the file count grows.
  static void _reviewLayout(
    ProjectSignals signals,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> strengths,
  ) {
    if (signals.filesByFolder.isEmpty) return;

    final crowded = signals.filesByFolder.entries
        .where((e) => e.value.length >= 25)
        .toList()
      ..sort((a, b) => b.value.length.compareTo(a.value.length));

    if (crowded.isNotEmpty) {
      final worst = crowded.first;
      findings.add(_finding(
        id: 'architecture-flat-folder',
        area: 'Architecture',
        severity: worst.value.length >= 50 ? severityHigh : severityMedium,
        title: 'A folder is being used as a bucket',
        observation:
            '${worst.key} holds ${_count(worst.value.length, 'source file')} with '
            'no further grouping.',
        impact:
            'A flat folder stops describing the system once it passes about two '
            'dozen files. Nobody can find anything by looking, and there is no '
            'obvious place to put the next file.',
        recommendation:
            'Group the contents of ${worst.key} by feature or by layer, so the '
            'folder names carry the same information the code does.',
        evidence: crowded
            .take(4)
            .map((e) => '${e.key} — ${_count(e.value.length, 'file')}')
            .toList(),
        confidence: 0.85,
      ));
    } else if (signals.filesByFolder.length >= 4) {
      strengths.add(_strength(
        area: 'Architecture',
        title: 'The layout still describes the system',
        detail:
            '${_count(signals.locByFile.length, 'source file')} spread across '
            '${_count(signals.filesByFolder.length, 'folder')}, and no folder has '
            'become a dumping ground.',
      ));
    }
  }

  // --- Testing ---------------------------------------------------------------

  static void _reviewTesting(
    Set<String> testFiles,
    List<String> productionFiles,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> strengths,
  ) {
    // Below a handful of files there is nothing meaningful to say about a test
    // ratio, and saying it anyway would be noise.
    if (productionFiles.length < 5) return;

    if (testFiles.isEmpty) {
      findings.add(_finding(
        id: 'testing-absent',
        area: 'Testing',
        severity: severityCritical,
        title: 'The project has no automated tests',
        observation:
            'No test file was found among the '
            '${_count(productionFiles.length, 'source file')} read.',
        impact:
            'Every change is verified by hand, so regressions are found by users '
            'rather than by the build. There is also no safe way to refactor: any '
            'restructuring becomes a rewrite with no net underneath it.',
        recommendation:
            'Start with the code that would hurt most if it broke and test that '
            'first, rather than aiming for coverage across the board.',
        evidence: [
          'Source files read — ${productionFiles.length}',
          'Test files found — 0',
        ],
        confidence: 1.0,
      ));
      return;
    }

    final ratio = testFiles.length / productionFiles.length;
    final percent = (ratio * 100).round();

    if (ratio < 0.15) {
      findings.add(_finding(
        id: 'testing-thin',
        area: 'Testing',
        severity: ratio < 0.05 ? severityHigh : severityMedium,
        title: 'The test suite covers a small fraction of the code',
        observation:
            '${_count(testFiles.length, 'test file')} '
            '${_verb(testFiles.length, singular: 'sits', plural: 'sit')} against '
            '${_count(productionFiles.length, 'source file')} — a ratio of '
            '$percent per cent.',
        impact:
            'A suite this thin passes on almost any change, so a green build says '
            'very little. It gives the confidence of having tests without the '
            'protection.',
        recommendation:
            'Work out which modules the tests actually reach today, then close the '
            'largest gap first — usually the file that changes most often.',
        evidence: [
          ...testFiles.take(4),
          'Ratio — ${testFiles.length} test to '
              '${productionFiles.length} source',
        ],
        confidence: 0.9,
      ));
    } else {
      strengths.add(_strength(
        area: 'Testing',
        title: 'The project has a real test suite',
        detail:
            '${_count(testFiles.length, 'test file')} against '
            '${_count(productionFiles.length, 'source file')} — $percent per cent.',
      ));
    }
  }

  // --- Version control -------------------------------------------------------

  static void _reviewVersionControl(
    ProjectSignals signals,
    Set<String> layout,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> strengths,
  ) {
    final hasGit = signals.insideGitRepo || signals.gitInfo['hasGit'] == true;

    if (!hasGit) {
      findings.add(_finding(
        id: 'vcs-absent',
        area: 'Version control',
        severity: severityCritical,
        title: 'The project is not under version control',
        observation: 'No git repository was found for this folder.',
        impact:
            'There is no history to bisect, no way to review a change before it '
            'lands, and nothing to roll back to. One bad save is unrecoverable.',
        recommendation:
            'Initialise a repository and make the first commit before any further '
            'work — including a .gitignore, so build output and credentials never '
            'enter the history.',
        evidence: const ['git repository — not found'],
        confidence: 1.0,
      ));
      return;
    }

    final branch = signals.gitInfo['branch']?.toString() ?? '';
    final uncommitted = _asInt(signals.gitInfo['uncommittedCount']);
    final commits = signals.gitCommits;

    if (!layout.contains('.gitignore')) {
      findings.add(_finding(
        id: 'vcs-no-gitignore',
        area: 'Version control',
        severity: severityHigh,
        title: 'The repository has no .gitignore',
        observation: 'No .gitignore was found at the root of the repository.',
        impact:
            'Build output, dependency folders and local configuration end up '
            'committed. Once a credential file is in the history, removing it '
            'means rewriting every commit after it.',
        recommendation:
            'Add a .gitignore covering build directories, dependency folders and '
            'local environment files before the next commit.',
        evidence: const ['.gitignore — not found at the project root'],
        confidence: 0.95,
      ));
    }

    if (uncommitted >= 40) {
      findings.add(_finding(
        id: 'vcs-uncommitted',
        area: 'Version control',
        severity: uncommitted >= 120 ? severityHigh : severityMedium,
        title: 'A large amount of work is sitting uncommitted',
        observation:
            '${_count(uncommitted, 'file')} differ from the last commit'
            '${branch.isEmpty ? '' : ' on $branch'}.',
        impact:
            'Work this far ahead of the history cannot be reviewed, cannot be '
            'reverted piece by piece, and exists on exactly one machine.',
        recommendation:
            'Commit in coherent slices now rather than as one large drop, so each '
            'piece stays reviewable and revertible on its own.',
        evidence: [
          'Uncommitted files — $uncommitted',
          if (branch.isNotEmpty) 'Branch — $branch',
        ],
        confidence: 1.0,
      ));
    } else if (signals.gitInfo['isClean'] == true && commits.isNotEmpty) {
      strengths.add(_strength(
        area: 'Version control',
        title: 'The working tree is clean',
        detail:
            'Everything on disk matches the last of '
            '${_count(commits.length, 'recorded commit')}'
            '${branch.isEmpty ? '' : ' on $branch'}.',
      ));
    }

    // Commit messages are the only durable record of why a change was made.
    if (commits.length >= 8) {
      final generic = RegExp(
        r'^\s*(update[sd]?|fix(ed|es)?|wip|changes?|edit|temp|test|stuff|misc|final|commit|asdf|\.+)\s*$',
        caseSensitive: false,
      );
      final weak = commits.where((c) {
        final message = c['message']?.toString().trim() ?? '';
        return message.length < 12 || generic.hasMatch(message);
      }).toList();

      if (weak.length / commits.length >= 0.3) {
        final percent = ((weak.length / commits.length) * 100).round();
        findings.add(_finding(
          id: 'vcs-commit-messages',
          area: 'Version control',
          severity: severityLow,
          title: 'Commit messages do not explain the changes',
          observation:
              '${weak.length} of the last ${commits.length} commits — $percent per '
              'cent — carry a message too short or too generic to say what changed.',
          impact:
              'The history stops being usable for finding out why something is the '
              'way it is, which is the question it exists to answer.',
          recommendation:
              'Write the subject line as what the change does and why, so a later '
              'reader can decide whether to keep it without reading the diff.',
          evidence: weak
              .take(4)
              .map((c) => '${c['hash']?.toString() ?? 'commit'} — '
                  '"${c['message']?.toString().trim() ?? ''}"')
              .toList(),
          confidence: 0.8,
        ));
      }
    }
  }

  // --- Dependencies ----------------------------------------------------------

  static void _reviewDependencies(
    ProjectSignals signals,
    Set<String> layout,
    Set<String> selfPackageNames,
    List<String> sourceFiles,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> strengths,
  ) {
    if (signals.dependencies.isEmpty && signals.imports.isEmpty) return;

    final declared = signals.dependencies.keys.toSet();
    final imported = signals.imports.keys.toSet();
    final localNames = _localImportNames(signals, sourceFiles);
    final budgetReached = signals.locByFile.length >= 600;

    final undeclared = imported
        .where((p) =>
            !declared.contains(p) &&
            p != signals.projectName.toLowerCase() &&
            !selfPackageNames.contains(p) &&
            !localNames.contains(p) &&
            !_implicitPackages.contains(p) &&
            !p.startsWith('dart'))
        .toList()
      ..sort();

    if (undeclared.isNotEmpty) {
      findings.add(_finding(
        id: 'dependency-undeclared',
        area: 'Dependencies',
        severity: severityHigh,
        title: 'Code imports packages that no manifest declares',
        observation:
            '${_count(undeclared.length, 'package')} '
            '${_verb(undeclared.length, singular: 'is', plural: 'are')} imported by '
            'source files here but ${_verb(undeclared.length, singular: 'does', plural: 'do')} '
            'not appear in any dependency manifest found during the scan.',
        impact:
            'The project builds on this machine because the package is already '
            'installed. On a clean checkout or a build server it will not resolve, '
            'and the failure surfaces at the worst moment.',
        recommendation:
            'Add each one to the manifest with an explicit version, or drop the '
            'import if it was left behind by a change that has since been reverted.',
        evidence: undeclared
            .take(6)
            .map((p) => '$p — imported by '
                '${_count(signals.imports[p]?.length ?? 0, 'file')}, first in '
                '${signals.imports[p]?.first ?? 'source'}')
            .toList(),
        confidence: 0.7,
      ));
    }

    final unused = declared
        .where((d) =>
            !imported.contains(d) &&
            !_buildOnlyPackages.contains(d) &&
            !d.startsWith('@types/'))
        .toList()
      ..sort();

    if (unused.length >= 3) {
      findings.add(_finding(
        id: 'dependency-unused',
        area: 'Dependencies',
        severity: unused.length >= 10 ? severityMedium : severityLow,
        title: 'Declared dependencies are never imported',
        observation:
            '${_count(unused.length, 'declared package')} '
            '${_verb(unused.length, singular: 'was', plural: 'were')} not imported '
            'by any of the ${signals.locByFile.length} source files read'
            '${budgetReached ? ', and the read stopped at its 600-file budget' : ''}.',
        impact:
            'An unused dependency still has to be resolved, still enlarges the '
            'build, and still has to be patched when an advisory lands against it. '
            'Each one is maintenance nobody is getting value from.',
        recommendation:
            'Confirm which of these are build-time only, and drop the rest from '
            'the manifest.',
        evidence: unused
            .take(8)
            .map((d) => signals.dependencies[d]?.isNotEmpty == true
                ? '$d ${signals.dependencies[d]}'
                : d)
            .toList(),
        confidence: budgetReached ? 0.55 : 0.7,
      ));
    }

    // A manifest without a lockfile means two machines can resolve differently.
    const manifestToLock = {
      'package.json': ['package-lock.json', 'yarn.lock', 'pnpm-lock.yaml'],
      'pubspec.yaml': ['pubspec.lock'],
      'cargo.toml': ['cargo.lock'],
      'pyproject.toml': ['poetry.lock', 'uv.lock', 'pdm.lock'],
    };

    final unpinned = <String>[];
    manifestToLock.forEach((manifest, locks) {
      final manifestPaths =
          layout.where((f) => f == manifest || f.endsWith('/$manifest')).toList();
      for (final manifestPath in manifestPaths) {
        final folder = manifestPath.contains('/')
            ? manifestPath.substring(0, manifestPath.lastIndexOf('/') + 1)
            : '';
        final hasLock = locks.any((lock) => layout.contains('$folder$lock'));
        if (!hasLock) unpinned.add(manifestPath);
      }
    });

    if (unpinned.isNotEmpty) {
      findings.add(_finding(
        id: 'dependency-unpinned',
        area: 'Dependencies',
        severity: severityMedium,
        title: 'Dependency versions are not locked',
        observation:
            '${_count(unpinned.length, 'manifest')} '
            '${_verb(unpinned.length, singular: 'has', plural: 'have')} no lockfile '
            'beside ${unpinned.length == 1 ? 'it' : 'them'}.',
        impact:
            'Two developers running an install a week apart get different versions '
            'of the same dependency tree, so "works on my machine" becomes a real '
            'and unfixable answer.',
        recommendation:
            'Commit the lockfile each package manager generates, and treat it as a '
            'reviewed file rather than noise in the diff.',
        evidence: unpinned.take(5).map((m) => '$m — no lockfile').toList(),
        confidence: 0.85,
      ));
    } else if (signals.dependencies.isNotEmpty) {
      strengths.add(_strength(
        area: 'Dependencies',
        title: 'Dependency versions are locked',
        detail:
            '${_count(signals.dependencies.length, 'declared dependency')} resolve '
            'through a committed lockfile, so every checkout builds the same tree.',
      ));
    }
  }

  // --- Configuration ---------------------------------------------------------

  static void _reviewConfiguration(
    Set<String> hardcodedHosts,
    Set<String> configVarNames,
    Set<String> layout,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> strengths,
  ) {
    // A documentation link is not configuration. An address with a port, or a
    // literal IP, is something the code actually talks to.
    final ipPattern = RegExp(r'^\d{1,3}(\.\d{1,3}){3}(:\d+)?$');
    final baked = hardcodedHosts.where((host) {
      final bare = host.split(':').first.toLowerCase();
      return host.contains(':') ||
          ipPattern.hasMatch(host) ||
          bare == 'localhost';
    }).toList()
      ..sort();

    if (baked.isNotEmpty) {
      findings.add(_finding(
        id: 'config-hardcoded-address',
        area: 'Configuration',
        severity: severityMedium,
        title: 'Network addresses are written into the source',
        observation:
            '${_count(baked.length, 'network address')} '
            '${_verb(baked.length, singular: 'is', plural: 'are')} written into '
            'the code as ${baked.length == 1 ? 'a literal' : 'literals'} rather '
            'than read from configuration.',
        impact:
            'Pointing the app at a different machine or environment means editing '
            'and rebuilding it. The one value that has to change per environment '
            'is the one value that cannot.',
        recommendation:
            'Read these from configuration with the current value as the default, '
            'so a different host becomes a setting rather than a code change.',
        evidence: baked.take(6).toList(),
        confidence: 0.8,
      ));
    }

    if (configVarNames.isNotEmpty) {
      final documented = layout.any((f) =>
          f.endsWith('.env.example') ||
          f.endsWith('.env.sample') ||
          f.endsWith('env.example') ||
          f.endsWith('.env.template'));

      if (!documented) {
        findings.add(_finding(
          id: 'config-undocumented',
          area: 'Configuration',
          severity: severityMedium,
          title: 'Runtime settings are read but never documented',
          observation:
              'The code reads ${_count(configVarNames.length, 'named setting')} '
              'from the process at runtime, and no example file lists '
              '${configVarNames.length == 1 ? 'it' : 'them'}.',
          impact:
              'Nobody can run the project without reading the source to find out '
              'what it expects, and a missing setting fails somewhere in the middle '
              'of a run rather than at startup.',
          recommendation:
              'Commit an example file naming every setting with a safe placeholder, '
              'and fail fast at startup when a required one is absent.',
          evidence: configVarNames
              .take(8)
              .map((name) => '$name — read at runtime')
              .toList(),
          confidence: 0.85,
        ));
      } else {
        strengths.add(_strength(
          area: 'Configuration',
          title: 'Settings come from the environment, and are documented',
          detail:
              '${_count(configVarNames.length, 'named setting')} read at runtime, '
              'listed in a committed example file.',
        ));
      }
    }
  }

  // --- Tooling and documentation ---------------------------------------------

  static void _reviewToolingAndDocs(
    ProjectSignals signals,
    Set<String> layout,
    List<Map<String, dynamic>> findings,
    List<Map<String, dynamic>> strengths,
  ) {
    final hasReadme = layout.any((f) {
      final name = f.contains('/') ? f.substring(f.lastIndexOf('/') + 1) : f;
      return name.startsWith('readme');
    });

    if (!hasReadme) {
      findings.add(_finding(
        id: 'docs-no-readme',
        area: 'Documentation',
        severity: severityMedium,
        title: 'There is no README',
        observation:
            'No README was found at the project root or in the folders below it.',
        impact:
            'Nothing states what this project is, how to run it, or what has to be '
            'installed first. That knowledge lives only in the head of whoever '
            'wrote it.',
        recommendation:
            'Write the shortest README that lets someone clone the project and get '
            'it running: what it is, what it needs, and the commands to build and '
            'test it.',
        evidence: const ['README — not found'],
        confidence: 0.9,
      ));
    } else {
      strengths.add(_strength(
        area: 'Documentation',
        title: 'The project documents how to start',
        detail: 'A README is committed in the project tree.',
      ));
    }

    const lintConfigs = [
      'analysis_options.yaml', '.eslintrc', '.eslintrc.js', '.eslintrc.json',
      '.eslintrc.cjs', '.eslintrc.yml', 'eslint.config.js', 'eslint.config.mjs',
      'tslint.json', 'ruff.toml', '.flake8', 'setup.cfg', '.golangci.yml',
      'clippy.toml', 'biome.json',
    ];
    final lintFile = layout.firstWhere(
      (f) => lintConfigs.any((c) => f == c || f.endsWith('/$c')),
      orElse: () => '',
    );

    if (lintFile.isEmpty) {
      findings.add(_finding(
        id: 'tooling-no-linter',
        area: 'Tooling',
        severity: severityMedium,
        title: 'No static analysis is configured',
        observation:
            'No linter or analyser configuration was found in the project tree.',
        impact:
            'Whole classes of mistake — unused code, unsafe nullability, dead '
            'branches — are left for people to catch in review, which is the most '
            'expensive place to catch them.',
        recommendation:
            'Add the analyser the language already ships with, fix what it reports '
            'once, then hold it at zero warnings so new ones stand out.',
        evidence: const ['Linter configuration — not found'],
        confidence: 0.85,
      ));
    } else {
      strengths.add(_strength(
        area: 'Tooling',
        title: 'Static analysis is configured',
        detail:
            '$lintFile is committed, so the analyser runs the same way for everyone.',
      ));
    }

    const ciMarkers = [
      '.github/workflows', '.gitlab-ci.yml', 'azure-pipelines.yml',
      'jenkinsfile', '.travis.yml', 'bitbucket-pipelines.yml', '.circleci',
      '.drone.yml', 'cloudbuild.yaml',
    ];
    final ciFile = layout.firstWhere(
      (f) => ciMarkers.any(f.contains),
      orElse: () => '',
    );

    if (ciFile.isEmpty &&
        (signals.insideGitRepo || signals.gitInfo['hasGit'] == true)) {
      findings.add(_finding(
        id: 'tooling-no-ci',
        area: 'Tooling',
        severity: severityMedium,
        title: 'Nothing verifies a change before it lands',
        observation:
            'No continuous integration configuration was found in the repository.',
        impact:
            'Whether the project builds and passes its tests depends on whoever '
            'remembered to check locally. A broken commit can reach the default '
            'branch unnoticed.',
        recommendation:
            'Add a pipeline that installs dependencies, runs the analyser and runs '
            'the tests on every push — the same three commands a developer runs.',
        evidence: const ['CI configuration — not found'],
        confidence: 0.85,
      ));
    } else if (ciFile.isNotEmpty) {
      strengths.add(_strength(
        area: 'Tooling',
        title: 'Changes are verified automatically',
        detail: '$ciFile is committed, so every push is built and tested.',
      ));
    }
  }

  // --- Debt markers ----------------------------------------------------------

  static void _reviewDebtMarkers(
    List<String> todos,
    List<Map<String, dynamic>> findings,
  ) {
    if (todos.length < 5) return;

    findings.add(_finding(
      id: 'code-health-debt-markers',
      area: 'Code health',
      severity: todos.length >= 25 ? severityMedium : severityLow,
      title: 'Known problems are marked in the code and left there',
      observation:
          '${_count(todos.length, 'TODO, FIXME or HACK marker')} '
          '${_verb(todos.length, singular: 'sits', plural: 'sit')} in the source.',
      impact:
          'A marker in the code is a problem nobody has scheduled. It is invisible '
          'to planning, so it is never weighed against the next feature and never '
          'gets done.',
      recommendation:
          'Move the ones that matter into the tracker with an owner, and delete the '
          'ones that no longer apply.',
      evidence: todos.take(5).toList(),
      confidence: 1.0,
    ));
  }

  // --- Report assembly -------------------------------------------------------

  static Map<String, dynamic> _scope({
    required ProjectSignals signals,
    required int totalFiles,
    required int totalLinesOfCode,
    required int totalSizeInBytes,
    required List<String> sourceFiles,
    required int reviewedLines,
    required Map<String, int> filesByExtension,
  }) {
    final languages = filesByExtension.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return {
      'projectName': signals.projectName,
      'techStack': signals.techStack,
      'filesInProject': totalFiles,
      'linesInProject': totalLinesOfCode,
      'sizeInBytes': totalSizeInBytes,
      'sourceFilesReviewed': sourceFiles.length,
      'linesReviewed': reviewedLines,
      'readBudgetReached': sourceFiles.length >= 600,
      'languages': languages
          .take(6)
          .map((e) => {'extension': e.key, 'files': e.value})
          .toList(),
    };
  }

  static Map<String, dynamic> _verdict(
    ProjectSignals signals,
    List<Map<String, dynamic>> findings,
    Map<String, int> counts,
    int score,
  ) {
    final critical = counts['critical'] ?? 0;
    final high = counts['high'] ?? 0;
    final medium = counts['medium'] ?? 0;

    String headline;
    if (critical > 0) {
      headline =
          'Not ready to ship: ${_count(critical, 'blocking problem')} to fix first';
    } else if (high > 0) {
      headline =
          'Sound foundation with ${_count(high, 'significant gap')} to close';
    } else if (medium > 0) {
      headline = 'Healthy: ${_count(medium, 'area')} worth tightening';
    } else if (findings.isNotEmpty) {
      headline = 'In good shape — only minor points to note';
    } else {
      headline = 'Nothing to raise in what could be read';
    }

    final areas = <String>{};
    for (final finding in findings.take(4)) {
      areas.add(finding['area'] as String);
    }

    final summary = StringBuffer()
      ..write('I read ${_count(signals.locByFile.length, 'source file')} across '
          '${signals.projectName} (${signals.techStack}) and raised '
          '${_count(findings.length, 'point')}.');
    if (areas.isNotEmpty) {
      summary.write(' The ones that matter most sit in ${_list(areas.toList())}.');
    }
    if (critical > 0) {
      summary.write(' I would not sign off on a release until the '
          '${critical == 1 ? 'blocking item is' : 'blocking items are'} resolved.');
    } else if (high > 0) {
      summary.write(' None of it blocks a release, but the high-severity items '
          'get more expensive the longer they wait.');
    }

    return {
      'headline': headline,
      'summary': summary.toString(),
      'score': score,
      'grade': _grade(score),
      'readyToShip': critical == 0,
    };
  }

  static List<Map<String, dynamic>> _actionPlan(
    List<Map<String, dynamic>> findings,
  ) {
    final plan = <Map<String, dynamic>>[];
    for (var i = 0; i < findings.length && i < 6; i++) {
      final finding = findings[i];
      plan.add({
        'order': i + 1,
        'area': finding['area'],
        'severity': finding['severity'],
        'action': _firstSentence(finding['recommendation'] as String),
        'findingId': finding['id'],
      });
    }
    return plan;
  }

  static List<Map<String, dynamic>> _metrics({
    required ProjectSignals signals,
    required int totalFiles,
    required int totalLinesOfCode,
    required List<String> sourceFiles,
    required List<String> productionFiles,
    required Set<String> testFiles,
    required int reviewedLines,
    required List<String> todos,
  }) {
    final averageLines =
        sourceFiles.isEmpty ? 0 : (reviewedLines / sourceFiles.length).round();
    final ratio = productionFiles.isEmpty
        ? 0
        : ((testFiles.length / productionFiles.length) * 100).round();

    return [
      {'label': 'Files in project', 'value': _thousands(totalFiles)},
      {'label': 'Lines in project', 'value': _thousands(totalLinesOfCode)},
      {'label': 'Source files read', 'value': _thousands(sourceFiles.length)},
      {'label': 'Lines read', 'value': _thousands(reviewedLines)},
      {
        'label': 'Average source file',
        'value': '${_thousands(averageLines)} lines',
      },
      {'label': 'Test files', 'value': _thousands(testFiles.length)},
      {'label': 'Test to source', 'value': '$ratio%'},
      {
        'label': 'Declared dependencies',
        'value': _thousands(signals.dependencies.length),
      },
      {'label': 'Imported packages', 'value': _thousands(signals.imports.length)},
      {'label': 'Debt markers', 'value': _thousands(todos.length)},
      {'label': 'Commits recorded', 'value': _thousands(signals.gitCommits.length)},
      {
        'label': 'Uncommitted files',
        'value': _thousands(_asInt(signals.gitInfo['uncommittedCount'])),
      },
    ];
  }

  // --- Helpers ---------------------------------------------------------------

  static Map<String, dynamic> _finding({
    required String id,
    required String area,
    required String severity,
    required String title,
    required String observation,
    required String impact,
    required String recommendation,
    required List<String> evidence,
    required double confidence,
  }) =>
      {
        'id': id,
        'area': area,
        'severity': severity,
        'title': title,
        'observation': observation,
        'impact': impact,
        'recommendation': recommendation,
        'evidence': evidence,
        'confidence': confidence,
      };

  static Map<String, dynamic> _strength({
    required String area,
    required String title,
    required String detail,
  }) =>
      {'area': area, 'title': title, 'detail': detail};

  /// Names that look like a package but are really a file or folder in this
  /// project.
  ///
  /// The scanner reduces every import that does not begin with `.` or `/` to a
  /// package name, and a Dart or JavaScript import written without a leading
  /// `./` — `screens/home_screen.dart`, `k_logo_mark.dart` — reaches this code
  /// looking exactly like a dependency. Reporting those as missing from the
  /// manifest would be wrong every time, so anything that names a folder or a
  /// file already in the tree is treated as the local import it is.
  static Set<String> _localImportNames(
    ProjectSignals signals,
    List<String> sourceFiles,
  ) {
    final names = <String>{};

    for (final folder in signals.filesByFolder.keys) {
      for (final segment in folder.split('/')) {
        if (segment.isNotEmpty) names.add(segment.toLowerCase());
      }
    }

    for (final path in sourceFiles) {
      final fileName = path.split('/').last;
      final dot = fileName.indexOf('.');
      final base = dot == -1 ? fileName : fileName.substring(0, dot);
      if (base.isNotEmpty) names.add(base.toLowerCase());
    }

    return names;
  }

  static int _rank(Object? severity) => _severityRank[severity?.toString()] ?? 9;

  static int _score(List<Map<String, dynamic>> findings) {
    var score = 100;
    for (final finding in findings) {
      score -= _severityWeight[finding['severity']] ?? 0;
    }
    return math.max(8, math.min(100, score));
  }

  static String _grade(int score) {
    if (score >= 90) return 'A';
    if (score >= 80) return 'B';
    if (score >= 70) return 'C';
    if (score >= 60) return 'D';
    return 'E';
  }

  /// Files and folders at the top of the tree and a couple of levels below it.
  ///
  /// A monorepo keeps its README, linter config and lockfiles inside each
  /// subproject rather than at the root, so a root-only check would report
  /// every one of them missing. Paths come back lowercased and slash-separated
  /// so the checks above can match on names without worrying about the platform.
  static Set<String> _shallowFileIndex(String projectPath, {int maxDepth = 3}) {
    final found = <String>{};

    void walk(Directory directory, String prefix, int depth) {
      if (depth > maxDepth) return;

      List<FileSystemEntity> entries;
      try {
        entries = directory.listSync(recursive: false, followLinks: false);
      } catch (_) {
        return;
      }

      for (final entry in entries) {
        final name = entry.path.split(Platform.pathSeparator).last.toLowerCase();
        if (name.isEmpty) continue;

        if (entry is File) {
          found.add('$prefix$name');
          continue;
        }
        if (entry is! Directory) continue;

        // The folder name itself is a fact worth keeping — CI lives in
        // .github/workflows — but there is nothing to learn inside a build or
        // dependency directory.
        found.add('$prefix$name');
        if (_ignoredDirectories.contains(name) && name != '.github') continue;
        walk(entry, '$prefix$name/', depth + 1);
      }
    }

    try {
      walk(Directory(projectPath), '', 1);
    } catch (e) {
      debugPrint('Kravinn: could not index the project layout for review: $e');
    }

    return found;
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static String _firstSentence(String text) {
    final end = text.indexOf('. ');
    if (end == -1) return text;
    return text.substring(0, end + 1).trim();
  }

  static String _list(List<String> items) {
    final lower = items.map((i) => i.toLowerCase()).toList();
    if (lower.length == 1) return lower.first;
    return '${lower.sublist(0, lower.length - 1).join(', ')} and ${lower.last}';
  }

  static String _count(int value, String noun) =>
      '${_thousands(value)} ${value == 1 ? noun : _plural(noun)}';

  /// Pluralises the last word of a counted noun phrase.
  ///
  /// The phrases counted here are ordinary English — "file", "address",
  /// "declared dependency", "TODO, FIXME or HACK marker" — so the three regular
  /// rules cover all of them. A report that says "6 addresss" reads as machine
  /// output, and the point of this agent is that it does not.
  static String _plural(String noun) {
    final space = noun.lastIndexOf(' ');
    final head = space == -1 ? '' : noun.substring(0, space + 1);
    final word = space == -1 ? noun : noun.substring(space + 1);

    if (word.length > 1 &&
        word.endsWith('y') &&
        !'aeiou'.contains(word[word.length - 2])) {
      return '$head${word.substring(0, word.length - 1)}ies';
    }
    if (word.endsWith('s') ||
        word.endsWith('x') ||
        word.endsWith('z') ||
        word.endsWith('ch') ||
        word.endsWith('sh')) {
      return '$head${word}es';
    }
    return '$head${word}s';
  }

  static String _verb(
    int value, {
    String singular = 'is',
    String plural = 'are',
  }) =>
      value == 1 ? singular : plural;

  static String _thousands(int value) {
    final digits = value.abs().toString();
    final out = StringBuffer(value < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
      out.write(digits[i]);
    }
    return out.toString();
  }
}
