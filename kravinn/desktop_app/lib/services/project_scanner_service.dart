import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/project_details.dart';
import '../security/security_policy_engine.dart';

import '../security/audit_log.dart';
import '../security/project_sandbox.dart';
import '../security/security_config.dart';
import 'agent_deployment_service.dart';
import 'agent_memory_service.dart';
import 'user_instruction_service.dart';
import 'decision_engine.dart';
import 'knowledge_graph_service.dart';
import 'senior_review_service.dart';
import 'token_telemetry_service.dart';

/// Background scanner service that extracts every detail of a selected PC project directory.
class ProjectScannerService {
  /// Line counts already computed, keyed by absolute path. See [_countLines].
  static final Map<String, _CachedLineCount> _lineCounts = {};

  static const Set<String> _ignoredDirectories = {
    'node_modules',
    '.git',
    'build',
    '.dart_tool',
    'dist',
    'target',
    'venv',
    '.venv',
    '__pycache__',
    '.next',
    '.out',
    'bin',
    'obj',
    '.gradle',
    '.idea',
    'android',
    'ios',
    'windows',
    'linux',
    'macos',
    'ephemeral',
    'Pods',
    '.symlinks',
    'coverage',
    '.fvm',
    '.pub-cache',
    '.vs',
    '.vscode',
    '.kravinn',
    '.dsh',
  };

  /// Main scanning entry point. Scans a local directory path and returns [ProjectDetails].
  /// Every entry under [root], with ignored directories pruned as the walk
  /// descends instead of filtered out of the results afterwards.
  ///
  /// Depth, total entries and elapsed time are all capped, so a junction that
  /// points at its own parent — or a folder far larger than any project, which
  /// is what an accidentally opened system directory is — cannot stall the
  /// scan or exhaust memory.
  ///
  /// [deadline] is when the walk gives up and returns what it has. Returning a
  /// partial tree is right here: the panels built from it are a readout of a
  /// folder, and a late, incomplete readout beats a scan that never ends.
  static Future<List<FileSystemEntity>> _walkPruned(
    Directory root,
    DateTime deadline,
  ) async {
    final config = SecurityConfig.current;
    final maxEntries = config.maxScanFiles * 2;

    final found = <FileSystemEntity>[];
    final pending = <Directory>[root];
    final rootLength = root.path.length;

    while (pending.isNotEmpty) {
      if (DateTime.now().isAfter(deadline)) return found;
      final dir = pending.removeLast();

      List<FileSystemEntity> entries;
      try {
        entries =
            await dir.list(recursive: false, followLinks: false).toList();
      } catch (_) {
        // One unreadable directory is not a reason to abandon the scan.
        continue;
      }

      for (final entry in entries) {
        found.add(entry);
        if (found.length >= maxEntries) return found;

        if (entry is! Directory) continue;

        final name =
            entry.path.split(Platform.pathSeparator).last.toLowerCase();
        if (_ignoredDirectories.contains(name)) continue;

        final depth = entry.path
            .substring(rootLength)
            .split(Platform.pathSeparator)
            .where((s) => s.isNotEmpty)
            .length;
        if (depth > config.maxScanDepth) continue;

        pending.add(entry);
      }
    }

    return found;
  }

  /// Lines in [file], re-read only when the file itself has changed.
  ///
  /// The stats pass used to call readAsLines on every text file on every scan:
  /// 48,588 lines of the user's own source re-read every three seconds to
  /// produce a number that changes only when they edit something.
  static Future<int> _countLines(File file, FileStat stat) async {
    final cached = _lineCounts[file.path];
    if (cached != null &&
        cached.size == stat.size &&
        cached.modified == stat.modified) {
      return cached.lines;
    }

    final lines = (await file.readAsLines()).length;

    // The cache is keyed by absolute path and only ever holds files the scan
    // just walked, but a long-running app that is pointed at several large
    // projects should not grow it without limit.
    if (_lineCounts.length > SecurityConfig.current.maxScanFiles * 2) {
      _lineCounts.clear();
    }
    _lineCounts[file.path] = _CachedLineCount(stat.size, stat.modified, lines);
    return lines;
  }

  /// `tasklist` output for one image name, cached briefly.
  ///
  /// Passing several /FI filters ANDs them, so each name needs its own query
  /// rather than one combined call. That meant four Process.runSync calls per
  /// scan on the thread that draws the window — about 290ms of the 590ms a warm
  /// scan cost, every three seconds. Process state does not change fast enough
  /// to be worth a dropped frame.
  static final Map<String, _CachedProcessQuery> _tasklistCache = {};
  static const Duration _tasklistTtl = Duration(seconds: 20);

  static Future<String?> _tasklistFor(String imageName) async {
    final cached = _tasklistCache[imageName];
    if (cached != null && DateTime.now().difference(cached.at) < _tasklistTtl) {
      return cached.output;
    }

    String? output;
    try {
      final res = await Process.run(
        'tasklist',
        ['/FO', 'CSV', '/NH', '/FI', 'IMAGENAME eq $imageName'],
      );
      if (res.exitCode == 0) output = res.stdout.toString();
    } catch (_) {
      // No tasklist on this machine, or it refused. Not worth a retry storm.
    }

    _tasklistCache[imageName] = _CachedProcessQuery(DateTime.now(), output);
    return output;
  }

  /// A cheap answer to "has anything in the project changed?"
  ///
  /// Built from the pruned walk plus one stat per file, so it costs a small
  /// fraction of [scanProject] — which runs git, re-derives every panel and
  /// republishes the memory file. A caller on a timer can check this often and
  /// do nothing at all while the folder sits untouched.
  static Future<String> changeFingerprint(String directoryPath) async {
    final root = Directory(directoryPath);
    if (!await root.exists()) return 'missing';

    var files = 0;
    var bytes = 0;
    var newest = 0;

    final deadline =
        DateTime.now().add(SecurityConfig.current.maxScanDuration);

    for (final entry in await _walkPruned(root, deadline)) {
      if (entry is! File) continue;
      try {
        final stat = await entry.stat();
        files++;
        bytes += stat.size;
        final ms = stat.modified.millisecondsSinceEpoch;
        if (ms > newest) newest = ms;
      } catch (_) {
        // A file that cannot be stat'd cannot have its change detected either.
      }
    }

    return '$files:$bytes:$newest';
  }

  static Future<ProjectDetails> scanProject(String directoryPath) async {
    final rootDir = Directory(directoryPath);
    if (!await rootDir.exists()) {
      throw Exception('Project directory does not exist: $directoryPath');
    }

    // Everything below reads files chosen by the project, not by the user. A
    // repository can point a symlink or junction at an SSH key or another
    // client's code, so each path is proven to resolve inside the selected
    // folder before it is opened.
    final sandbox = ProjectSandbox.forProject(directoryPath);

    // One traversal, pruned as it descends, shared by every pass below.
    //
    // Dart cannot tell Directory.list(recursive: true) to skip a subtree, so
    // both passes used to enumerate the entire tree and discard the unwanted
    // parts afterwards. On the project this was measured against that was
    // 15,093 of 24,753 entries inside node_modules, walked twice per scan,
    // every three seconds, on the thread that draws the window. Pruning here
    // means the cost of a scan tracks the size of the user's own code rather
    // than the size of their dependencies.
    // Every ceiling in SecurityConfig was honoured except this one, which was
    // declared and never read, so nothing bounded a scan in time.
    final scanDeadline =
        DateTime.now().add(SecurityConfig.current.maxScanDuration);

    final List<FileSystemEntity> projectEntries =
        await _walkPruned(rootDir, scanDeadline);

    final String projectName = directoryPath.split(Platform.pathSeparator).where((s) => s.isNotEmpty).last;

    int totalFiles = 0;
    int totalLinesOfCode = 0;
    int totalSizeInBytes = 0;

    final List<String> keyFiles = [];
    final List<Map<String, dynamic>> fileTree = [];
    final List<FileSystemEntity> allEntities = [];
    final List<Map<String, dynamic>> fileModifications = [];

    // Tech Stack & Config Detection
    Map<String, dynamic> packageConfig = {};
    List<String> detectedDependencies = [];
    // The names the project gives *itself* in its own manifests. A package
    // importing itself by name is not an undeclared dependency, and in a
    // monorepo every subproject contributes one.
    final Set<String> selfPackageNames = {};
    String techStack = 'Generic';

    bool hasFlutter = false;
    bool hasNode = false;
    bool hasReact = false;
    bool hasNext = false;
    bool hasVue = false;
    bool hasExpress = false;
    bool hasPython = false;
    bool hasRust = false;
    bool hasGo = false;
    try {
      // Deep multi-tier manifest discovery across project tree
      void scanManifestFile(File f, String filename) {
        try {
          keyFiles.add(filename);
          final content = f.readAsStringSync();

          if (filename == 'package.json') {
            hasNode = true;
            try {
              final jsonMap = jsonDecode(content) as Map<String, dynamic>;
              packageConfig['package'] = jsonMap;
              final ownName = jsonMap['name'];
              if (ownName is String && ownName.trim().isNotEmpty) {
                selfPackageNames.add(ownName.trim().toLowerCase());
              }
              if (jsonMap.containsKey('dependencies') && jsonMap['dependencies'] is Map) {
                final deps = jsonMap['dependencies'] as Map<String, dynamic>;
                deps.forEach((k, v) => detectedDependencies.add('$k (${v.toString().replaceAll('^', '')})'));
                if (deps.containsKey('next')) hasNext = true;
                if (deps.containsKey('react')) hasReact = true;
                if (deps.containsKey('vue')) hasVue = true;
                if (deps.containsKey('express')) hasExpress = true;
              }
              if (jsonMap.containsKey('devDependencies') && jsonMap['devDependencies'] is Map) {
                final devDeps = jsonMap['devDependencies'] as Map<String, dynamic>;
                devDeps.forEach((k, v) => detectedDependencies.add('$k (${v.toString().replaceAll('^', '')})'));
              }
            } catch (_) {}
          } else if (filename == 'pubspec.yaml') {
            hasFlutter = true;
            packageConfig['pubspec_raw'] = content;
            final lines = content.split('\n');
            final ownName = RegExp(r'^name:\s*(\S+)', multiLine: true)
                .firstMatch(content)
                ?.group(1);
            if (ownName != null && ownName.isNotEmpty) {
              selfPackageNames.add(ownName.toLowerCase());
            }
            bool inDeps = false;
            for (final line in lines) {
              if (line.trim().startsWith('dependencies:')) {
                inDeps = true;
                continue;
              }
              if (inDeps && line.isNotEmpty && !line.startsWith(' ') && !line.startsWith('\t')) {
                inDeps = false;
              }
              if (inDeps && line.trim().isNotEmpty && !line.trim().startsWith('#')) {
                final parts = line.trim().split(':');
                if (parts.isNotEmpty) {
                  final pkg = parts[0].trim();
                  if (pkg != 'flutter' && pkg != 'sdk') {
                    final ver = parts.length > 1 ? parts[1].trim() : '';
                    detectedDependencies.add(ver.isNotEmpty ? '$pkg ($ver)' : pkg);
                  }
                }
              }
            }
          } else if (filename == 'requirements.txt' || filename == 'pyproject.toml') {
            hasPython = true;
            if (filename == 'requirements.txt') {
              final lines = content.split('\n');
              for (final line in lines) {
                final trimmed = line.trim();
                if (trimmed.isNotEmpty && !trimmed.startsWith('#')) {
                  detectedDependencies.add(trimmed);
                }
              }
            }
          } else if (filename == 'Cargo.toml') {
            hasRust = true;
          } else if (filename == 'go.mod') {
            hasGo = true;
          }
        } catch (_) {}
      }

      // 1. Top-level scanning
      final List<FileSystemEntity> topEntries = rootDir.listSync(recursive: false);
      for (final entry in topEntries) {
        if (entry is File) {
          final basename = entry.path.split(Platform.pathSeparator).last;
          scanManifestFile(entry, basename);
        }
      }

      // 2. Recursive sub-folder scanning for monorepos / nested structures
      try {
        for (final sf in projectEntries) {
          if (sf is File) {
            final sName = sf.path.split(Platform.pathSeparator).last;
            final sPathLower = sf.path.toLowerCase();

            // Kept as a second line of defence behind the pruning in
            // [_walkPruned]. Separators are normalised first: this guard used to
            // test only forward slashes, so on Windows it never matched and
            // every package.json inside node_modules was read as one of the
            // project's own manifests.
            final sNormalised = sPathLower.replaceAll(r'\', '/');
            if (sNormalised.contains('/.git/') ||
                sNormalised.contains('/node_modules/') ||
                sNormalised.contains('/build/') ||
                sNormalised.contains('/.dart_tool/') ||
                sNormalised.contains('/dist/') ||
                sNormalised.contains('/.venv/')) {
              continue;
            }

            if (['pubspec.yaml', 'package.json', 'requirements.txt', 'pyproject.toml', 'Cargo.toml', 'go.mod'].contains(sName)) {
              scanManifestFile(sf, sName);
            }
          }
        }
      } catch (_) {}

      // Deduplicate detected dependencies
      detectedDependencies = detectedDependencies.toSet().toList();

      // Synthesize exact multi-tier tech stack title
      if (hasFlutter && (hasNode || hasExpress || hasReact)) {
        techStack = 'Flutter Cross-Platform / Node.js & Web Backend';
      } else if (hasFlutter) {
        techStack = 'Flutter / Dart Architecture';
      } else if (hasReact && hasExpress) {
        techStack = 'React Frontend / Express.js Backend';
      } else if (hasNext) {
        techStack = 'Next.js Full-Stack App';
      } else if (hasReact) {
        techStack = 'React / Web Frontend';
      } else if (hasVue) {
        techStack = 'Vue.js / Web Frontend';
      } else if (hasNode || hasExpress) {
        techStack = 'Node.js / Express Backend';
      } else if (hasPython) {
        techStack = 'Python Engine & API Service';
      } else if (hasRust) {
        techStack = 'Rust Native Application';
      } else if (hasGo) {
        techStack = 'Go Service Engine';
      }
    } catch (e) {
      debugPrint('Error scanning top-level files: $e');
    }
    packageConfig['detectedDependencies'] = detectedDependencies;
    packageConfig['selfPackageNames'] = selfPackageNames.toList();

    // Traverse Directory recursively for stats & file tree
    try {
      for (final entity in projectEntries) {
        // No leading slash: git reports paths relative to the folder without
        // one, and the two forms must match or the same file is listed twice.
        final relativePath = entity.path
            .substring(directoryPath.length)
            .replaceAll('\\', '/')
            .replaceFirst(RegExp(r'^/+'), '');

        // Check if path contains ignored directories (case-insensitive)
        final pathSegments = relativePath.split('/').map((s) => s.toLowerCase()).toList();
        if (pathSegments.any((seg) => _ignoredDirectories.contains(seg))) {
          continue;
        }

        // Refuse anything that resolves outside the approved folder, or into a
        // credential directory that happens to sit inside it.
        if (!sandbox.allows(entity.path)) {
          AuditLog.instance.record(
            AuditEvent.sandboxViolation,
            'Skipped a path that resolved outside the project folder',
          );
          continue;
        }

        // Ceilings: a project with a link loop or a million files must not be
        // able to stall the scan or exhaust memory.
        if (pathSegments.length > SecurityConfig.current.maxScanDepth) continue;
        if (totalFiles >= SecurityConfig.current.maxScanFiles) break;
        // Reading lines out of every text file is the expensive half of a
        // scan, and it is the half that runs long on a folder that is not a
        // project. The walk has its own deadline; this is the same one.
        if (DateTime.now().isAfter(scanDeadline)) break;

        allEntities.add(entity);

        if (entity is File) {
          totalFiles++;
          try {
            final stat = await entity.stat();
            totalSizeInBytes += stat.size;

            final fileName = relativePath.split('/').last;
            final fileNameLower = fileName.toLowerCase();

            // Skip generated platform files, system cache files, and Kravinn's
            // own output — reporting the files we just wrote as the user's
            // newest activity would bury their real work.
            if (!fileNameLower.contains('generatedpluginregistrant') &&
                !fileNameLower.startsWith('.flutter-plugins') &&
                fileNameLower != '.ds_store' &&
                fileNameLower != 'thumbs.db' &&
                !fileNameLower.endsWith('.lock') &&
                !AgentMemoryService.isManagedProjectFile(relativePath)) {
              fileModifications.add({
                'path': relativePath,
                'size': stat.size,
                'modified': stat.modified.toIso8601String(),
              });
            }

            // Count lines of code for text files within the size ceiling.
            if (stat.size < SecurityConfig.current.maxScanFileBytes &&
                _isTextFile(relativePath)) {
              totalLinesOfCode += await _countLines(entity, stat);
            }
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('Error in recursive directory traversal: $e');
    }

    // Sort recent file modifications by modified date descending
    fileModifications.sort((a, b) => b['modified'].compareTo(a['modified']));
    final recentModifications = fileModifications.take(100).toList();

    // Construct top-level file tree representation
    for (final entity in allEntities) {
      final rel = entity.path.substring(directoryPath.length).replaceAll('\\', '/');
      final parts = rel.split('/').where((p) => p.isNotEmpty).toList();
      if (parts.length <= 2) {
        final isDir = entity is Directory;
        fileTree.add({
          'name': parts.last,
          'path': rel,
          'isDir': isDir,
        });
      }
    }

    // Git Telemetry
    final gitInfo = await _getGitTelemetry(directoryPath);

    // Agent Metadata & AI Engine Telemetry (.gemini, .cursor, .vscode, .antigravity, task files)
    final agentMetadata = await _getAgentMetadata(rootDir, directoryPath);

    // 1. the scanner Auto Memory Extraction - Deep Real Code Inspection
    final autoMemories = await _extractAutoMemories(rootDir, directoryPath, keyFiles, techStack, packageConfig, recentModifications);

    // 2. Exact Decision Mining
    final gitCommits = await _extractRealGitCommits(directoryPath);

    // Decision intelligence: observe the connected project, fold what is found
    // into the record it already keeps, and let confidence and status move with
    // the evidence. Persisted per project in Kravinn's own settings folder,
    // never inside the project.
    // Built here rather than inside the signals so the review agent reads the
    // same single source pass instead of walking the project a second time.
    final sourceIndex = await _buildSourceIndex(directoryPath, projectEntries);
    final signals = await _buildProjectSignals(
      projectPath: directoryPath,
      projectName: projectName,
      techStack: techStack,
      packageConfig: packageConfig,
      gitInfo: gitInfo,
      gitCommits: gitCommits,
      keyFiles: keyFiles,
      sourceIndex: sourceIndex,
    );
    final decisions = await DecisionEngine.run(signals);
    final exactDecisions = decisions.map((d) => d.toJson()).toList();

    // 3. Real Active Working Agent Detection
    final activeAgents = await _detectActiveAgents(directoryPath, agentMetadata);

    // 4. Project Completion Audit & Downloadable Report Generation
    final completionAudit = await _generateCompletionAudit(
      projectPath: directoryPath,
      projectName: projectName,
      techStack: techStack,
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
      gitInfo: gitInfo,
      keyFiles: keyFiles,
      autoMemories: autoMemories,
      exactDecisions: exactDecisions,
      activeAgents: activeAgents,
      packageConfig: packageConfig,
    );

    // 4b. Publish decisions into the project so coding agents read them first.

    // 5. Real Progress Telemetry Extraction
    final progressFiles = await _extractRealProgressFiles(directoryPath, recentModifications);
    final dshEvents = await _extractDshTrajectoryEvents(directoryPath);
    final progressTimeline = _buildRealTimeline(gitCommits, recentModifications, dshEvents);
    final progressActivity = _buildRealActivitySummary(
      gitCommits: gitCommits,
      progressFiles: progressFiles,
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
    );
    final overallProgressPercent = _calculateRealProgress(
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
      gitInfo: gitInfo,
      keyFiles: keyFiles,
      techStack: techStack,
    );

    // 6. knowledge graph Knowledge Graph Engine Synthesis
    final knowledgeNodes = KnowledgeGraphService.synthesizeNeuralGraph(
      directoryPath: directoryPath,
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
      exactDecisions: exactDecisions,
      gitCommits: gitCommits,
      fileTree: fileTree,
      projectEntries: projectEntries,
    );

    // 7. Dynamic Key Features Extraction
    final keyFeatures = _extractKeyFeatures(
      projectName: projectName,
      techStack: techStack,
      packageConfig: packageConfig,
      exactDecisions: exactDecisions,
      autoMemories: autoMemories,
      fileTree: fileTree,
      gitInfo: gitInfo,
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
    );

    // 8. Pending Agent Commands (for mobile approval flow)
    final pendingCommands = await _extractPendingCommands(directoryPath);

    // 9. Agent Deploy: the senior developer's review of this project.
    //
    // The review only runs while an agent is actually deployed against the
    // project. Reviewing an undeployed project would burn a walk of the tree
    // every three seconds to produce a report nobody asked for, and the phone
    // would have no way to tell a live review from a leftover one.
    final agentDeploy = await _buildAgentDeployState(
      projectPath: directoryPath,
      signals: signals,
      sourceIndex: sourceIndex,
      selfPackageNames: selfPackageNames,
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
      totalSizeInBytes: totalSizeInBytes,
    );

    return ProjectDetails(
      projectPath: directoryPath,
      projectName: projectName,
      techStack: techStack,
      totalFiles: totalFiles,
      totalLinesOfCode: totalLinesOfCode,
      totalSizeInBytes: totalSizeInBytes,
      keyFiles: keyFiles,
      keyFeatures: keyFeatures,
      packageConfig: packageConfig,
      gitInfo: gitInfo,
      fileTree: fileTree,
      agentMetadata: agentMetadata,
      recentModifications: recentModifications,
      autoMemories: autoMemories,
      exactDecisions: exactDecisions,
      knowledgeNodes: knowledgeNodes,
      activeAgents: activeAgents,
      completionAudit: completionAudit,
      gitCommits: gitCommits,
      progressFiles: progressFiles,
      progressTimeline: progressTimeline,
      progressActivity: progressActivity,
      overallProgressPercent: overallProgressPercent,
      pendingCommands: pendingCommands,
      agentDeploy: agentDeploy,
    );
  }

  /// The Agent Deploy payload: who is deployed, and what they found.
  ///
  /// Returns the idle state when no agent is deployed, so the phone always has
  /// the same shape to read and never has to guess what a missing field means.
  static Future<Map<String, dynamic>> _buildAgentDeployState({
    required String projectPath,
    required ProjectSignals signals,
    required _SourceIndex sourceIndex,
    required Set<String> selfPackageNames,
    required int totalFiles,
    required int totalLinesOfCode,
    required int totalSizeInBytes,
  }) async {
    final record = await AgentDeploymentService.read(projectPath);

    if (record == null || record['deployed'] != true) {
      return AgentDeploymentService.idleState(record: record);
    }

    try {
      final review = SeniorReviewService.buildReview(
        signals: signals,
        totalFiles: totalFiles,
        totalLinesOfCode: totalLinesOfCode,
        totalSizeInBytes: totalSizeInBytes,
        todos: sourceIndex.todos,
        hardcodedHosts: sourceIndex.urls,
        configVarNames: sourceIndex.envVars,
        filesByExtension: sourceIndex.filesByExtension,
        selfPackageNames: selfPackageNames,
      );

      return {
        ...record,
        'status': 'active',
        'review': review,
      };
    } catch (e) {
      // A review that cannot be produced is reported as exactly that. Serving
      // a half-built report as a finished one would be worse than serving none.
      debugPrint('Kravinn: the review agent could not complete a review: $e');
      return {
        ...record,
        'status': 'failed',
        'failureReason': 'The review could not be completed for this project.',
        'review': SeniorReviewService.idleReview(),
      };
    }
  }

  /// Extracts project-specific key features dynamically based on scanned source files,
  /// tech stack, package dependencies, architectural decisions, and directory layout.
  static List<String> _extractKeyFeatures({
    required String projectName,
    required String techStack,
    required Map<String, dynamic> packageConfig,
    required List<Map<String, dynamic>> exactDecisions,
    required List<Map<String, dynamic>> autoMemories,
    required List<Map<String, dynamic>> fileTree,
    required Map<String, dynamic> gitInfo,
    required int totalFiles,
    required int totalLinesOfCode,
  }) {
    final List<String> features = [];

    // 2. Extract features from mined architectural decisions
    for (final dec in exactDecisions) {
      final summary = dec['summary']?.toString() ?? dec['title']?.toString() ?? '';
      if (summary.isNotEmpty && !features.contains(summary)) {
        features.add(summary);
        if (features.length >= 3) break;
      }
    }

    // 3. Extract features from detected package dependencies
    final List<String> deps = (packageConfig['detectedDependencies'] as List<String>?) ?? [];
    if (deps.isNotEmpty) {
      final cleanDeps = deps.map((d) => d.split(' ').first).take(4).join(', ');
      features.add('Integrated Package Stack: $cleanDeps');
    }

    // 4. Feature from tech stack architecture & entry point
    if (techStack.isNotEmpty && techStack != 'Generic') {
      features.add('$techStack Framework Architecture ($totalFiles Source Files / $totalLinesOfCode LOC)');
    }

    // 5. The folders the project actually has.
    //
    // This used to turn a folder's existence into a claim about the software:
    // a directory called "screens" produced "Multi-View Application UI
    // Navigation & Router Architecture", and one called "models" produced
    // "Structured Data Schemas & Strongly-Typed Data Models". Neither was
    // read from the code — they were labels invented from a folder name, and
    // a device receiving them could not tell them apart from a finding.
    //
    // The folders themselves are a fact, so they are reported as folders.
    final layerNames = fileTree
        .where((e) => e['isDir'] == true)
        .map((e) => e['name']?.toString() ?? '')
        .where((n) => n.isNotEmpty && !n.startsWith('.'))
        .toSet()
        .toList()
      ..sort();
    if (layerNames.isNotEmpty) {
      features.add('Top-level folders: ${layerNames.take(8).join(', ')}');
    }

    // 6. Feature from Git Version Control
    if (gitInfo['hasGit'] == true) {
      final branch = gitInfo['branch']?.toString() ?? 'main';
      features.add('Git Version Control Integration on branch "$branch"');
    }

    // No padding. This used to invent three entries whenever fewer than three
    // had been found — "$projectName Core Workspace Engine" and the like —
    // which meant a device could never tell a discovered fact from a filler
    // line. A project that yields one fact reports one fact.
    return features.toSet().toList().take(6).toList();
  }

  static bool _isTextFile(String path) {
    final ext = path.split('.').last.toLowerCase();
    const textExts = {
      'dart', 'js', 'jsx', 'ts', 'tsx', 'py', 'json', 'yaml', 'yml',
      'html', 'css', 'scss', 'md', 'txt', 'rs', 'go', 'java', 'c', 'cpp', 'h',
      'toml', 'sh', 'bat', 'xml', 'env'
    };
    return textExts.contains(ext);
  }

  static Future<Map<String, dynamic>> _getGitTelemetry(String path) async {
    final Map<String, dynamic> gitData = {'hasGit': false};
    if (!_isInsideGitRepo(path)) return gitData;

    gitData['hasGit'] = true;
    try {
      final branchResult = Process.runSync('git', ['rev-parse', '--abbrev-ref', 'HEAD'], workingDirectory: path);
      if (branchResult.exitCode == 0) {
        gitData['branch'] = (branchResult.stdout as String).trim();
      }

      // Scoped with `-- .` so a project inside a shared repository reports its
      // own last commit, not a sibling project's.
      final logResult = Process.runSync(
        'git',
        ['log', '-1', '--pretty=format:%h|%an|%s|%ad', '--', '.'],
        workingDirectory: path,
      );
      if (logResult.exitCode == 0) {
        final parts = (logResult.stdout as String).split('|');
        if (parts.length >= 4) {
          gitData['latestCommit'] = {
            'hash': parts[0],
            'author': parts[1],
            'message': parts[2],
            'date': parts[3],
          };
        }
      }

      final statusResult = Process.runSync('git', ['status', '--porcelain'], workingDirectory: path);
      if (statusResult.exitCode == 0) {
        final statusOutput = (statusResult.stdout as String).trim();
        final lines = statusOutput.isEmpty ? [] : statusOutput.split('\n');
        gitData['uncommittedCount'] = lines.length;
        gitData['isClean'] = lines.isEmpty;
      }
    } catch (e) {
      debugPrint('Git telemetry fallback: $e');
    }

    return gitData;
  }

  static Future<Map<String, dynamic>> _getAgentMetadata(Directory rootDir, String projectPath) async {
    final Map<String, dynamic> agentData = {};

    final agentDirs = ['.gemini', '.cursor', '.vscode', '.antigravity', 'brain'];
    for (final dirName in agentDirs) {
      final dir = Directory('$projectPath${Platform.pathSeparator}$dirName');
      if (await dir.exists()) {
        agentData['has_${dirName.replaceAll('.', '')}'] = true;
        try {
          final files = dir.listSync(recursive: false).whereType<File>().map((f) => f.path.split(Platform.pathSeparator).last).toList();
          agentData['${dirName.replaceAll('.', '')}_files'] = files;
        } catch (_) {}
      }
    }

    // Look for task.md or implementation_plan.md or walkthrough.md
    for (final doc in ['task.md', 'implementation_plan.md', 'walkthrough.md', 'README.md']) {
      final docFile = File('$projectPath${Platform.pathSeparator}$doc');
      if (await docFile.exists()) {
        try {
          final text = await docFile.readAsString();
          agentData['doc_$doc'] = text.length > 5000 ? text.substring(0, 5000) : text;
        } catch (_) {}
      }
    }

    return agentData;
  }

  /// 1. Project memory — facts worth remembering about this codebase.
  ///
  /// Every memory here is measured from the source, not restated from a
  /// manifest. A memory earns its place only if it tells you something you
  /// would otherwise have to go and find out.
  static Future<List<Map<String, dynamic>>> _extractAutoMemories(
    Directory rootDir,
    String projectPath,
    List<String> keyFiles,
    String techStack,
    Map<String, dynamic> packageConfig,
    List<Map<String, dynamic>> recentModifications,
  ) async {
    final memories = <Map<String, dynamic>>[];

    void remember({
      required String id,
      required String title,
      required String category,
      required String icon,
      required String source,
      required String detail,
    }) {
      memories.add({
        'id': id,
        'title': title,
        'category': category,
        'icon': icon,
        'lastObserved': source,
        'details': detail,
        'plainLanguageExplanation': detail,
        'isCapturedInstruction': true,
      });
    }

    // --- What the user actually told their coding agents ---
    //
    // Read from the agents' own session logs, so an instruction shows up the
    // moment it is given rather than when someone remembers to write it down.
    try {
      final instructions = await UserInstructionService.readForProject(projectPath);
      for (final instruction in instructions) {
        memories.add({
          'id': 'mem_instruction_${instruction.id}',
          'title': instruction.text,
          'category': 'Instruction',
          'icon': 'message-square',
          'lastObserved': 'You said this to ${instruction.agent}',
          'details': instruction.text,
          'plainLanguageExplanation': 'Captured from your session with ${instruction.agent}.',
          'isCapturedInstruction': true,
          'isUserInstruction': true,
          'agent': instruction.agent,
          'timestamp': instruction.at.toIso8601String(),
        });
      }
    } catch (_) {
      // A missing or unreadable agent log simply means nothing to show yet.
    }

    // --- Genuine Instructions recorded in .kravinn/memory.md ---
    try {
      final sep = Platform.pathSeparator;
      final parentPath = Directory(projectPath).parent.path;
      final candidateMemoryPaths = <String>[
        '$projectPath${sep}.kravinn${sep}memory.md',
        '$projectPath${sep}memory.md',
        '$projectPath${sep}GEMINI.md',
        '$projectPath${sep}AGENTS.md',
        '$parentPath${sep}.kravinn${sep}memory.md',
        '$parentPath${sep}memory.md',
      ];

      // Also check subdirectories for .kravinn/memory.md
      try {
        final projectDir = Directory(projectPath);
        if (await projectDir.exists()) {
          final subDirs = projectDir.listSync(recursive: false).whereType<Directory>();
          for (final subDir in subDirs) {
            candidateMemoryPaths.add('${subDir.path}${sep}.kravinn${sep}memory.md');
          }
        }
      } catch (_) {}

      final seenRules = <String>{};
      int ruleCount = 0;

      for (final filePath in candidateMemoryPaths) {
        final file = File(filePath);
        if (!await file.exists()) continue;

        try {
          final lines = await file.readAsLines();
          bool insideRuleSection = false;

          for (final line in lines) {
            final trimmed = line.trim();
            if (trimmed.isEmpty || trimmed.startsWith('# Kravinn') || trimmed.startsWith('---') || trimmed.startsWith('```')) {
              continue;
            }

            if (trimmed.startsWith('## ')) {
              insideRuleSection = trimmed.toLowerCase().contains('instruction') ||
                  trimmed.toLowerCase().contains('rule') ||
                  trimmed.toLowerCase().contains('decision');
              continue;
            }

            final isBullet = trimmed.startsWith('- ') || trimmed.startsWith('* ') || RegExp(r'^\d+\.\s').hasMatch(trimmed);
            final isRuleMarker = trimmed.startsWith('- [Binding Rule') ||
                trimmed.startsWith('- [User Rule') ||
                trimmed.startsWith('[Binding Rule') ||
                trimmed.startsWith('[User Rule');
            final isHeaderRule = insideRuleSection && (trimmed.startsWith('### ') || isBullet);

            if (isRuleMarker || isHeaderRule || isBullet || insideRuleSection) {
              final cleanRule = trimmed
                  .replaceAll(RegExp(r'^- (\[.*?\]:\s*)?'), '')
                  .replaceAll(RegExp(r'^\[.*?\]:\s*'), '')
                  .replaceAll(RegExp(r'^\* (\[.*?\]:\s*)?'), '')
                  .replaceAll(RegExp(r'^\d+\.\s*(\[.*?\]:\s*)?'), '')
                  .replaceAll(RegExp(r'^### \d+\.\s*'), '')
                  .replaceAll(RegExp(r'^###\s*'), '')
                  .trim();

              if (cleanRule.isNotEmpty &&
                  !cleanRule.startsWith('`') &&
                  cleanRule.length > 5 &&
                  !seenRules.contains(cleanRule)) {
                seenRules.add(cleanRule);
                ruleCount++;
                remember(
                  id: 'mem_kravinn_rule_$ruleCount',
                  title: cleanRule,
                  category: 'Binding Rule',
                  icon: 'bookmark',
                  source: '.kravinn/memory.md',
                  detail: cleanRule,
                );
              }
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[Kravinn Memory] Error parsing memory.md files: $e');
    }

    // --- Real DeepSeek Harness Agent Working Memory from .dsh/trajectory.jsonl ---
    try {
      final dshEvents = await _extractDshTrajectoryEvents(projectPath);
      int dshMemCount = 0;
      for (final event in dshEvents) {
        final type = event['type']?.toString() ?? '';
        final detail = (event['content'] ?? event['detail'] ?? event['thought'] ?? event['message'] ?? event['output'] ?? '').toString().trim();
        if (detail.isEmpty || detail.length < 5) continue;

        String title = '';
        String cat = 'DSH Working Memory';

        if (type == 'thought') {
          title = detail.length > 80 ? '${detail.substring(0, 80)}...' : detail;
          cat = 'Agent Reasoning Memory';
        } else if (type == 'state_change') {
          final fromState = event['from']?.toString() ?? '';
          final toState = event['to']?.toString() ?? '';
          title = 'State Transition: $fromState → $toState';
          cat = 'Agent Execution State';
        } else if (type == 'file_edit') {
          final file = event['file']?.toString() ?? event['path']?.toString() ?? '';
          title = 'File Mutation Target: ${file.split('/').last}';
          cat = 'Agent Working Context';
        } else if (type == 'message') {
          title = detail.length > 80 ? '${detail.substring(0, 80)}...' : detail;
          cat = 'Agent Session Goal';
        }

        if (title.isNotEmpty) {
          dshMemCount++;
          memories.add({
            'id': 'mem_dsh_${dshMemCount}_${type}',
            'title': title,
            'category': cat,
            'icon': 'cpu',
            'lastObserved': '.dsh/trajectory.jsonl',
            'details': detail,
            'plainLanguageExplanation': detail,
            'isCapturedInstruction': false,
            'isDshMemory': true,
          });
        }
        if (dshMemCount >= 20) break;
      }
    } catch (e) {
      debugPrint('[Kravinn DSH Memory] Error extracting trajectory memories: $e');
    }

    // --- Real Antigravity Planner Reasoning & Agent Working Memory ---
    try {
      final agMemories = await _extractAntigravityMemories(projectPath);
      memories.addAll(agMemories);
    } catch (e) {
      debugPrint('[Kravinn Antigravity Memory] Error extracting Antigravity memories: $e');
    }

    return memories;
  }

  /// Extracts planner reasoning and goals from active Antigravity session transcripts.
  static Future<List<Map<String, dynamic>>> _extractAntigravityMemories(
    String projectPath,
  ) async {
    final env = Platform.environment;
    final home = env['USERPROFILE'] ?? env['HOME'];
    if (home == null) return const [];

    final wanted = projectPath.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();
    final sep = Platform.pathSeparator;
    final brainDirs = [
      Directory('$home${sep}.gemini${sep}antigravity-ide${sep}brain'),
      Directory('$home${sep}.gemini${sep}antigravity${sep}brain'),
    ];

    final candidateFiles = <File>[];
    for (final brainDir in brainDirs) {
      if (!await brainDir.exists()) continue;
      try {
        final subDirs = brainDir.listSync().whereType<Directory>();
        for (final dir in subDirs) {
          final tf = File('${dir.path}${sep}.system_generated${sep}logs${sep}transcript.jsonl');
          if (await tf.exists()) {
            candidateFiles.add(tf);
          }
        }
      } catch (_) {}
    }

    if (candidateFiles.isEmpty) return const [];

    // Sort by modified time descending (newest first)
    try {
      candidateFiles.sort((a, b) {
        return b.lastModifiedSync().compareTo(a.lastModifiedSync());
      });
    } catch (_) {}

    final memories = <Map<String, dynamic>>[];
    int agMemCount = 0;

    for (final file in candidateFiles.take(4)) {
      try {
        final len = await file.length();
        final readLen = len > 200 * 1024 ? 200 * 1024 : len;
        final startOffset = len - readLen;

        final handle = await file.open();
        await handle.setPosition(startOffset);
        final bytes = await handle.read(readLen);
        await handle.close();

        final text = utf8.decode(bytes, allowMalformed: true);
        final normWanted = wanted;
        final backWanted = wanted.replaceAll('/', '\\\\');
        final singleBack = wanted.replaceAll('/', '\\');
        final lowerText = text.toLowerCase();

        final matchesProject = lowerText.contains(normWanted) ||
            lowerText.contains(backWanted) ||
            lowerText.contains(singleBack);
        if (!matchesProject) continue;

        final lines = text.split('\n');
        for (final line in lines.reversed) {
          final trimmed = line.trim();
          if (trimmed.isEmpty || !trimmed.contains('"PLANNER_RESPONSE"')) continue;

          try {
            final decoded = jsonDecode(trimmed);
            if (decoded is! Map<String, dynamic>) continue;
            if (decoded['type'] != 'PLANNER_RESPONSE') continue;

            final thinking = decoded['thinking']?.toString().trim();
            if (thinking == null || thinking.length < 15) continue;

            final cleanThinking = thinking.replaceAll(RegExp(r'\s+'), ' ').trim();
            final title = cleanThinking.length > 80
                ? '${cleanThinking.substring(0, 80)}...'
                : cleanThinking;

            if (memories.any((m) => m['title'] == title)) continue;

            agMemCount++;
            memories.add({
              'id': 'mem_antigravity_reasoning_$agMemCount',
              'title': title,
              'category': 'Antigravity Reasoning',
              'icon': 'brain',
              'lastObserved': 'Antigravity Session',
              'details': cleanThinking,
              'plainLanguageExplanation': cleanThinking,
              'isCapturedInstruction': false,
              'isAgentMemory': true,
              'isDshMemory': true,
              'agent': 'Antigravity',
            });

            if (agMemCount >= 10) break;
          } catch (_) {}
        }
      } catch (_) {}

      if (agMemCount >= 10) break;
    }

    return memories;
  }

  static String _thousands(int value) {
    final digits = value.abs().toString();
    final out = StringBuffer(value < 0 ? '-' : '');
    for (int i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
      out.write(digits[i]);
    }
    return out.toString();
  }

  /// Commands defined in package.json, so an agent knows how to build and test.
  static Future<List<String>> _readRunnableScripts(String projectPath) async {
    final file = File('$projectPath${Platform.pathSeparator}package.json');
    if (!await file.exists()) return const [];
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map && decoded['scripts'] is Map) {
        return (decoded['scripts'] as Map).keys.map((k) => k.toString()).toList();
      }
    } catch (_) {}
    return const [];
  }

  // ===========================================================================
  // 2. DECISION MINING
  //
  // Reads the project itself and reports only choices it can actually prove.
  // No decision is emitted without a file, a manifest line, or a directory
  // behind it, so two different projects never produce the same list.
  //
  // Mining touches source files, so the result is cached against a cheap
  // fingerprint and only recomputed when the project's shape really changes.
  // ===========================================================================


  /// Files whose contents decide what gets mined. A change to any of them
  /// invalidates the cache.
  static const List<String> _decisionSignalFiles = [
    'pubspec.yaml',
    'package.json',
    'requirements.txt',
    'pyproject.toml',
    'Cargo.toml',
    'go.mod',
    'analysis_options.yaml',
    'tsconfig.json',
    'Dockerfile',
    '.gitignore',
    'LICENSE',
  ];

  static Future<String> _buildDecisionFingerprint(
    String projectPath,
    Map<String, dynamic> gitInfo,
  ) async {
    final parts = <String>[projectPath, gitInfo['branch']?.toString() ?? ''];

    for (final name in _decisionSignalFiles) {
      final file = File('$projectPath${Platform.pathSeparator}$name');
      try {
        final stat = await file.stat();
        if (stat.type == FileSystemEntityType.notFound) continue;
        parts.add('$name:${stat.modified.millisecondsSinceEpoch}:${stat.size}');
      } catch (_) {}
    }

    try {
      final dirs = Directory(projectPath)
          .listSync(recursive: false)
          .whereType<Directory>()
          .map((d) => d.path.split(Platform.pathSeparator).last)
          .toList()
        ..sort();
      parts.add('dirs:${dirs.join(",")}');
    } catch (_) {}

    return parts.join('|');
  }


  // --- How the project is being worked on right now --------------------------







  // --- Import index ----------------------------------------------------------

  static const Set<String> _sourceExtensions = {
    'dart', 'js', 'jsx', 'ts', 'tsx', 'py', 'go', 'rs', 'vue', 'svelte', 'kt',
    'swift', 'rb', 'java',
  };

  /// One pass over the source, feeding both the memories and the decisions.
  ///
  /// Reading every file twice for two features would double the cost of a scan
  /// that runs every three seconds, so the walk happens once and the result is
  /// cached against the same fingerprint the decisions use.
  static String? _indexFingerprint;
  static _SourceIndex? _cachedIndex;

  static Future<_SourceIndex> _buildSourceIndex(
    String projectPath, [
    List<FileSystemEntity>? projectEntries,
  ]) async {
    final fingerprint = await _buildDecisionFingerprint(projectPath, const {});
    final cached = _cachedIndex;
    if (cached != null && fingerprint == _indexFingerprint) return cached;

    final imports = <String, List<String>>{};
    final locByFile = <String, int>{};
    final filesByExtension = <String, int>{};
    final filesByFolder = <String, List<String>>{};
    final todos = <String>[];
    final urls = <String>{};
    final envVars = <String>{};
    int totalLines = 0;
    int filesRead = 0;
    const fileBudget = 600;

    final importPattern = RegExp(
      r'''(?:import\s+['"]([^'"]+)['"])'''
      r'''|(?:from\s+['"]([^'"]+)['"])'''
      r'''|(?:require\(\s*['"]([^'"]+)['"])'''
      r'''|(?:^\s*(?:import|from)\s+([A-Za-z0-9_.]+))''',
      multiLine: true,
    );
    final todoPattern = RegExp(r'(?:TODO|FIXME|HACK|XXX)\b[:\s]*(.{0,70})');
    final urlPattern = RegExp(r'https?://[^\s"`)<>]+');
    final envPattern = RegExp(
      r'''process\.env\.([A-Z_][A-Z0-9_]*)'''
      r'''|getenv\(\s*['"]([A-Za-z_][A-Za-z0-9_]*)['"]'''
      r'''|String\.fromEnvironment\(\s*['"]([A-Za-z_][A-Za-z0-9_]*)['"]''',
    );

    try {
      final Iterable<FileSystemEntity> candidateEntities = projectEntries ??
          await Directory(projectPath)
              .list(recursive: true, followLinks: false)
              .toList();

      for (final entity in candidateEntities) {
        if (filesRead >= fileBudget) break;
        if (entity is! File) continue;

        final relative =
            entity.path.substring(projectPath.length).replaceAll('\\', '/');
        final segments = relative.split('/').map((s) => s.toLowerCase());
        if (segments.any(_ignoredDirectories.contains)) continue;

        final extension = relative.split('.').last.toLowerCase();
        if (!_sourceExtensions.contains(extension)) continue;

        String content;
        try {
          content = await entity.readAsString();
        } catch (_) {
          continue;
        }
        filesRead++;

        final path = relative.startsWith('/') ? relative.substring(1) : relative;
        final parts = path.split('/');
        final fileName = parts.last;

        final lineCount = '\n'.allMatches(content).length + 1;
        locByFile[path] = lineCount;
        totalLines += lineCount;
        filesByExtension[extension] = (filesByExtension[extension] ?? 0) + 1;

        if (parts.length > 1) {
          filesByFolder
              .putIfAbsent(parts.take(parts.length - 1).join('/'), () => [])
              .add(fileName);
        }

        // Imports live at the top; the rest of the file cannot contain one.
        final head = content.length > 4000 ? content.substring(0, 4000) : content;
        for (final match in importPattern.allMatches(head)) {
          final target =
              match.group(1) ?? match.group(2) ?? match.group(3) ?? match.group(4);
          if (target == null || target.isEmpty) continue;

          final package = _packageNameFromImport(target);
          if (package == null) continue;

          final files = imports.putIfAbsent(package, () => <String>[]);
          if (files.length < 8 && !files.contains(path)) files.add(path);
        }

        if (todos.length < 40) {
          for (final match in todoPattern.allMatches(content)) {
            final note = match.group(1)?.trim() ?? '';
            todos.add(note.isEmpty ? fileName : '$fileName: $note');
            if (todos.length >= 40) break;
          }
        }

        for (final match in urlPattern.allMatches(content)) {
          if (urls.length >= 12) break;
          // Keep the host and port; the path is noise, the host is the fact.
          final uri = Uri.tryParse(match.group(0)!);
          if (uri == null || uri.host.isEmpty) continue;
          // A host built by string interpolation is code, not an address.
          if (uri.host.contains(r'$') || uri.host.contains('{')) continue;
          if (uri.host.contains('schema') || uri.host.contains('w3.org')) continue;
          urls.add(uri.hasPort ? '${uri.host}:${uri.port}' : uri.host);
        }

        for (final match in envPattern.allMatches(content)) {
          final name = match.group(1) ?? match.group(2) ?? match.group(3);
          if (name != null && envVars.length < 20) envVars.add(name);
        }
      }
    } catch (_) {}

    final index = _SourceIndex(
      imports: imports,
      locByFile: locByFile,
      filesByExtension: filesByExtension,
      filesByFolder: filesByFolder,
      todos: todos,
      urls: urls,
      envVars: envVars,
      totalLines: totalLines,
    );

    _indexFingerprint = fingerprint;
    _cachedIndex = index;
    return index;
  }

  /// Reduces an import target to the package it belongs to, or null for
  /// relative imports.
  static String? _packageNameFromImport(String target) {
    if (target.startsWith('.') || target.startsWith('/')) return null;

    var name = target;
    if (name.startsWith('package:')) name = name.substring(8);
    if (name.startsWith('dart:')) return null;

    final segments = name.split('/');
    if (segments.isEmpty) return null;

    // Scoped npm packages keep two segments: @scope/name
    if (segments[0].startsWith('@') && segments.length > 1) {
      return '${segments[0]}/${segments[1]}'.toLowerCase();
    }

    return segments[0].split('.').first.toLowerCase();
  }

  /// Builds the evidence bundle the decision engine reasons from.
  ///
  /// Everything here is read from the project that is actually connected. The
  /// engine is given lookups rather than raw git access so it stays a pure
  /// analyser and the scanner keeps ownership of process spawning and caching.
  static Future<ProjectSignals> _buildProjectSignals({
    required String projectPath,
    required String projectName,
    required String techStack,
    required Map<String, dynamic> packageConfig,
    required Map<String, dynamic> gitInfo,
    required List<Map<String, dynamic>> gitCommits,
    required List<String> keyFiles,
    _SourceIndex? sourceIndex,
  }) async {
    final index = sourceIndex ?? await _buildSourceIndex(projectPath);

    // Split "name (version)" back into a usable map.
    final dependencies = <String, String>{};
    for (final raw in (packageConfig['detectedDependencies'] as List<String>?) ??
        const <String>[]) {
      final name = raw.split(RegExp(r'[ (>=<~^\[]')).first.trim().toLowerCase();
      if (name.isEmpty) continue;
      final version = RegExp(r'\(([^)]+)\)').firstMatch(raw)?.group(1)?.trim() ?? '';
      dependencies[name] = version;
    }

    final rootDirectories = <String>[];
    try {
      rootDirectories.addAll(
        Directory(projectPath)
            .listSync(recursive: false)
            .whereType<Directory>()
            .map((d) => d.path.split(Platform.pathSeparator).last),
      );
    } catch (_) {}

    return ProjectSignals(
      projectPath: projectPath,
      projectName: projectName,
      techStack: techStack,
      dependencies: dependencies,
      imports: index.imports,
      locByFile: index.locByFile,
      filesByFolder: index.filesByFolder,
      rootFiles: keyFiles,
      rootDirectories: rootDirectories,
      gitCommits: gitCommits,
      gitInfo: gitInfo,
      insideGitRepo: _isInsideGitRepo(projectPath),
      introducedBy: (needle, file) => _introducingCommit(projectPath, needle, file),
      addedBy: (path) => _addingCommit(projectPath, path),
    );
  }

  // --- Library decisions -----------------------------------------------------





  // --- Runtime & language version -------------------------------------------


  // --- Folder structure ------------------------------------------------------


  // --- Platform targets ------------------------------------------------------


  // --- Tooling ---------------------------------------------------------------



  // --- Why a decision was made -----------------------------------------------
  //
  // A decision is only useful to a developer if it says why. The honest source
  // of "why" is the commit that introduced the thing, written by whoever made
  // the call. These helpers dig that out of git rather than inventing a reason.

  /// The commit that first put [needle] into [file].
  ///
  /// Git's pickaxe (`-S`) finds commits that changed how many times a string
  /// appears, so the oldest hit is where a dependency or setting came from.
  static Map<String, String>? _introducingCommit(
    String projectPath,
    String needle,
    String file,
  ) {
    if (!_isInsideGitRepo(projectPath)) return null;

    final key = '$projectPath|S|$file|$needle';
    if (_originCache.containsKey(key)) return _originCache[key];

    Map<String, String>? origin;
    try {
      final result = Process.runSync(
        'git',
        [
          'log', '-S', needle, '--pretty=format:%h|%an|%s|%ad',
          '--date=short', '--', file,
        ],
        workingDirectory: projectPath,
      );
      if (result.exitCode == 0) {
        final lines = (result.stdout as String)
            .trim()
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .toList();
        // Oldest match last: that is where it entered the project.
        if (lines.isNotEmpty) origin = _parseOrigin(lines.last);
      }
    } catch (_) {}

    _originCache[key] = origin;
    return origin;
  }

  /// The commit that added [path] to the project.
  static Map<String, String>? _addingCommit(String projectPath, String path) {
    if (!_isInsideGitRepo(projectPath)) return null;

    final key = '$projectPath|A|$path';
    if (_originCache.containsKey(key)) return _originCache[key];

    Map<String, String>? origin;
    try {
      final result = Process.runSync(
        'git',
        [
          'log', '--diff-filter=A', '--pretty=format:%h|%an|%s|%ad',
          '--date=short', '--', path,
        ],
        workingDirectory: projectPath,
      );
      if (result.exitCode == 0) {
        final lines = (result.stdout as String)
            .trim()
            .split('\n')
            .where((l) => l.trim().isNotEmpty)
            .toList();
        if (lines.isNotEmpty) origin = _parseOrigin(lines.last);
      }
    } catch (_) {}

    _originCache[key] = origin;
    return origin;
  }

  static final Map<String, Map<String, String>?> _originCache = {};

  static Map<String, String>? _parseOrigin(String line) {
    final parts = line.split('|');
    if (parts.length < 4) return null;
    return {
      'hash': parts[0].trim(),
      'author': parts[1].trim(),
      'message': parts[2].trim(),
      'date': parts[3].trim(),
    };
  }



  // --- Decision records the team wrote themselves ----------------------------



  // --- Further settled decisions ---------------------------------------------










  // --- Version control -------------------------------------------------------


  // --- Licence ---------------------------------------------------------------



  /// Development processes actually running on this machine.
  ///
  /// This used to assert three agents unconditionally: default process ids of
  /// 4912 and 6124, memory readings of "184 MB" and "96 MB", CPU figures of
  /// "2.4%" that were never measured, a permissions map nothing set, and the
  /// name "Antigravity AI Agent (Gemini 3.6 Flash)" claimed whenever code.exe
  /// or node.exe happened to be running. A process that is not running is now
  /// absent rather than reported as idle, and every field here was read from
  /// the system.
  static Future<List<Map<String, dynamic>>> _detectActiveAgents(
    String projectPath,
    Map<String, dynamic> agentMetadata,
  ) async {
    final agents = <Map<String, dynamic>>[];

    // Kravinn's own process. Its id needs no lookup and the server really is
    // listening, so this is the one entry that is always true.
    agents.add({
      'id': 'kravinn_desktop',
      'name': 'Kravinn Desktop',
      'type': 'Telemetry server',
      'status': 'Active',
      'pid': '$pid',
      'workingTask': 'Serving this project over TLS on port 8080',
    });

    // Ask only about the development tools this feature reports on. Listing
    // every process would hand us the user's entire running software inventory
    // — browsers, banking apps, everything — which we have no reason to see.
    // Querying one image name at a time keeps that data out of the process
    // rather than reading it and discarding it afterwards.
    const watched = <String, String>{
      'code.exe': 'Visual Studio Code',
      'node.exe': 'Node.js',
      'dart.exe': 'Dart',
      'flutter.exe': 'Flutter',
      'python.exe': 'Python',
    };

    if (!Platform.isWindows) return agents;

    // The task the user marked in progress, if they keep a task list at all.
    // Absent when they do not, rather than a sentence we wrote for them.
    final String? currentTask = await _inProgressTask(projectPath);

    for (final entry in watched.entries) {
      final output = await _tasklistFor(entry.key);
      if (output == null) continue;

      final process = _firstProcessIn(output, entry.key);
      if (process == null) continue;

      final agent = <String, dynamic>{
        'id': entry.key.replaceAll('.exe', ''),
        'name': entry.value,
        'type': 'Development process',
        'status': 'Running',
        'pid': process.processId,
      };
      final memoryMb = process.memoryMb;
      if (memoryMb != null) agent['memoryUsage'] = '$memoryMb MB';
      if (currentTask != null) agent['workingTask'] = currentTask;

      agents.add(agent);
    }

    return agents;
  }

  /// The first process matching [imageName] in `tasklist` CSV output.
  ///
  /// Returns null when the image is not running, which `tasklist` reports as a
  /// human-readable line rather than an empty result.
  static _RunningProcess? _firstProcessIn(String output, String imageName) {
    for (final line in output.split('\n')) {
      final parts = line.split('","');
      if (parts.length < 5) continue;

      final name = parts[0].replaceAll('"', '').toLowerCase();
      if (name != imageName) continue;

      final memKb = int.tryParse(
        parts[4].replaceAll('"', '').replaceAll(' K', '').replaceAll(',', '').trim(),
      );

      return _RunningProcess(
        processId: parts[1].replaceAll('"', '').trim(),
        memoryMb: (memKb == null || memKb <= 0) ? null : (memKb / 1024).round(),
      );
    }
    return null;
  }

  /// The line the user has marked in progress in task.md, if there is one.
  static Future<String?> _inProgressTask(String projectPath) async {
    try {
      final taskFile = File('$projectPath${Platform.pathSeparator}task.md');
      if (!await taskFile.exists()) return null;

      final lines = await taskFile.readAsLines();
      final marked = lines.firstWhere(
        (l) => l.contains('[/]') || (l.contains('[ ]') && !l.contains('completed')),
        orElse: () => '',
      );

      final cleaned = marked
          .replaceAll('[/]', '')
          .replaceAll('[ ]', '')
          .replaceAll('`', '')
          .replaceAll('-', '')
          .trim();
      return cleaned.isEmpty ? null : cleaned;
    } catch (_) {
      return null;
    }
  }

  /// A report of what the scan found and what the local agents actually spent
  /// on this project.
  ///
  /// The previous version invented most of what it displayed: a completion
  /// score that began at 75 and rose for the mere presence of a manifest,
  /// deliverables carrying scores of 100% and 95% that nothing measured, and an
  /// agent cost matrix whose token counts were the file count times 420, whose
  /// costs were that figure times 0.000012, and whose durations (14m 20s),
  /// retry counts and 85%-AI-to-15%-human splits were typed in by hand. It also
  /// named an agent that was never detected. Spend now comes from
  /// TokenTelemetryService, which reads the agents' own transcripts, and a
  /// figure that cannot be measured is absent rather than guessed.
  static Future<Map<String, dynamic>> _generateCompletionAudit({
    required String projectPath,
    required String projectName,
    required String techStack,
    required int totalFiles,
    required int totalLinesOfCode,
    required Map<String, dynamic> gitInfo,
    required List<String> keyFiles,
    required List<Map<String, dynamic>> autoMemories,
    required List<Map<String, dynamic>> exactDecisions,
    required List<Map<String, dynamic>> activeAgents,
    required Map<String, dynamic> packageConfig,
  }) async {
    final String timestamp = DateTime.now().toIso8601String().substring(0, 10);
    final String? commitHash = gitInfo['latestCommit']?['hash']?.toString();
    final detectedDeps =
        (packageConfig['detectedDependencies'] as List<String>?) ?? const [];

    // The entrypoint, only if one of the recognised names is really present.
    const entryNames = {
      'main.dart', 'index.js', 'server.js', 'app.py',
      'index.ts', 'main.go', 'main.rs', 'index.html',
    };
    String? entryPoint;
    for (final f in keyFiles) {
      if (entryNames.contains(f.toLowerCase())) {
        entryPoint = f;
        break;
      }
    }

    // Real spend, from the agents' own transcripts, scoped to this folder.
    Map<String, dynamic> spend = const {};
    try {
      spend = await TokenTelemetryService.shared.summary(
        projectKey: TokenTelemetryService.projectKeyForPath(projectPath),
      );
    } catch (_) {
      // No transcripts, or unreadable. The report simply carries no spend.
    }

    final agentSpend = <Map<String, dynamic>>[];
    final byAgent = spend['byAgent'];
    if (byAgent is Map) {
      byAgent.forEach((key, value) {
        if (value is! Map) return;

        final tokens = (value['totalTokens'] as num?)?.toInt() ?? 0;
        if (tokens == 0) return; // nothing spent here, so no row for it

        final sessions = (value['sessionCount'] as num?)?.toInt() ?? 0;
        final cost = (value['estimatedCostUsd'] as num?)?.toDouble() ?? 0;
        final models = (value['models'] as List?)
                ?.map((m) => m.toString())
                .where((m) => m.isNotEmpty)
                .toList() ??
            const <String>[];
        // byAgent carries no timestamp of its own, so the scoped summary's is
        // used as the fallback — it belongs to this agent whenever the project
        // has only one, which is the ordinary case. Without it every agent
        // reported Idle while it was actively working.
        final lastActivity = (value['lastActivity'] ?? spend['lastActivity'])
            ?.toString();

        agentSpend.add({
          'agentName': value['displayName']?.toString() ?? key.toString(),
          'section': projectName,
          'status': _isRecent(lastActivity) ? 'Active' : 'Idle',
          // Numbers, not strings. A count is a metric, and the export gate
          // withholds any *string* whose field name mentions a token.
          'tokensUsed': tokens,
          'costUSD': cost,
          'pricingKnown': value['pricingKnown'] == true,
          'sessionCount': sessions,
          'models': models,
          if (lastActivity != null) 'lastActivity': lastActivity,
          'summary': _spendSentence(
            sessions: sessions,
            tokens: tokens,
            models: models,
          ),
        });
      });
      agentSpend.sort((a, b) =>
          (b['tokensUsed'] as int).compareTo(a['tokensUsed'] as int));
    }

    // Where that spend went, by folder, straight from the same source.
    final sectionSpend = <Map<String, dynamic>>[];
    final bySection = spend['bySection'];
    if (bySection is Map) {
      bySection.forEach((key, value) {
        if (value is! Map) return;
        final tokens = (value['totalTokens'] as num?)?.toInt() ?? 0;
        if (tokens == 0) return;
        sectionSpend.add({
          'section': key.toString(),
          'tokensUsed': tokens,
          'costUSD': (value['estimatedCostUsd'] as num?)?.toDouble() ?? 0,
          'turnCount': (value['turnCount'] as num?)?.toInt() ?? 0,
        });
      });
      sectionSpend.sort((a, b) =>
          (b['tokensUsed'] as int).compareTo(a['tokensUsed'] as int));
    }

    final totalTokens = (spend['totalTokens'] as num?)?.toInt() ?? 0;
    final totalCost = (spend['estimatedCostUsd'] as num?)?.toDouble() ?? 0;

    // A plain-text version of exactly the same figures, for the report the
    // phone can save. Nothing appears here that is not above.
    final report = StringBuffer()
      ..writeln('KRAVINN PROJECT REPORT')
      ..writeln('Generated $timestamp')
      ..writeln('')
      ..writeln('Project          $projectName')
      ..writeln('Tech stack       $techStack')
      ..writeln('Files            $totalFiles')
      ..writeln('Lines of code    $totalLinesOfCode');
    if (entryPoint != null) report.writeln('Entrypoint       $entryPoint');
    if (commitHash != null) report.writeln('Latest commit    $commitHash');
    report
      ..writeln('Dependencies     ${detectedDeps.length}')
      ..writeln('Recorded facts   ${autoMemories.length}')
      ..writeln('Decisions        ${exactDecisions.length}')
      ..writeln('Processes seen   ${activeAgents.length}');

    if (detectedDeps.isNotEmpty) {
      report
        ..writeln('')
        ..writeln('DEPENDENCIES');
      for (final dep in detectedDeps.take(8)) {
        report.writeln('  $dep');
      }
      if (detectedDeps.length > 8) {
        report.writeln('  and ${detectedDeps.length - 8} more');
      }
    }

    report
      ..writeln('')
      ..writeln('AGENT SPEND');
    if (agentSpend.isEmpty) {
      report.writeln('  No agent transcripts found for this project.');
    } else {
      report.writeln('  Total  $totalTokens tokens, '
          '\$${totalCost.toStringAsFixed(2)}');
      for (final agent in agentSpend) {
        report.writeln('  ${agent['agentName']}  '
            '${agent['tokensUsed']} tokens, '
            '\$${(agent['costUSD'] as double).toStringAsFixed(2)}, '
            '${agent['sessionCount']} sessions');
      }

      if (sectionSpend.isNotEmpty) {
        report
          ..writeln('')
          ..writeln('BY FOLDER');
        for (final section in sectionSpend.take(10)) {
          report.writeln('  ${section['section']}  '
              '${section['tokensUsed']} tokens');
        }
      }
    }

    return {
      'auditDate': timestamp,
      'projectName': projectName,
      'techStack': techStack,
      'totalFiles': totalFiles,
      'totalLinesOfCode': totalLinesOfCode,
      if (entryPoint != null) 'entryPoint': entryPoint,
      if (commitHash != null) 'commitHash': commitHash,
      'dependencyCount': detectedDeps.length,
      'dependencies': detectedDeps.take(8).toList(),
      'memoryCount': autoMemories.length,
      'decisionCount': exactDecisions.length,
      'processCount': activeAgents.length,
      // Numbers so they survive the export gate, which reads a *string* naming
      // a token as a credential.
      'totalTokensUsed': totalTokens,
      'totalCostUSD': totalCost,
      'pricingKnown': spend['pricingKnown'] == true,
      'agentCostMatrix': agentSpend,
      'sectionSpend': sectionSpend,
      'summaryReportText': report.toString(),
    };
  }

  /// Whether [iso8601] is recent enough to call an agent active.
  ///
  /// Three minutes is the window TokenTelemetryService uses for the current
  /// run, so the two agree rather than each keeping its own idea of now.
  static bool _isRecent(String? iso8601) {
    if (iso8601 == null) return false;
    final at = DateTime.tryParse(iso8601);
    if (at == null) return false;
    return DateTime.now().toUtc().difference(at.toUtc()) <
        const Duration(minutes: 3);
  }

  /// One sentence of real figures for an agent's spend.
  static String _spendSentence({
    required int sessions,
    required int tokens,
    required List<String> models,
  }) {
    final parts = <String>[
      '$sessions ${sessions == 1 ? 'session' : 'sessions'}',
      '$tokens ${tokens == 1 ? 'token' : 'tokens'}',
    ];
    if (models.isNotEmpty) {
      parts.add(models.length == 1
          ? models.single
          : '${models.take(models.length - 1).join(', ')} and ${models.last}');
    }
    return '${parts.join(', ')}.';
  }

  /// Whether [path] sits inside a git repository, wherever its root may be.
  ///
  /// A scanned project is very often a folder inside a larger repository — one
  /// app in a workspace of several. Requiring a `.git` directory in the folder
  /// itself meant those projects reported no git activity at all.
  static final Map<String, bool> _gitScopeCache = {};

  static bool _isInsideGitRepo(String path) {
    final cached = _gitScopeCache[path];
    if (cached != null) return cached;

    bool inside = false;
    try {
      final result = Process.runSync(
        'git',
        ['rev-parse', '--is-inside-work-tree'],
        workingDirectory: path,
      );
      inside = result.exitCode == 0 &&
          (result.stdout as String).trim() == 'true';
    } catch (_) {}

    _gitScopeCache[path] = inside;
    return inside;
  }

  /// Human-readable age of a timestamp, used everywhere a time is shown.
  static String _timeAgoLabel(DateTime when) {
    final diff = DateTime.now().difference(when);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  /// 5a. Extract REAL git commits from the project's git history.
  static Future<List<Map<String, dynamic>>> _extractRealGitCommits(String projectPath) async {
    final List<Map<String, dynamic>> commits = [];
    if (!_isInsideGitRepo(projectPath)) return commits;

    try {
      // `-- .` limits the log to commits that touched this folder, so a project
      // inside a shared repository never reports a sibling project's work.
      final result = Process.runSync(
        'git',
        ['log', '-20', '--pretty=format:%h|%an|%s|%ad|%ai', '--date=short', '--', '.'],
        workingDirectory: projectPath,
      );
      if (result.exitCode == 0) {
        final lines = (result.stdout as String).trim().split('\n');
        for (final line in lines) {
          if (line.trim().isEmpty) continue;
          final parts = line.split('|');
          if (parts.length >= 5) {
            commits.add({
              'hash': parts[0].trim(),
              'author': parts[1].trim(),
              'message': parts[2].trim(),
              'date': parts[3].trim(),
              'fullDate': parts[4].trim(),
            });
          }
        }
      }
    } catch (e) {
      debugPrint('Error extracting git commits: \$e');
    }
    return commits;
  }

  /// 5b. Extract REAL file change stats using git diff --stat and recent modifications.
  static Future<List<Map<String, dynamic>>> _extractRealProgressFiles(
    String projectPath,
    List<Map<String, dynamic>> recentModifications,
  ) async {
    final List<Map<String, dynamic>> files = [];

    if (_isInsideGitRepo(projectPath)) {
      try {
        // `--relative` reports paths relative to this folder, and `-- .` keeps
        // the log to commits that touched it. Each commit's timestamp is
        // emitted first so every file can be ordered by when it really changed.
        final result = Process.runSync(
          'git',
          [
            'log', '-5', '--pretty=format:@@%at', '--stat', '--stat-width=200',
            '--relative', '--', '.',
          ],
          workingDirectory: projectPath,
        );
        if (result.exitCode == 0) {
          final stdout = (result.stdout as String);
          final linePattern = RegExp(r'^\s*(.+?)\s+\|\s+(\d+)\s+([+-]+)');
          final seen = <String>{};
          DateTime? commitTime;

          for (final line in stdout.split('\n')) {
            if (line.startsWith('@@')) {
              final epoch = int.tryParse(line.substring(2).trim());
              commitTime = epoch == null
                  ? null
                  : DateTime.fromMillisecondsSinceEpoch(epoch * 1000);
              continue;
            }

            final match = linePattern.firstMatch(line);
            if (match == null) continue;

            final filePath = match.group(1)!.trim();
            if (seen.contains(filePath)) continue;
            seen.add(filePath);

            final changesStr = match.group(3) ?? '';
            final additions = changesStr.split('').where((c) => c == '+').length;
            final deletions = changesStr.split('').where((c) => c == '-').length;
            final stamp = commitTime ?? DateTime.now();

            files.add({
              'name': filePath.split('/').last,
              'path': filePath,
              'additions': '+$additions',
              'deletions': deletions > 0 ? '-$deletions' : '',
              'totalChanges': match.group(2)?.trim() ?? '0',
              'modified': stamp.toIso8601String(),
              'timeAgo': _timeAgoLabel(stamp),
              'sortMs': stamp.millisecondsSinceEpoch,
            });
            if (files.length >= 15) break;
          }
        }
      } catch (e) {
        debugPrint('Error extracting progress files: $e');
      }
    }

    // Always include filesystem-tracked recently modified files
    // This ensures data is available even without git
    if (recentModifications.isNotEmpty) {
      final seen = files.map((f) => f['path']?.toString() ?? '').toSet();
      for (final mod in recentModifications.take(40)) {
        final fullPath = mod['path']?.toString() ?? '';
        if (seen.contains(fullPath)) continue;
        seen.add(fullPath);
        final fileName = fullPath.split('/').last;
        if (fileName.contains('GeneratedPluginRegistrant') ||
            fileName.startsWith('.flutter-plugins') ||
            fileName == '.DS_Store' ||
            fileName == 'thumbs.db') {
          continue;
        }
        final ext = fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
        final sizeBytes = (mod['size'] as int?) ?? 0;
        final modifiedStr = mod['modified']?.toString() ?? '';

        // Human-readable file size
        String sizeLabel;
        if (sizeBytes >= 1024 * 1024) {
          sizeLabel = '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
        } else if (sizeBytes >= 1024) {
          sizeLabel = '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
        } else {
          sizeLabel = '$sizeBytes bytes';
        }

        // Human-readable time
        String timeAgo = '';
        int sortMs = 0;
        if (modifiedStr.isNotEmpty) {
          try {
            final modTime = DateTime.parse(modifiedStr);
            timeAgo = _timeAgoLabel(modTime);
            sortMs = modTime.millisecondsSinceEpoch;
          } catch (_) {}
        }

        final meta = _describeFileChange(fileName, ext, fullPath, sizeLabel, timeAgo);

        files.add({
          'name': fileName,
          'heading': meta['heading'],
          'path': fullPath,
          'additions': '',
          'deletions': '',
          'totalChanges': sizeLabel,
          'modified': modifiedStr,
          'timeAgo': timeAgo,
          'extension': ext,
          'sizeBytes': sizeBytes,
          'sizeLabel': sizeLabel,
          'description': meta['description'],
          'sortMs': sortMs,
        });
      }
    }

    // Newest first, whichever source it came from. Previously every file from
    // the last five commits was listed ahead of everything on disk, so a file
    // the user had just saved could sit below week-old commit content.
    files.sort((a, b) {
      final msA = (a['sortMs'] as int?) ?? 0;
      final msB = (b['sortMs'] as int?) ?? 0;
      return msB.compareTo(msA);
    });

    return files;
  }

  /// Generate matching plain-language heading and description for a file change.
  static Map<String, String> _describeFileChange(String fileName, String ext, String path, String sizeLabel, String timeAgo) {
    final lowerName = fileName.toLowerCase();
    final lowerPath = path.toLowerCase();

    String heading = 'Codebase Source File';
    String desc = 'Source code file contributing to workspace functionality.';

    if (lowerName == 'project_scanner_service.dart') {
      heading = 'Desktop Telemetry & Filesystem Scanner';
      desc = 'Background engine watching project files, git modifications, codebase rules, and streaming telemetry to mobile.';
    } else if (lowerName == 'desktop_home_screen.dart') {
      heading = 'Desktop Home GUI & REST Host';
      desc = 'Hosts desktop user interface, QR pairing PIN, device status monitor, and local HTTP REST server on port 8080.';
    } else if (lowerName == 'projects_screen.dart') {
      heading = 'Mobile Workspace UI & Telemetry Screen';
      desc = 'Main Flutter mobile dashboard rendering Progress, Files, Timeline, and Project Memory tabs with live sync.';
    } else if (lowerName == 'project_details.dart') {
      heading = 'Telemetry Data Model & JSON Payload';
      desc = 'Encapsulates project stats, file modification logs, git history, auto-memories, and active agent telemetry.';
    } else if (lowerName == 'task.md') {
      heading = 'AI Agent Execution Task Checklist';
      desc = 'Tracks active autonomous agent development checklist, completed steps, and live workflow progress.';
    } else if (lowerName == 'implementation_plan.md') {
      heading = 'Architecture & Implementation Plan';
      desc = 'Outlines technical design, affected file components, and verification steps for feature tasks.';
    } else if (lowerName == 'walkthrough.md') {
      heading = 'Change Walkthrough & Verification';
      desc = 'Summarizes completed project changes, UI screenshots, and validation test results.';
    } else if (lowerName == 'pubspec.yaml') {
      heading = 'Flutter Dependencies & Package Manifest';
      desc = 'Defines Flutter library dependencies, asset paths, font declarations, and build constraints.';
    } else if (lowerName == 'package.json') {
      heading = 'Node.js Package Manifest & Scripts';
      desc = 'Manages npm package dependencies, framework scripts, and build environment configuration.';
    } else if (lowerName == 'main.dart') {
      heading = 'App Entry Point & Theme Bootstrap';
      desc = 'Initializes Flutter application root widget, sets up MaterialApp, and configures glassmorphism app theme.';
    } else if (lowerPath.contains('/screens/') || lowerPath.contains('/pages/')) {
      heading = '${fileName.split('.').first} Screen View Component';
      desc = 'User interface screen layer managing responsive layout, user interactions, and view state.';
    } else if (lowerPath.contains('/widgets/') || lowerPath.contains('/components/')) {
      heading = '${fileName.split('.').first} Visual UI Widget';
      desc = 'Reusable visual component providing glassmorphism aesthetics and UI element formatting.';
    } else if (lowerPath.contains('/services/') || lowerPath.contains('/api/')) {
      heading = '${fileName.split('.').first} Service & Network Layer';
      desc = 'Handles asynchronous REST requests, background data polling, and business logic execution.';
    } else if (lowerPath.contains('/models/')) {
      heading = '${fileName.split('.').first} Data Model Schema';
      desc = 'Defines strong data structures, JSON serialization logic, and domain data entities.';
    } else if (lowerPath.contains('/theme/') || lowerPath.contains('/styles/')) {
      heading = '${fileName.split('.').first} Styling & Theme Tokens';
      desc = 'Configures color palettes, typography scales, glassmorphism decorations, and visual tokens.';
    } else {
      switch (ext) {
        case 'dart':
          heading = '$fileName (Dart Source File)';
          desc = 'Dart logic module located in $path ($sizeLabel, $timeAgo).';
          break;
        case 'js':
        case 'ts':
        case 'tsx':
        case 'jsx':
          heading = '$fileName (JavaScript/TypeScript File)';
          desc = 'Frontend script module located in $path ($sizeLabel, $timeAgo).';
          break;
        case 'json':
        case 'yaml':
        case 'yml':
          heading = '$fileName (Configuration File)';
          desc = 'System configuration file setting runtime variables and workspace properties.';
          break;
        case 'md':
          heading = '$fileName (Documentation File)';
          desc = 'Project documentation file providing context and implementation guidance.';
          break;
        default:
          heading = '$fileName File';
          desc = 'Codebase file located at $path ($sizeLabel, $timeAgo).';
      }
    }

    return {
      'heading': heading,
      'description': desc,
    };
  }

  // ===========================================================================
  // AGENT CONTROL: PENDING COMMAND EXTRACTION & VERDICT PERSISTENCE
  // ===========================================================================

  /// Reads `.dsh/pending_commands.json` and `.kravinn/pending_commands.json`
  /// and trajectory streams from the project directory.
  ///
  /// Every command is parsed into a normalized [CommandRequest] and evaluated
  /// by [SecurityPolicyEngine] for risk scoring and path boundary protection.
  ///
  /// Commands older than 5 minutes without a verdict are auto-expired.
  static Future<List<Map<String, dynamic>>> _extractPendingCommands(
    String projectPath,
  ) async {
    final sep = Platform.pathSeparator;
    final normPath = projectPath.replaceAll('\\', '/');
    final winPath = projectPath.replaceAll('/', '\\');

    // Search the project root AND common sub-directories (e.g. the
    // monorepo child 'kravinn') so commands are found no matter where
    // the agent or IDE writes them.
    final candidatePaths = <String>[
      '$projectPath${sep}.dsh${sep}pending_commands.json',
      '$projectPath${sep}.kravinn${sep}pending_commands.json',
      '$normPath/.dsh/pending_commands.json',
      '$normPath/.kravinn/pending_commands.json',
      '$winPath\\.dsh\\pending_commands.json',
      '$winPath\\.kravinn\\pending_commands.json',
    ];

    // Also probe one level of child directories for .dsh / .kravinn
    try {
      final rootDir = Directory(projectPath);
      if (await rootDir.exists()) {
        await for (final child in rootDir.list(followLinks: false)) {
          if (child is Directory) {
            final childNorm = child.path.replaceAll('\\', '/');
            candidatePaths.add('$childNorm/.dsh/pending_commands.json');
            candidatePaths.add('$childNorm/.kravinn/pending_commands.json');
          }
        }
      }
    } catch (_) {}

    final rawList = <Map<String, dynamic>>[];
    final knownIds = <String>{};
    final nowUtc = DateTime.now().toUtc();

    for (final path in candidatePaths) {
      final file = File(path);
      if (await file.exists()) {
        try {
          final content = await file.readAsString();
          if (content.trim().isNotEmpty) {
            final decoded = jsonDecode(content);
            if (decoded is List) {
              bool needsRewrite = false;
              for (final item in decoded) {
                if (item is! Map) continue;
                final cmd = Map<String, dynamic>.from(item);
                final id = cmd['id']?.toString() ?? cmd['commandId']?.toString() ?? '';

                // Auto-expire pending commands older than 30 minutes
                if (cmd['status'] == 'pending' && (cmd['proposedAt'] != null || cmd['timestamp'] != null)) {
                  try {
                    final timeStr = (cmd['proposedAt'] ?? cmd['timestamp']).toString();
                    final proposed = DateTime.parse(timeStr).toUtc();
                    final diffMinutes = nowUtc.difference(proposed).inMinutes;
                    if (diffMinutes >= 30) {
                      cmd['status'] = 'expired';
                      cmd['verdictAt'] = nowUtc.toIso8601String();
                      needsRewrite = true;
                    }
                  } catch (_) {}
                }

                if (id.isNotEmpty) {
                  if (!knownIds.contains(id)) {
                    knownIds.add(id);
                    rawList.add(cmd);
                  }
                } else {
                  rawList.add(cmd);
                }
              }

              if (needsRewrite) {
                try {
                  await file.writeAsString(
                    const JsonEncoder.withIndent('  ').convert(decoded),
                  );
                } catch (_) {}
              }
            }
          }
        } catch (e) {
          debugPrint('[Kravinn AgentCtrl] Error reading pending commands file: $e');
        }
      }
    }

    // Also scan DSH trajectory events for any tool_call events containing commands
    try {
      final trajEvents = await _extractDshTrajectoryEvents(projectPath);
      for (final event in trajEvents) {
        final type = event['type']?.toString() ?? '';
        if (type != 'tool_call' && type != 'command') continue;

        final tool = event['tool']?.toString() ?? '';
        if (tool.isNotEmpty && tool != 'run_command' && tool != 'terminal' && tool != 'shell') continue;

        final id = event['id']?.toString() ?? event['call_id']?.toString() ?? '';

        String cmdText = '';
        final args = event['args'];
        if (args is String && args.isNotEmpty) {
          cmdText = args;
        } else if (args is Map) {
          cmdText = args['command']?.toString() ??
              args['CommandLine']?.toString() ??
              args['cmd']?.toString() ??
              '';
        }
        if (cmdText.isEmpty) {
          cmdText = event['command']?.toString() ??
              event['cmd']?.toString() ?? '';
        }

        if (cmdText.isNotEmpty && (id.isEmpty || !knownIds.contains(id))) {
          final status = event['status']?.toString() ?? 'pending';
          final rawAgent = event['agent']?.toString();
          final agent = (rawAgent != null && rawAgent.isNotEmpty && rawAgent != 'DeepSeek Harness')
              ? rawAgent
              : 'AI Agent';
          final cwd = event['cwd']?.toString() ?? '';
          final proposedAt = event['timestamp']?.toString() ?? nowUtc.toIso8601String();

          final syntheticCmd = {
            'id': id.isNotEmpty ? id : 'traj_${cmdText.hashCode.abs()}',
            'agent': agent,
            'command': cmdText,
            'cwd': cwd,
            'proposedAt': proposedAt,
            'status': status,
          };
          if (id.isNotEmpty) knownIds.add(id);
          rawList.add(syntheticCmd);
        }
      }
    } catch (_) {}

    // Convert all raw command entries into normalized CommandRequest instances
    final normalizedCommands = <Map<String, dynamic>>[];
    for (final raw in rawList) {
      final req = CommandRequest.fromJson(raw, projectPath: projectPath);
      normalizedCommands.add(req.toJson());
    }

    debugPrint('[Kravinn AgentCtrl] Found ${normalizedCommands.length} total agent commands '
        '(${normalizedCommands.where((c) => c['status'] == 'pending').length} pending)');
    return normalizedCommands;
  }

  /// Registers a newly proposed agent command immediately into Kravinn's gate.
  static Future<Map<String, dynamic>> registerAgentCommand({
    required String projectPath,
    required String commandText,
    String? agent,
    String? cwd,
    String? toolName,
  }) async {
    final sep = Platform.pathSeparator;
    final targetDir = Directory('$projectPath${sep}.dsh');
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final pendingFile = File('$projectPath${sep}.dsh${sep}pending_commands.json');
    List decoded = [];
    if (await pendingFile.exists()) {
      try {
        final content = await pendingFile.readAsString();
        if (content.trim().isNotEmpty) {
          final parsed = jsonDecode(content);
          if (parsed is List) decoded = parsed;
        }
      } catch (_) {}
    }

    final req = CommandRequest.fromRaw(
      rawCommand: commandText,
      projectPath: projectPath,
      agentId: agent,
      cwd: cwd,
      toolName: toolName,
    );

    final reqJson = req.toJson();
    decoded.add(reqJson);

    await pendingFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(decoded),
    );

    debugPrint('[Kravinn AgentCtrl] Registered agent command: "${req.rawCommand}" [Risk: ${req.riskLevel.toLabel()}]');
    return reqJson;
  }

  /// Applies a verdict (approved / rejected) to a specific pending command.
  static Future<bool> applyCommandVerdict({
    required String projectPath,
    required String commandId,
    required String verdict,
  }) async {
    final sep = Platform.pathSeparator;
    final normPath = projectPath.replaceAll('\\', '/');
    final winPath = projectPath.replaceAll('/', '\\');

    final candidatePaths = [
      '$projectPath${sep}.dsh${sep}pending_commands.json',
      '$projectPath${sep}.kravinn${sep}pending_commands.json',
      '$normPath/.dsh/pending_commands.json',
      '$normPath/.kravinn/pending_commands.json',
      '$winPath\\.dsh\\pending_commands.json',
      '$winPath\\.kravinn\\pending_commands.json',
    ];

    File? pendingFile;
    for (final path in candidatePaths) {
      final file = File(path);
      if (await file.exists()) {
        pendingFile = file;
        break;
      }
    }

    if (pendingFile == null) {
      try {
        final targetDir = Directory('$projectPath${sep}.dsh');
        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
        }
        pendingFile = File('$projectPath${sep}.dsh${sep}pending_commands.json');
        await pendingFile.writeAsString('[]');
      } catch (e) {
        debugPrint('[Kravinn AgentCtrl] Error creating pending_commands.json: $e');
        return false;
      }
    }

    try {
      final content = await pendingFile.readAsString();
      List decoded = [];
      if (content.trim().isNotEmpty) {
        final parsed = jsonDecode(content);
        if (parsed is List) decoded = parsed;
      }

      bool found = false;
      final commands = <Map<String, dynamic>>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final cmd = Map<String, dynamic>.from(item);
        final id = cmd['id']?.toString() ?? cmd['commandId']?.toString() ?? '';
        if (id == commandId) {
          cmd['status'] = verdict; // 'approved' or 'rejected'
          cmd['verdictAt'] = DateTime.now().toIso8601String();
          found = true;
        }
        commands.add(cmd);
      }

      if (!found) {
        commands.add({
          'id': commandId,
          'commandId': commandId,
          'status': verdict,
          'verdictAt': DateTime.now().toIso8601String(),
        });
      }

      await pendingFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert(commands),
      );
      debugPrint('[Kravinn AgentCtrl] Applied verdict "$verdict" to command $commandId');
      return true;
    } catch (e) {
      debugPrint('[Kravinn AgentCtrl] Error applying verdict: $e');
      return false;
    }
  }

  /// Clears all pending and recorded agent commands from disk.
  static Future<bool> clearPendingCommands({required String projectPath}) async {
    final sep = Platform.pathSeparator;
    final normPath = projectPath.replaceAll('\\', '/');
    final winPath = projectPath.replaceAll('/', '\\');

    final candidatePaths = [
      '$projectPath${sep}.dsh${sep}pending_commands.json',
      '$projectPath${sep}.kravinn${sep}pending_commands.json',
      '$normPath/.dsh/pending_commands.json',
      '$normPath/.kravinn/pending_commands.json',
      '$winPath\\.dsh\\pending_commands.json',
      '$winPath\\.kravinn\\pending_commands.json',
      '$projectPath${sep}.dsh${sep}trajectory.jsonl',
      '$normPath/.dsh/trajectory.jsonl',
      '$winPath\\.dsh\\trajectory.jsonl',
    ];

    for (final path in candidatePaths) {
      try {
        final file = File(path);
        if (await file.exists()) {
          if (path.endsWith('.jsonl')) {
            await file.writeAsString('');
          } else {
            await file.writeAsString('[]');
          }
        }
      } catch (_) {}
    }
    debugPrint('[Kravinn AgentCtrl] Cleared all pending commands and trajectory for $projectPath');
    return true;
  }

  /// 5b-dsh. Extract DeepSeek Harness trajectory events from the connected project.
  ///
  /// Reads `.dsh/trajectory.jsonl` (one JSON object per line) if it exists in
  /// the project directory. Each event is strictly scoped to this project path.
  /// Falls back gracefully when no `.dsh/` directory is present.
  static Future<List<Map<String, dynamic>>> _extractDshTrajectoryEvents(
    String projectPath,
  ) async {
    final events = <Map<String, dynamic>>[];
    final sep = Platform.pathSeparator;
    final normPath = projectPath.replaceAll('\\', '/');
    final winPath = projectPath.replaceAll('/', '\\');

    // Check multiple possible trajectory file locations with all slashes
    final candidatePaths = [
      '$projectPath${sep}.dsh${sep}trajectory.jsonl',
      '$projectPath${sep}.dsh${sep}logs${sep}trajectory.jsonl',
      '$projectPath${sep}.kravinn${sep}dsh_trajectory.jsonl',
      '$projectPath${sep}kravinn${sep}.dsh${sep}trajectory.jsonl',
      '$normPath/.dsh/trajectory.jsonl',
      '$normPath/.dsh/logs/trajectory.jsonl',
      '$normPath/.kravinn/dsh_trajectory.jsonl',
      '$normPath/kravinn/.dsh/trajectory.jsonl',
      '$winPath\\.dsh\\trajectory.jsonl',
      '$winPath\\.dsh\\logs\\trajectory.jsonl',
      '$winPath\\.kravinn\\dsh_trajectory.jsonl',
      '$winPath\\kravinn\\.dsh\\trajectory.jsonl',
    ];

    File? trajectoryFile;
    for (final path in candidatePaths) {
      final file = File(path);
      if (await file.exists()) {
        trajectoryFile = file;
        break;
      }
    }

    if (trajectoryFile == null) {
      debugPrint('[Kravinn DSH] No dsh trajectory file found in candidate paths for: $projectPath');
      return events;
    }

    try {
      final lines = await trajectoryFile.readAsLines();
      for (final line in lines) {
        if (line.trim().isEmpty) continue;
        try {
          final entry = jsonDecode(line.trim());
          if (entry is! Map) continue;
          final map = Map<String, dynamic>.from(entry);

          final eventType = map['type']?.toString() ?? '';
          if (eventType.isEmpty) continue;

          final recognised = {
            'thought', 'tool_call', 'tool_result', 'verification',
            'state_change', 'file_edit', 'message', 'error',
          };
          if (!recognised.contains(eventType)) continue;

          events.add(map);
        } catch (e) {
          debugPrint('[Kravinn DSH] JSON parse error: $e');
        }
      }
      debugPrint('[Kravinn DSH] Successfully parsed ${events.length} trajectory events from ${trajectoryFile.path}');
    } catch (e) {
      debugPrint('[Kravinn DSH] Error reading dsh trajectory: $e');
    }

    return events;
  }

  /// 5c. Build REAL timeline events from git commits, file modifications,
  /// and DeepSeek Harness trajectory events.
  static List<Map<String, dynamic>> _buildRealTimeline(
    List<Map<String, dynamic>> gitCommits,
    List<Map<String, dynamic>> recentModifications,
    List<Map<String, dynamic>> dshEvents,
  ) {
    final List<Map<String, dynamic>> timeline = [];
    final now = DateTime.now();

    String formatTimeAgo(DateTime dt) {
      final diff = now.difference(dt);
      if (diff.inMinutes < 1) {
        return 'Just now';
      } else if (diff.inMinutes < 60) {
        return '${diff.inMinutes}m ago';
      } else if (diff.inHours < 24 && dt.day == now.day) {
        return '${diff.inHours}h ago';
      } else if (diff.inDays <= 1 || (now.day - dt.day == 1 && now.month == dt.month)) {
        return 'Yesterday at ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
      } else {
        return '${dt.day}/${dt.month} at ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
      }
    }

    String getDateGroup(DateTime dt) {
      final diffDays = now.difference(dt).inDays;
      if (diffDays == 0 && dt.day == now.day) {
        return 'TODAY';
      } else if (diffDays <= 1 || (now.day - dt.day == 1 && now.month == dt.month)) {
        return 'YESTERDAY';
      } else {
        return 'EARLIER THIS WEEK';
      }
    }

    // 1. Add Git Commit Timeline Events
    for (final commit in gitCommits.take(15)) {
      final dateStr = commit['fullDate']?.toString() ?? commit['date']?.toString() ?? '';
      String timeLabel = '';
      String dateGroup = 'EARLIER THIS WEEK';
      // Unknown time sorts to the bottom rather than to the top as if it were new.
      int ms = 0;
      if (dateStr.isNotEmpty) {
        try {
          final dt = DateTime.parse(dateStr);
          ms = dt.millisecondsSinceEpoch;
          timeLabel = formatTimeAgo(dt);
          dateGroup = getDateGroup(dt);
        } catch (_) {
          if (dateStr.length >= 16) {
            timeLabel = dateStr.substring(0, 16);
          }
        }
      }
      timeline.add({
        'time': timeLabel,
        'timestampMs': ms,
        'dateGroup': dateGroup,
        'type': 'commit',
        'categoryLabel': 'Git Version Control',
        'categoryColorHex': '#10B981',
        'action': '${commit['author'] ?? 'Developer'} committed',
        'heading': 'Git Commit [${commit['hash']}]',
        'target': commit['hash']?.toString() ?? 'HEAD',
        'detail': commit['message']?.toString() ?? 'Code update',
        'path': commit['message']?.toString() ?? 'Commit ${commit['hash']}',
        'name': 'Commit ${commit['hash']}',
        'author': commit['author'] ?? 'Developer',
        'timeAgo': timeLabel,
        'description': 'Git Commit ${commit['hash']}\nAuthor: ${commit['author']}\nMessage: "${commit['message']}"\nRecorded in local git repository log.',
      });
    }

    // 2. Add Recent File Modification & Package Manifest Events
    for (final mod in recentModifications.take(25)) {
      final filePath = mod['path']?.toString() ?? '';
      final fileName = filePath.split('/').last;
      final lowerName = fileName.toLowerCase();
      final ext = fileName.contains('.') ? fileName.split('.').last.toLowerCase() : '';
      final modifiedStr = mod['modified']?.toString() ?? '';
      final sizeBytes = (mod['size'] as int?) ?? 0;

      String sizeLabel;
      if (sizeBytes >= 1024 * 1024) {
        sizeLabel = '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
      } else if (sizeBytes >= 1024) {
        sizeLabel = '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
      } else {
        sizeLabel = '$sizeBytes bytes';
      }

      String timeLabel = 'Just now';
      String dateGroup = 'TODAY';
      int ms = now.millisecondsSinceEpoch;
      if (modifiedStr.isNotEmpty) {
        try {
          final modTime = DateTime.parse(modifiedStr);
          ms = modTime.millisecondsSinceEpoch;
          timeLabel = formatTimeAgo(modTime);
          dateGroup = getDateGroup(modTime);
        } catch (_) {}
      }

      final meta = _describeFileChange(fileName, ext, filePath, sizeLabel, timeLabel);

      String type = 'file_modified';
      String categoryLabel = 'Source Code Change';
      String colorHex = '#3B82F6';

      if (lowerName == 'package.json' || lowerName == 'pubspec.yaml' || lowerName == 'requirements.txt' || lowerName == 'cargo.toml') {
        type = 'package_update';
        categoryLabel = 'Dependency Manifest';
        colorHex = '#F59E0B';
      } else if (lowerName == 'task.md' || lowerName == 'implementation_plan.md' || lowerName == 'walkthrough.md') {
        type = 'task_update';
        categoryLabel = 'Task Checklist';
        colorHex = '#8B5CF6';
      }

      timeline.add({
        'time': timeLabel,
        'timestampMs': ms,
        'dateGroup': dateGroup,
        'type': type,
        'categoryLabel': categoryLabel,
        'categoryColorHex': colorHex,
        'action': meta['heading'] ?? 'File modified',
        'heading': meta['heading'] ?? fileName,
        'target': fileName,
        'detail': filePath,
        'path': filePath,
        'name': fileName,
        'extension': ext,
        'sizeLabel': sizeLabel,
        'timeAgo': timeLabel,
        'description': meta['description'],
      });
    }

    // 3. Add DeepSeek Harness trajectory events
    for (final dsh in dshEvents) {
      final eventType = dsh['type']?.toString() ?? 'thought';
      final timestamp = dsh['timestamp']?.toString() ?? dsh['ts']?.toString() ?? '';

      String timeLabel = 'Just now';
      String dateGroup = 'TODAY';
      int ms = now.millisecondsSinceEpoch;

      if (timestamp.isNotEmpty) {
        try {
          final dt = DateTime.parse(timestamp).toLocal();
          ms = dt.millisecondsSinceEpoch;
          timeLabel = formatTimeAgo(dt);
          dateGroup = getDateGroup(dt);
        } catch (_) {
          // Try epoch milliseconds
          final epochMs = int.tryParse(timestamp);
          if (epochMs != null) {
            final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
            ms = epochMs;
            timeLabel = formatTimeAgo(dt);
            dateGroup = getDateGroup(dt);
          }
        }
      }

      // Map dsh event types to timeline categories
      String dshType = 'dsh_thought';
      String categoryLabel = 'Agent Reasoning';
      String colorHex = '#64748B'; // Slate
      String action = 'Agent reasoning step';
      String detail = dsh['content']?.toString() ?? dsh['message']?.toString() ?? '';
      String heading = '';
      String target = '';

      switch (eventType) {
        case 'thought':
          dshType = 'dsh_thought';
          categoryLabel = 'Agent Reasoning';
          colorHex = '#64748B';
          action = 'Agent reasoning step';
          heading = (detail.length > 60 ? '${detail.substring(0, 60)}...' : detail);
          target = 'DeepSeek Harness';
          break;
        case 'tool_call':
          dshType = 'dsh_tool_call';
          categoryLabel = 'Tool Execution';
          colorHex = '#0EA5E9'; // Cyan
          final toolName = dsh['tool']?.toString() ?? dsh['name']?.toString() ?? 'tool';
          action = 'Executed $toolName';
          heading = toolName;
          target = dsh['args']?.toString() ?? dsh['input']?.toString() ?? '';
          detail = 'Tool: $toolName\nArgs: $target';
          break;
        case 'tool_result':
          dshType = 'dsh_tool_result';
          categoryLabel = 'Tool Output';
          colorHex = '#0EA5E9';
          action = 'Tool returned result';
          heading = dsh['tool']?.toString() ?? 'Tool result';
          target = (detail.length > 80 ? '${detail.substring(0, 80)}...' : detail);
          break;
        case 'verification':
          dshType = 'dsh_verification';
          categoryLabel = 'Verification Gate';
          colorHex = '#10B981'; // Emerald
          final passed = dsh['passed'] == true || dsh['status'] == 'passed';
          action = passed ? 'Verification passed' : 'Verification failed';
          heading = dsh['check']?.toString() ?? 'Build check';
          target = passed ? 'All checks passed' : (dsh['error']?.toString() ?? 'Check failed');
          break;
        case 'file_edit':
          dshType = 'dsh_file_edit';
          categoryLabel = 'Agent File Edit';
          colorHex = '#8B5CF6'; // Violet
          final filePath = dsh['file']?.toString() ?? dsh['path']?.toString() ?? '';
          final fileName = filePath.isNotEmpty ? filePath.split('/').last : 'file';
          final adds = dsh['additions'] ?? dsh['added'] ?? 0;
          final dels = dsh['deletions'] ?? dsh['removed'] ?? 0;
          action = 'Agent edited $fileName';
          heading = fileName;
          target = filePath;
          detail = 'File: $filePath\nChanges: +$adds / -$dels lines';
          break;
        case 'state_change':
          dshType = 'dsh_state_change';
          categoryLabel = 'Agent State';
          colorHex = '#F59E0B'; // Amber
          action = dsh['from'] != null
              ? 'State: ${dsh['from']} to ${dsh['to']}'
              : 'Agent state changed';
          heading = dsh['state']?.toString() ?? 'State transition';
          target = 'DeepSeek Harness';
          break;
        case 'message':
          dshType = 'dsh_message';
          categoryLabel = 'Agent Message';
          colorHex = '#64748B';
          action = 'Agent message';
          heading = (detail.length > 60 ? '${detail.substring(0, 60)}...' : detail);
          target = 'DeepSeek Harness';
          break;
        case 'error':
          dshType = 'dsh_error';
          categoryLabel = 'Agent Error';
          colorHex = '#EF4444'; // Red
          action = 'Agent encountered error';
          heading = dsh['error']?.toString() ?? 'Execution error';
          target = detail;
          break;
      }

      timeline.add({
        'time': timeLabel,
        'timestampMs': ms,
        'dateGroup': dateGroup,
        'type': dshType,
        'categoryLabel': categoryLabel,
        'categoryColorHex': colorHex,
        'action': action,
        'heading': heading,
        'target': target.isNotEmpty ? target : heading,
        'detail': detail,
        'path': dsh['file']?.toString() ?? dsh['path']?.toString() ?? '',
        'name': heading,
        'timeAgo': timeLabel,
        'description': detail,
        'dshEventType': eventType,
        'dshRawContent': dsh['content']?.toString() ?? '',
        'dshToolName': dsh['tool']?.toString() ?? dsh['name']?.toString() ?? '',
        'dshOutput': dsh['output']?.toString() ?? dsh['result']?.toString() ?? '',
      });
    }

    // Sort by timestampMs descending (newest first)
    timeline.sort((a, b) {
      final int msA = (a['timestampMs'] as int?) ?? 0;
      final int msB = (b['timestampMs'] as int?) ?? 0;
      return msB.compareTo(msA);
    });

    return timeline.take(50).toList();
  }

  /// 5d. Build REAL activity summary from actual project stats.
  static Map<String, dynamic> _buildRealActivitySummary({
    required List<Map<String, dynamic>> gitCommits,
    required List<Map<String, dynamic>> progressFiles,
    required int totalFiles,
    required int totalLinesOfCode,
  }) {
    // Count today's commits
    final todayStr = DateTime.now().toIso8601String().substring(0, 10);
    final todayCommits = gitCommits.where((c) => (c['date']?.toString() ?? '').contains(todayStr)).length;

    // Sum additions and deletions from progressFiles
    int totalAdded = 0;
    int totalDeleted = 0;
    for (final f in progressFiles) {
      final addStr = f['additions']?.toString() ?? '';
      final delStr = f['deletions']?.toString() ?? '';
      if (addStr.startsWith('+')) {
        totalAdded += int.tryParse(addStr.substring(1)) ?? 0;
      }
      if (delStr.startsWith('-')) {
        totalDeleted += int.tryParse(delStr.substring(1)) ?? 0;
      }
    }

    return {
      'totalCommitsToday': todayCommits,
      'totalCommitsAll': gitCommits.length,
      'totalFilesChanged': progressFiles.length,
      'linesAdded': totalAdded,
      'linesDeleted': totalDeleted,
      'totalProjectFiles': totalFiles,
      'totalLinesOfCode': totalLinesOfCode,
    };
  }

  /// 5e. Calculate REAL overall project progress percentage.
  static int _calculateRealProgress({
    required int totalFiles,
    required int totalLinesOfCode,
    required Map<String, dynamic> gitInfo,
    required List<String> keyFiles,
    required String techStack,
  }) {
    double score = 0;

    // 1. Has source files (20 pts)
    if (totalFiles > 0) score += 20;

    // 2. Has meaningful code volume (20 pts, scaled)
    if (totalLinesOfCode > 5000) {
      score += 20;
    } else if (totalLinesOfCode > 1000) {
      score += 15;
    } else if (totalLinesOfCode > 100) {
      score += 10;
    } else if (totalLinesOfCode > 0) {
      score += 5;
    }

    // 3. Has git initialized and commits (15 pts)
    if (gitInfo['hasGit'] == true) {
      score += 8;
      if (gitInfo['latestCommit'] != null) score += 7;
    }

    // 4. Has project config file (15 pts)
    final configFiles = ['package.json', 'pubspec.yaml', 'pyproject.toml', 'Cargo.toml', 'go.mod'];
    if (keyFiles.any((f) => configFiles.contains(f))) score += 15;

    // 5. Has README (10 pts)
    if (keyFiles.any((f) => f.toLowerCase() == 'readme.md')) score += 10;

    // 6. Clean git status bonus (10 pts)
    if (gitInfo['isClean'] == true) score += 10;

    // 7. Tech stack detected (not Generic) (10 pts)
    if (techStack != 'Generic') score += 10;

    return score.round().clamp(0, 100);
  }
}

/// One walk over the project's source, shared by the memory and decision miners.
class _SourceIndex {
  /// Package name -> the files that import it.
  final Map<String, List<String>> imports;

  /// Relative path -> line count.
  final Map<String, int> locByFile;

  /// File extension -> how many files carry it.
  final Map<String, int> filesByExtension;

  /// Folder -> the file names inside it.
  final Map<String, List<String>> filesByFolder;

  /// TODO / FIXME / HACK notes left in the code.
  final List<String> todos;

  /// Hosts the code reaches out to, taken from URLs written into the source.
  final Set<String> urls;

  /// Environment variables the code reads at runtime.
  final Set<String> envVars;

  final int totalLines;

  const _SourceIndex({
    required this.imports,
    required this.locByFile,
    required this.filesByExtension,
    required this.filesByFolder,
    required this.todos,
    required this.urls,
    required this.envVars,
    required this.totalLines,
  });
}

/// A line count and the file state it was measured from.
class _CachedLineCount {
  final int size;
  final DateTime modified;
  final int lines;

  const _CachedLineCount(this.size, this.modified, this.lines);
}

/// The result of a process query and when it was taken.
class _CachedProcessQuery {
  final DateTime at;
  final String? output;

  const _CachedProcessQuery(this.at, this.output);
}

/// One running process, as `tasklist` reported it.
class _RunningProcess {
  final String processId;
  final int? memoryMb;

  const _RunningProcess({required this.processId, this.memoryMb});
}
