import 'dart:io';
import 'dart:math' as math;

import 'decision_models.dart';

/// Everything the engine is allowed to reason from.
///
/// Assembled by the scanner from the project itself — no field here is
/// synthesised. If the project cannot supply something, it arrives empty and
/// the engine draws no conclusion from it.
class ProjectSignals {
  final String projectPath;
  final String projectName;
  final String techStack;

  /// Dependency name -> declared version.
  final Map<String, String> dependencies;

  /// Package name -> source files that import it.
  final Map<String, List<String>> imports;

  /// Relative path -> line count, for every source file scanned.
  final Map<String, int> locByFile;

  /// Folder -> file names inside it.
  final Map<String, List<String>> filesByFolder;

  /// Files present at the project root.
  final List<String> rootFiles;

  /// Directories present at the project root.
  final List<String> rootDirectories;

  final List<Map<String, dynamic>> gitCommits;
  final Map<String, dynamic> gitInfo;
  final bool insideGitRepo;

  /// Looks up the commit that first introduced a string into a file.
  final Map<String, String>? Function(String needle, String file) introducedBy;

  /// Looks up the commit that added a path.
  final Map<String, String>? Function(String path) addedBy;

  const ProjectSignals({
    required this.projectPath,
    required this.projectName,
    required this.techStack,
    required this.dependencies,
    required this.imports,
    required this.locByFile,
    required this.filesByFolder,
    required this.rootFiles,
    required this.rootDirectories,
    required this.gitCommits,
    required this.gitInfo,
    required this.insideGitRepo,
    required this.introducedBy,
    required this.addedBy,
  });

  bool hasRootEntry(String name) =>
      rootFiles.contains(name) || rootDirectories.contains(name);

  /// Source files whose path contains [fragment].
  List<String> filesMatching(String fragment) {
    final lower = fragment.toLowerCase();
    return locByFile.keys.where((p) => p.toLowerCase().contains(lower)).toList();
  }

  List<String> get testFiles => locByFile.keys
      .where((p) {
        final lower = p.toLowerCase();
        return lower.startsWith('test/') ||
            lower.startsWith('tests/') ||
            lower.contains('/__tests__/') ||
            lower.endsWith('_test.dart') ||
            lower.endsWith('.test.ts') ||
            lower.endsWith('.test.tsx') ||
            lower.endsWith('.test.js') ||
            lower.endsWith('.spec.ts') ||
            lower.endsWith('.spec.js');
      })
      .toList();
}

/// A decision the engine believes it has found, before it is merged into the
/// project's record.
class _Candidate {
  final String key;
  final String slot;
  final String subject;
  final String type;
  final String dimension;
  final String title;
  final String summary;
  final String reasoning;
  final String consequences;
  final String recommendation;
  final List<DecisionEvidence> evidence;
  final List<String> affectedFiles;
  final List<String> affectedDependencies;
  final List<String> affectedTests;
  final List<String> alternatives;

  _Candidate({
    required this.key,
    required this.slot,
    required this.subject,
    required this.type,
    required this.title,
    required this.summary,
    this.dimension = 'code',
    this.reasoning = '',
    this.consequences = '',
    this.recommendation = '',
    List<DecisionEvidence>? evidence,
    List<String>? affectedFiles,
    List<String>? affectedDependencies,
    List<String>? affectedTests,
    List<String>? alternatives,
  })  : evidence = evidence ?? [],
        affectedFiles = affectedFiles ?? [],
        affectedDependencies = affectedDependencies ?? [],
        affectedTests = affectedTests ?? [],
        alternatives = alternatives ?? [];
}

/// Discovers, scores and maintains the technical decisions of a real project.
///
/// The engine runs on every scan. It re-observes the project, folds what it
/// finds into the existing record, and lets each decision's confidence and
/// status move as the evidence changes. Nothing is created without something
/// observable behind it.
class DecisionEngine {
  /// One store per project, so switching projects never mixes records.
  static final Map<String, DecisionStore> _stores = {};

  static Future<List<Decision>> run(ProjectSignals signals) async {
    final store = _stores.putIfAbsent(
      signals.projectPath,
      () => DecisionStore(signals.projectPath),
    );

    // First sight of this project: recover anything recorded previously.
    if (store.all.isEmpty) await store.load();

    final candidates = <_Candidate>[
      ..._detectLibraryChoices(signals),
      ..._detectPersistence(signals),
      ..._detectAuthentication(signals),
      ..._detectApiArchitecture(signals),
      ..._detectTestingStrategy(signals),
      ..._detectArchitectureLayout(signals),
      ..._detectInfrastructure(signals),
      ..._detectConfigurationStrategy(signals),
      ..._detectCodeQuality(signals),
      ..._detectProjectPractices(signals),
      ..._detectRecordedDecisions(signals),
    ];

    final seen = <String>{};
    for (final candidate in candidates) {
      seen.add(candidate.key);
      _merge(store, signals, candidate);
    }

    _retireVanished(store, seen);
    _resolveConflicts(store);

    await store.save();

    final live = store.all.where((d) => d.isLive).toList()
      ..sort((a, b) {
        final byConfidence = b.confidence.compareTo(a.confidence);
        if (byConfidence != 0) return byConfidence;
        return b.updatedAt.compareTo(a.updatedAt);
      });

    final retired = store.all.where((d) => !d.isLive).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

    return [...live, ...retired];
  }

  /// Applies a developer's verdict. Their word outranks anything inferred.
  static Future<bool> applyVerdict({
    required String projectPath,
    required String decisionId,
    required String action,
  }) async {
    final store = _stores[projectPath];
    if (store == null) return false;

    final decision = store.byId(decisionId);
    if (decision == null) return false;

    switch (action) {
      case 'approve':
        decision.approvalStatus = ApprovalStatus.approved;
        decision.status = DecisionStatus.active;
        decision.confidence = math.max(decision.confidence, 0.95);
        decision.lastVerifiedAt = DateTime.now();
        decision.note('Approved by the developer');
        break;
      case 'lock':
        decision.approvalStatus = ApprovalStatus.locked;
        decision.status = DecisionStatus.active;
        decision.confidence = 1.0;
        decision.lastVerifiedAt = DateTime.now();
        decision.note('Locked by the developer — agents must not contradict it');
        break;
      case 'reject':
        decision.approvalStatus = ApprovalStatus.rejected;
        decision.status = DecisionStatus.archived;
        decision.note('Rejected by the developer');
        break;
      case 'archive':
        decision.status = DecisionStatus.archived;
        decision.note('Archived by the developer');
        break;
      case 'delete':
        store.remove(decision.key);
        break;
      default:
        return false;
    }

    decision.updatedAt = DateTime.now();
    await store.save();
    return true;
  }

  // --- Merging ---------------------------------------------------------------

  /// Folds a fresh sighting into the existing record rather than adding a
  /// duplicate. This is what keeps one decision per real choice.
  static void _merge(DecisionStore store, ProjectSignals signals, _Candidate candidate) {
    var decision = store.byKey(candidate.key);

    if (decision == null) {
      decision = Decision(
        key: candidate.key,
        decisionId: _idFor(signals.projectName, candidate.key),
        projectId: signals.projectPath,
        title: candidate.title,
        summary: candidate.summary,
        type: candidate.type,
        slot: candidate.slot,
        subject: candidate.subject,
        dimension: candidate.dimension,
        status: DecisionStatus.candidate,
      );
      decision.note('First detected in the project');
      store.put(decision);
    }

    // Wording and classification can improve between versions of the engine,
    // so both are refreshed from the current sighting.
    decision.title = candidate.title;
    decision.summary = candidate.summary;
    decision.type = candidate.type;
    decision.dimension = candidate.dimension;
    decision.slot = candidate.slot;

    // Something re-detected in the project is live again. Conflict resolution
    // runs afterwards and will supersede it once more if it really is beaten by
    // a newer choice — but a stale marking must not outlive the evidence.
    if (decision.status == DecisionStatus.superseded ||
        decision.status == DecisionStatus.archived) {
      if (decision.approvalStatus != ApprovalStatus.rejected) {
        decision.supersededByDecisionId = null;
        decision.status = DecisionStatus.candidate;
        decision.note('Detected in the project again');
      }
    }
    decision.reasoningSummary = candidate.reasoning;
    decision.consequences = candidate.consequences;
    decision.recommendation = candidate.recommendation;
    decision.currentState = candidate.subject;

    if (candidate.alternatives.isNotEmpty) {
      decision.alternatives = candidate.alternatives;
    }

    _absorbEvidence(decision, candidate.evidence);

    decision.affectedFiles = candidate.affectedFiles.take(40).toList();
    decision.affectedDependencies = candidate.affectedDependencies;
    decision.affectedTests = candidate.affectedTests.take(20).toList();
    decision.affectedModules = _modulesOf(candidate.affectedFiles);
    decision.relatedCommits = decision.evidence
        .where((e) => e.sourceType == EvidenceSource.git)
        .map((e) => e.sourceId)
        .toSet()
        .toList();

    final previousConfidence = decision.confidence;
    final previousStatus = decision.status;

    decision.confidence = _scoreConfidence(decision.evidence);
    _applyRisk(decision);
    _applyStatus(decision);

    if (decision.status != previousStatus) {
      decision.note(
        'Status moved from ${previousStatus.label} to ${decision.status.label} '
        '(${(decision.confidence * 100).round()}% confidence, '
        '${decision.evidence.length} supporting observations)',
      );
    } else if ((decision.confidence - previousConfidence).abs() >= 0.10) {
      decision.note(
        'Confidence changed to ${(decision.confidence * 100).round()}% as '
        'evidence grew to ${decision.evidence.length} observations',
      );
    }

    decision.updatedAt = DateTime.now();
    if (decision.status == DecisionStatus.verified ||
        decision.status == DecisionStatus.active) {
      decision.lastVerifiedAt = DateTime.now();
    }
  }

  /// Adds only genuinely new facts, so rescanning cannot inflate the count.
  static void _absorbEvidence(Decision decision, List<DecisionEvidence> fresh) {
    final known = decision.evidence.map((e) => e.fingerprint).toSet();
    for (final item in fresh) {
      if (known.add(item.fingerprint)) decision.evidence.add(item);
    }

    // A decision that keeps growing evidence forever becomes unreadable.
    if (decision.evidence.length > 60) {
      decision.evidence = decision.evidence.sublist(decision.evidence.length - 60);
    }
  }

  static List<String> _modulesOf(List<String> files) {
    final modules = <String>{};
    for (final file in files) {
      final parts = file.split('/');
      if (parts.length > 1) modules.add(parts.take(parts.length - 1).join('/'));
    }
    return modules.take(20).toList();
  }

  static String _idFor(String projectName, String key) {
    final seed = '$projectName::$key';
    return 'dec_${seed.hashCode.toUnsigned(32).toRadixString(16)}';
  }

  // --- Scoring ---------------------------------------------------------------

  /// Confidence from the evidence, never a fixed or random number.
  ///
  /// Each distinct source contributes once at full weight and thereafter with
  /// diminishing returns, so ten files importing a package cannot alone push a
  /// decision as high as a package plus config plus tests plus a commit that
  /// explains it. Breadth of evidence matters more than volume.
  static double _scoreConfidence(List<DecisionEvidence> evidence) {
    if (evidence.isEmpty) return 0.0;

    final bySource = <EvidenceSource, List<DecisionEvidence>>{};
    for (final item in evidence) {
      bySource.putIfAbsent(item.sourceType, () => []).add(item);
    }

    double score = 0.0;
    for (final entry in bySource.entries) {
      final weight = entry.key.weight;
      for (int i = 0; i < entry.value.length; i++) {
        final item = entry.value[i];
        final decay = 1.0 / (1.0 + i * 1.4);
        score += weight * item.relevance * item.confidence * decay;
      }
    }

    // Squash to 0..1 with a curve that reaches ~0.9 around four strong,
    // varied sources and approaches but never touches certainty.
    final normalised = 1.0 - math.exp(-score / 1.65);
    return double.parse(normalised.clamp(0.0, 0.99).toStringAsFixed(2));
  }

  static void _applyStatus(Decision decision) {
    // The developer's verdict is final; evidence does not override it.
    if (decision.approvalStatus == ApprovalStatus.locked ||
        decision.approvalStatus == ApprovalStatus.approved) {
      decision.status = DecisionStatus.active;
      return;
    }
    if (decision.approvalStatus == ApprovalStatus.rejected) {
      decision.status = DecisionStatus.archived;
      return;
    }
    if (decision.status == DecisionStatus.superseded) return;

    // A configuration fact is complete once observed: the file is there or it
    // is not. Code decisions have further to travel, and are held to
    // implementation and then test evidence before they count as settled.
    if (decision.dimension == 'configuration') {
      if (decision.confidence >= 0.55) {
        decision.status = DecisionStatus.active;
      } else if (decision.confidence >= 0.40) {
        decision.status = DecisionStatus.verified;
      } else if (decision.confidence >= 0.25) {
        decision.status = DecisionStatus.supported;
      } else {
        decision.status = DecisionStatus.candidate;
      }
      return;
    }

    final hasImplementation = decision.evidence
        .any((e) => e.sourceType == EvidenceSource.implementation);
    final hasTests =
        decision.evidence.any((e) => e.sourceType == EvidenceSource.test);

    if (decision.confidence >= 0.85 && hasImplementation && hasTests) {
      decision.status = DecisionStatus.active;
    } else if (decision.confidence >= 0.70 && hasImplementation) {
      decision.status = DecisionStatus.verified;
    } else if (decision.confidence >= 0.50) {
      decision.status = DecisionStatus.supported;
    } else {
      decision.status = DecisionStatus.candidate;
    }
  }

  /// Risk from what the decision actually touches, with the reasons stated.
  static void _applyRisk(Decision decision) {
    final reasons = <String>[];
    int score = 0;

    const sensitive = {
      'auth': 'It governs how users are authenticated.',
      'security': 'It sits in security-related code.',
      'payment': 'It touches payment handling.',
      'database': 'It changes how data is stored.',
      'migration': 'It alters the database schema.',
      'deploy': 'It affects how the project is deployed.',
      'infra': 'It affects infrastructure.',
    };

    final haystack = ('${decision.slot} ${decision.type} '
            '${decision.affectedFiles.join(" ")}')
        .toLowerCase();

    for (final entry in sensitive.entries) {
      if (haystack.contains(entry.key)) {
        score += 2;
        reasons.add(entry.value);
      }
    }

    if (decision.affectedFiles.length >= 20) {
      score += 2;
      reasons.add('${decision.affectedFiles.length} files depend on it.');
    } else if (decision.affectedFiles.length >= 8) {
      score += 1;
      reasons.add('${decision.affectedFiles.length} files depend on it.');
    }

    if (decision.affectedTests.isEmpty && decision.affectedFiles.isNotEmpty) {
      score += 1;
      reasons.add('No tests cover it, so a regression would go unnoticed.');
    }

    if (decision.status == DecisionStatus.candidate) {
      score += 1;
      reasons.add('The evidence is still thin, so it may not be settled.');
    }

    decision.risk = score >= 6
        ? RiskLevel.critical
        : score >= 4
            ? RiskLevel.high
            : score >= 2
                ? RiskLevel.medium
                : RiskLevel.low;

    if (reasons.isEmpty) {
      reasons.add('It is contained, well covered, and touches nothing sensitive.');
    }
    decision.riskReasons = reasons;
  }

  // --- Lifecycle -------------------------------------------------------------

  /// A decision whose evidence has disappeared from the project is retired
  /// rather than deleted, so the record of the change survives.
  static void _retireVanished(DecisionStore store, Set<String> stillPresent) {
    for (final decision in store.all) {
      if (stillPresent.contains(decision.key)) continue;
      if (!decision.isLive) continue;
      if (decision.approvalStatus == ApprovalStatus.locked) continue;
      // Decisions the developer wrote are theirs to remove.
      if (decision.actorType == 'developer') continue;

      decision.previousState = decision.currentState;
      decision.currentState = 'no longer present in the project';
      decision.status = DecisionStatus.archived;
      decision.updatedAt = DateTime.now();
      decision.note('No longer found in the project — archived');
    }
  }

  /// Two live decisions answering the same question are in conflict; the newer
  /// one supersedes the older, and both keep a record of why.
  static void _resolveConflicts(DecisionStore store) {
    final bySlot = <String, List<Decision>>{};
    for (final decision in store.all) {
      if (!decision.isLive || decision.slot.isEmpty) continue;
      bySlot.putIfAbsent(decision.slot, () => []).add(decision);
    }

    for (final entry in bySlot.entries) {
      if (entry.value.length < 2) continue;

      final contenders = entry.value
        ..sort((a, b) => b.detectedAt.compareTo(a.detectedAt));
      final winner = contenders.first;

      for (final loser in contenders.skip(1)) {
        if (loser.approvalStatus == ApprovalStatus.locked) continue;
        if (loser.supersededByDecisionId == winner.decisionId) continue;

        loser.status = DecisionStatus.superseded;
        loser.supersededByDecisionId = winner.decisionId;
        loser.previousState = loser.currentState;
        loser.updatedAt = DateTime.now();
        loser.note('Superseded by "${winner.title}"');

        winner.supersedesDecisionId = loser.decisionId;
        winner.previousState = loser.subject;
        winner.note('Replaced the earlier choice of ${loser.subject}');
      }
    }
  }

  // --- Detectors -------------------------------------------------------------
  //
  // Each detector reports only what it can point at in the project. Where a
  // fact is absent, no evidence is produced and confidence stays low, which is
  // how a genuine "possible" decision is distinguished from a settled one.

  static DecisionEvidence _ev(
    EvidenceSource source,
    String id,
    String description, {
    double relevance = 1.0,
    double confidence = 1.0,
    DateTime? at,
  }) {
    return DecisionEvidence(
      sourceType: source,
      sourceId: id,
      description: description,
      timestamp: at ?? DateTime.now(),
      relevance: relevance,
      confidence: confidence,
    );
  }

  /// Attaches the commit that introduced something, which is the honest source
  /// of "why this was decided".
  static void _addOriginEvidence(
    List<DecisionEvidence> evidence,
    Map<String, String>? origin,
  ) {
    if (origin == null) return;
    evidence.add(
      _ev(
        EvidenceSource.git,
        origin['hash'] ?? '',
        '"${origin['message']}" — ${origin['author']}, ${origin['date']}',
        at: DateTime.tryParse(origin['date'] ?? ''),
      ),
    );
  }

  static String _manifestFor(ProjectSignals signals) {
    if (signals.rootFiles.contains('pubspec.yaml')) return 'pubspec.yaml';
    if (signals.rootFiles.contains('package.json')) return 'package.json';
    if (signals.rootFiles.contains('requirements.txt')) return 'requirements.txt';
    if (signals.rootFiles.contains('Cargo.toml')) return 'Cargo.toml';
    if (signals.rootFiles.contains('go.mod')) return 'go.mod';
    return 'the dependency manifest';
  }

  /// Library adoptions, grouped by the job the library does.
  static List<_Candidate> _detectLibraryChoices(ProjectSignals signals) {
    final manifest = _manifestFor(signals);
    final bySlot = <String, List<String>>{};

    for (final name in signals.dependencies.keys) {
      final role = libraryRoles[name];
      if (role == null) continue;
      bySlot.putIfAbsent(role.slot, () => []).add(name);
    }

    final candidates = <_Candidate>[];

    for (final entry in bySlot.entries) {
      final packages = entry.value;
      final role = libraryRoles[packages.first]!;
      final label = packages.join(' + ');

      final usage = <String>[];
      for (final name in packages) {
        usage.addAll(signals.imports[name] ?? const []);
      }
      final usedIn = usage.toSet().toList();

      final tests = usedIn.where((f) => signals.testFiles.contains(f)).toList();

      final evidence = <DecisionEvidence>[
        _ev(
          EvidenceSource.manifest,
          manifest,
          packages
              .map((p) => '$p: ${signals.dependencies[p] ?? "unversioned"}')
              .join(', '),
        ),
      ];

      for (final file in usedIn.take(6)) {
        evidence.add(_ev(
          EvidenceSource.implementation,
          file,
          '$file imports ${packages.first}',
        ));
      }
      for (final file in tests.take(3)) {
        evidence.add(_ev(EvidenceSource.test, file, '$file exercises ${packages.first}'));
      }

      _addOriginEvidence(
        evidence,
        signals.introducedBy(packages.first, manifest),
      );

      final usageSentence = usedIn.isEmpty
          ? 'Nothing imports it yet, so this may be an intention rather than a '
              'settled choice.'
          : usedIn.length == 1
              ? 'One file uses it: ${usedIn.first}.'
              : '${usedIn.length} files use it, including '
                  '${usedIn.first} and ${usedIn[1]}.';

      candidates.add(
        _Candidate(
          key: 'library:${entry.key}',
          slot: entry.key,
          subject: label,
          type: role.type,
          title: role.headline.replaceAll('{p}', label),
          summary: '${role.body.replaceAll('{p}', packages.first)} $usageSentence',
          reasoning: role.body.replaceAll('{p}', packages.first),
          consequences: usedIn.isEmpty
              ? 'Nothing depends on it yet, so removing it would cost nothing.'
              : '${usedIn.length} files would need rewriting if this were replaced.',
          recommendation: usedIn.isEmpty
              ? 'Either start using it or drop it from $manifest.'
              : tests.isEmpty
                  ? 'Consider a test that covers this, so a change here cannot '
                      'break things silently.'
                  : '',
          evidence: evidence,
          affectedFiles: usedIn,
          affectedDependencies: packages,
          affectedTests: tests,
        ),
      );
    }

    return candidates;
  }

  /// How and where the project stores data.
  static List<_Candidate> _detectPersistence(ProjectSignals signals) {
    const stores = {
      'prisma': 'Prisma',
      'drizzle-orm': 'Drizzle',
      'mongoose': 'MongoDB via Mongoose',
      'sequelize': 'Sequelize',
      'typeorm': 'TypeORM',
      'sqlalchemy': 'SQLAlchemy',
      'gorm': 'GORM',
      'sqlx': 'sqlx',
      'sqflite': 'SQLite',
      'isar': 'Isar',
      'drift': 'Drift',
      'hive': 'Hive',
    };

    final found = signals.dependencies.keys.where(stores.containsKey).toList();
    if (found.isEmpty) return const [];

    final manifest = _manifestFor(signals);
    final label = found.map((f) => stores[f]!).join(' + ');

    final schemaFiles = <String>{
      ...signals.filesMatching('schema'),
      ...signals.filesMatching('migration'),
      ...signals.filesMatching('entity'),
      ...signals.filesMatching('model'),
    }.toList();

    final usage = <String>[];
    for (final name in found) {
      usage.addAll(signals.imports[name] ?? const []);
    }

    final evidence = <DecisionEvidence>[
      _ev(EvidenceSource.manifest, manifest, found.join(', ')),
    ];
    for (final file in usage.take(5)) {
      evidence.add(_ev(EvidenceSource.implementation, file, '$file uses ${found.first}'));
    }
    for (final file in schemaFiles.take(4)) {
      evidence.add(_ev(
        EvidenceSource.configuration,
        file,
        '$file defines the data model.',
        relevance: 0.9,
      ));
    }
    _addOriginEvidence(evidence, signals.introducedBy(found.first, manifest));

    return [
      _Candidate(
        key: 'persistence:data-access',
        slot: 'data-access',
        subject: label,
        type: 'Database',
        title: 'Data is stored through $label',
        summary: 'The project reaches its data through $label rather than '
            'writing queries by hand in each place that needs them. '
            '${usage.isEmpty ? "No source file uses it yet." : "${usage.toSet().length} files depend on it."}',
        reasoning: 'An access layer keeps the shape of the data in one place, '
            'so a schema change does not have to be chased through the codebase.',
        consequences: 'Swapping this out later means rewriting every query and '
            'the migration history with it.',
        evidence: evidence,
        affectedFiles: {...usage, ...schemaFiles}.toList(),
        affectedDependencies: found,
      ),
    ];
  }

  /// How users are identified.
  static List<_Candidate> _detectAuthentication(ProjectSignals signals) {
    const approaches = {
      'jsonwebtoken': 'JSON Web Tokens',
      'next-auth': 'NextAuth',
      'passport': 'Passport',
      'firebase_auth': 'Firebase Authentication',
      'supabase_flutter': 'Supabase Auth',
      '@clerk/nextjs': 'Clerk',
      'express-session': 'server-side sessions',
    };

    final found = signals.dependencies.keys.where(approaches.containsKey).toList();
    final authFiles = signals.filesMatching('auth');
    if (found.isEmpty && authFiles.isEmpty) return const [];

    final manifest = _manifestFor(signals);
    final label = found.isEmpty
        ? 'a hand-written approach'
        : found.map((f) => approaches[f]!).join(' + ');

    final evidence = <DecisionEvidence>[];
    if (found.isNotEmpty) {
      evidence.add(_ev(EvidenceSource.manifest, manifest, found.join(', ')));
      _addOriginEvidence(evidence, signals.introducedBy(found.first, manifest));
    }
    for (final file in authFiles.take(6)) {
      evidence.add(_ev(EvidenceSource.implementation, file, '$file handles authentication.'));
    }

    final tests = authFiles.where(signals.testFiles.contains).toList();
    for (final file in tests.take(3)) {
      evidence.add(_ev(EvidenceSource.test, file, '$file tests the auth path.'));
    }

    return [
      _Candidate(
        key: 'auth:approach',
        slot: 'authentication',
        subject: label,
        type: 'Authentication',
        title: 'Users are authenticated with $label',
        summary: found.isEmpty
            ? 'Authentication code exists in ${authFiles.length} '
                '${authFiles.length == 1 ? "file" : "files"}, but no known auth '
                'library is installed, so it appears to be hand-written.'
            : 'Sign-in is handled by $label across ${authFiles.length} '
                '${authFiles.length == 1 ? "file" : "files"}.',
        reasoning: 'Authentication decides who can reach what, so how it is '
            'done constrains every protected route in the project.',
        consequences: 'Changing the approach affects every login path, every '
            'protected endpoint and any stored session or token.',
        recommendation: tests.isEmpty
            ? 'Authentication has no test covering it — worth adding, since a '
                'silent break here is a security problem.'
            : '',
        evidence: evidence,
        affectedFiles: authFiles,
        affectedDependencies: found,
        affectedTests: tests,
      ),
    ];
  }

  /// The shape of the project's API surface.
  static List<_Candidate> _detectApiArchitecture(ProjectSignals signals) {
    final graphql = signals.dependencies.keys
        .any((d) => d.contains('graphql') || d.contains('apollo'));
    final trpc = signals.dependencies.keys.any((d) => d.contains('trpc'));

    final routeFiles = <String>{
      ...signals.filesMatching('route'),
      ...signals.filesMatching('controller'),
      ...signals.filesMatching('api/'),
      ...signals.filesMatching('endpoint'),
    }.toList();

    if (routeFiles.isEmpty && !graphql && !trpc) return const [];

    final style = graphql
        ? 'GraphQL'
        : trpc
            ? 'tRPC'
            : 'HTTP endpoints';

    final evidence = <DecisionEvidence>[];
    for (final file in routeFiles.take(6)) {
      evidence.add(_ev(EvidenceSource.implementation, file, '$file defines part of the API.'));
    }
    if (graphql || trpc) {
      final dep = signals.dependencies.keys.firstWhere(
        (d) => d.contains('graphql') || d.contains('apollo') || d.contains('trpc'),
      );
      evidence.add(_ev(EvidenceSource.manifest, _manifestFor(signals), dep));
      _addOriginEvidence(evidence, signals.introducedBy(dep, _manifestFor(signals)));
    }

    return [
      _Candidate(
        key: 'api:style',
        slot: 'api-architecture',
        subject: style,
        type: 'API',
        title: 'The API is built as $style',
        summary: '${routeFiles.length} '
            '${routeFiles.length == 1 ? "file defines" : "files define"} the '
            'API surface. Anything calling this project has to speak $style.',
        reasoning: 'The API style is a contract with every client, so it is the '
            'hardest thing in a project to change once something depends on it.',
        consequences: 'Changing style breaks every existing client until they '
            'are updated too.',
        evidence: evidence,
        affectedFiles: routeFiles,
      ),
    ];
  }

  /// Whether and how the project tests itself.
  static List<_Candidate> _detectTestingStrategy(ProjectSignals signals) {
    const runners = {
      'jest': 'Jest',
      'vitest': 'Vitest',
      'mocha': 'Mocha',
      'pytest': 'pytest',
      '@playwright/test': 'Playwright',
      'cypress': 'Cypress',
      'mocktail': 'mocktail',
      'mockito': 'Mockito',
    };

    final found = signals.dependencies.keys.where(runners.containsKey).toList();
    final tests = signals.testFiles;

    if (found.isEmpty && tests.isEmpty) {
      // The absence of tests is itself a decision worth surfacing.
      return [
        _Candidate(
          key: 'testing:none',
          slot: 'testing',
          subject: 'no automated tests',
          type: 'Testing',
          title: 'The project runs without automated tests',
          summary: 'No test files and no test runner were found. Every change '
              'has to be checked by hand, and nothing catches a regression.',
          reasoning: 'Not having tests is a choice with real consequences, even '
              'when it was never decided out loud.',
          consequences: 'Refactoring is risky, because nothing tells you when '
              'something has broken.',
          recommendation: 'A few tests over the riskiest paths would pay for '
              'themselves quickly.',
          evidence: [
            _ev(
              EvidenceSource.filesystem,
              signals.projectPath,
              'No test directory and no test runner in the manifest.',
              relevance: 0.8,
            ),
          ],
        ),
      ];
    }

    final label = found.isEmpty ? 'a hand-rolled setup' : found.map((f) => runners[f]!).join(' + ');
    final evidence = <DecisionEvidence>[];

    if (found.isNotEmpty) {
      evidence.add(_ev(EvidenceSource.manifest, _manifestFor(signals), found.join(', ')));
      _addOriginEvidence(evidence, signals.introducedBy(found.first, _manifestFor(signals)));
    }
    for (final file in tests.take(6)) {
      evidence.add(_ev(EvidenceSource.test, file, 'Test file.'));
    }

    final coverage = signals.locByFile.isEmpty
        ? 0
        : ((tests.length / signals.locByFile.length) * 100).round();

    return [
      _Candidate(
        key: 'testing:runner',
        slot: 'testing',
        subject: label,
        type: 'Testing',
        title: 'Tests run on $label',
        summary: 'There ${tests.length == 1 ? "is" : "are"} ${tests.length} test '
            '${tests.length == 1 ? "file" : "files"}, about $coverage% as many '
            'files as there are source files.',
        reasoning: 'A test runner choice decides how everyone writes and runs '
            'checks, so it is worth being deliberate about.',
        consequences: 'Every existing test would need rewriting to move to a '
            'different runner.',
        recommendation: coverage < 10
            ? 'Coverage looks thin relative to the size of the codebase.'
            : '',
        evidence: evidence,
        affectedTests: tests,
        affectedDependencies: found,
      ),
    ];
  }

  /// How the codebase is organised.
  static List<_Candidate> _detectArchitectureLayout(ProjectSignals signals) {
    for (final root in ['lib', 'src', 'app']) {
      final folders = signals.filesByFolder.keys
          .where((f) => f.startsWith('$root/'))
          .map((f) => f.split('/').length > 1 ? f.split('/')[1] : '')
          .where((f) => f.isNotEmpty)
          .toSet()
          .toList()
        ..sort();

      if (folders.length < 2) continue;

      final lower = folders.map((f) => f.toLowerCase()).toSet();
      final featureFirst = lower.contains('features') || lower.contains('modules');
      final layers = ['screens', 'widgets', 'services', 'models', 'components',
              'pages', 'controllers', 'views', 'hooks', 'repositories']
          .where(lower.contains)
          .toList();

      final serviceLayer = lower.contains('services') || lower.contains('repositories');

      final subject = featureFirst
          ? 'feature-first layout'
          : layers.length >= 2
              ? 'grouped by type'
              : 'a flat $root/ layout';

      return [
        _Candidate(
          key: 'architecture:layout',
          slot: 'architecture-layout',
          subject: subject,
          type: 'Architecture',
          title: featureFirst
              ? 'Code is organised feature by feature'
              : layers.length >= 2
                  ? 'Code is organised by what each file does'
                  : 'Source lives under $root/',
          summary: featureFirst
              ? 'Everything one feature needs sits together under $root/, so a '
                  'change usually stays inside one folder.'
              : layers.length >= 2
                  ? 'Files are filed by kind — ${layers.join(", ")} — so all of '
                      'one kind sits together.'
                  : 'The code is split across ${folders.take(6).join(", ")}.',
          reasoning: serviceLayer
              ? 'A separate service layer keeps business logic out of the UI, so '
                  'the two can change independently.'
              : 'How code is grouped decides where a developer looks first, and '
                  'how far a change spreads.',
          consequences: 'New files are expected to follow this layout; one that '
              'does not will be hard for the next person to find.',
          evidence: [
            ...folders.take(8).map((f) => _ev(
                  EvidenceSource.filesystem,
                  '$root/$f',
                  'Source folder in the project tree.',
                )),
            // The files sitting in that layout are what makes it real.
            ...signals.locByFile.keys
                .where((p) => p.startsWith('$root/'))
                .take(5)
                .map((p) => _ev(
                      EvidenceSource.implementation,
                      p,
                      '$p follows this layout.',
                      relevance: 0.8,
                    )),
          ],
          affectedFiles: signals.locByFile.keys
              .where((p) => p.startsWith('$root/'))
              .take(40)
              .toList(),
        ),
      ];
    }

    return const [];
  }

  /// How the project is built, shipped and checked.
  static List<_Candidate> _detectInfrastructure(ProjectSignals signals) {
    final candidates = <_Candidate>[];

    if (signals.hasRootEntry('Dockerfile')) {
      final evidence = [
        _ev(EvidenceSource.configuration, 'Dockerfile', 'The project builds into a container image.'),
      ];
      _addOriginEvidence(evidence, signals.addedBy('Dockerfile'));

      candidates.add(
        _Candidate(
          key: 'infra:container',
          slot: 'packaging',
          subject: 'Docker',
          type: 'Infrastructure',
        dimension: 'configuration',
          title: 'The project ships as a Docker image',
          summary: 'Packaging it as a container means it runs the same way '
              'anywhere, instead of depending on what is installed on the host.',
          reasoning: 'Containerising removes "works on my machine" as a class of '
              'problem, at the cost of a build step.',
          consequences: 'Anything added to the project has to work inside the '
              'container, not just on a developer machine.',
          evidence: evidence,
        ),
      );
    }

    final workflows = Directory(
      '${signals.projectPath}${Platform.pathSeparator}.github'
      '${Platform.pathSeparator}workflows',
    );
    if (workflows.existsSync()) {
      List<String> files = const [];
      try {
        files = workflows
            .listSync()
            .whereType<File>()
            .map((f) => f.path.split(Platform.pathSeparator).last)
            .toList();
      } catch (_) {}

      if (files.isNotEmpty) {
        candidates.add(
          _Candidate(
            key: 'infra:ci',
            slot: 'continuous-integration',
            subject: 'GitHub Actions',
            type: 'DevOps',
            dimension: 'configuration',
                    title: 'Checks run automatically on every push',
            summary: '${files.length} '
                '${files.length == 1 ? "workflow runs" : "workflows run"} on '
                'GitHub whenever code is pushed, so a break shows up on the '
                'pull request rather than after it merges.',
            reasoning: 'Automating the checks means they actually happen, rather '
                'than depending on someone remembering.',
            consequences: 'A change that breaks the build blocks the merge.',
            evidence: files
                .take(4)
                .map((f) => _ev(
                      EvidenceSource.configuration,
                      '.github/workflows/$f',
                      'Runs automatically on push.',
                    ))
                .toList(),
          ),
        );
      }
    }

    return candidates;
  }

  /// Where settings and secrets come from.
  static List<_Candidate> _detectConfigurationStrategy(ProjectSignals signals) {
    const templates = ['.env.example', '.env.sample', '.env.template'];
    final template = templates.firstWhere(
      signals.rootFiles.contains,
      orElse: () => '',
    );
    if (template.isEmpty) return const [];

    List<String> keys = const [];
    try {
      keys = File('${signals.projectPath}${Platform.pathSeparator}$template')
          .readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty && !l.startsWith('#') && l.contains('='))
          // Only the names are kept. A value in a template could be a real
          // secret, and secrets must never become evidence.
          .map((l) => l.split('=').first.trim())
          .toList();
    } catch (_) {}
    if (keys.isEmpty) return const [];

    final evidence = [
      _ev(
        EvidenceSource.configuration,
        template,
        'Declares ${keys.length} required settings: ${keys.take(6).join(", ")}.',
      ),
    ];
    _addOriginEvidence(evidence, signals.addedBy(template));

    return [
      _Candidate(
        key: 'config:environment',
        slot: 'config-contract',
        subject: 'environment variables',
        type: 'Project Configuration',
        dimension: 'configuration',
        title: 'Settings come from the environment, not the code',
        summary: '$template lists the ${keys.length} '
            '${keys.length == 1 ? "setting" : "settings"} this project needs. '
            'Keeping them outside the code means secrets are never committed '
            'and each environment can differ without a code change.',
        reasoning: 'Configuration that lives in the environment can vary per '
            'deployment; configuration in the code cannot.',
        consequences: 'A missing variable stops the app from starting, so the '
            'template has to stay accurate.',
        evidence: evidence,
        affectedFiles: [template],
      ),
    ];
  }

  /// The standards the project holds itself to.
  static List<_Candidate> _detectCodeQuality(ProjectSignals signals) {
    final candidates = <_Candidate>[];

    final analysis = File(
      '${signals.projectPath}${Platform.pathSeparator}analysis_options.yaml',
    );
    if (analysis.existsSync()) {
      try {
        final content = analysis.readAsStringSync();
        final include = RegExp(r'^include:\s*(.+)$', multiLine: true).firstMatch(content);
        if (include != null) {
          final ruleset = include.group(1)!.trim();
          final name = ruleset.replaceFirst('package:', '').split('/').first;
          final evidence = [
            _ev(EvidenceSource.configuration, 'analysis_options.yaml', include.group(0)!.trim()),
          ];
          _addOriginEvidence(evidence, signals.addedBy('analysis_options.yaml'));

          candidates.add(
            _Candidate(
              key: 'quality:lint',
              slot: 'code-standards',
              subject: name,
              type: 'Code Quality',
              dimension: 'configuration',
                      title: 'Code style is held to $name',
              summary: 'The analyser checks every file against $ruleset and '
                  'complains about anything that breaks those rules before the '
                  'code runs.',
              reasoning: 'An agreed ruleset settles style arguments once, so '
                  'reviews can be about substance.',
              consequences: 'Code that breaks the rules fails analysis.',
              evidence: evidence,
            ),
          );
        }
      } catch (_) {}
    }

    final tsconfig = File('${signals.projectPath}${Platform.pathSeparator}tsconfig.json');
    if (tsconfig.existsSync()) {
      try {
        final content = tsconfig.readAsStringSync();
        final strict = RegExp(r'"strict"\s*:\s*(true|false)').firstMatch(content);
        if (strict != null) {
          final on = strict.group(1) == 'true';
          candidates.add(
            _Candidate(
              key: 'quality:type-strictness',
              slot: 'type-strictness',
              subject: on ? 'strict' : 'loose',
              type: 'Code Quality',
              dimension: 'configuration',
                      title: on
                  ? 'TypeScript is set to strict'
                  : 'TypeScript strict mode is off',
              summary: on
                  ? 'The compiler refuses values that might be null and types it '
                      'cannot work out. More to write up front, far fewer '
                      'surprises later.'
                  : 'The compiler accepts values that might be null and types it '
                      'cannot infer, so those mistakes surface at runtime instead.',
              reasoning: on
                  ? 'Strictness moves a class of bug from runtime to compile time.'
                  : 'Leaving strict off keeps existing code compiling, at the '
                      'cost of weaker guarantees.',
              consequences: on
                  ? 'New code has to satisfy the stricter checks.'
                  : 'Null and type errors will only appear when the code runs.',
              recommendation: on ? '' : 'Turning strict on would catch these earlier.',
              evidence: [
                _ev(EvidenceSource.configuration, 'tsconfig.json', strict.group(0)!),
              ],
            ),
          );
        }
      } catch (_) {}
    }

    return candidates;
  }

  /// Standing choices about how the project is set up and worked on.
  ///
  /// Each one is a real decision with consequences, as distinct from activity:
  /// how work reaches the main line is a decision, whereas which file someone
  /// touched this morning is not, and does not belong here.
  static List<_Candidate> _detectProjectPractices(ProjectSignals signals) {
    final out = <_Candidate>[];
    String path(String rel) =>
        '${signals.projectPath}${Platform.pathSeparator}'
        '${rel.replaceAll('/', Platform.pathSeparator)}';

    bool exists(String rel) =>
        File(path(rel)).existsSync() || Directory(path(rel)).existsSync();

    // --- Runtime version pin ---
    const probes = [
      ['pubspec.yaml', r'^\s*sdk:\s*(.+)$', 'Dart SDK'],
      ['package.json', r'"node"\s*:\s*"([^"]+)"', 'Node.js'],
      ['go.mod', r'^go\s+([0-9.]+)', 'Go'],
      ['Cargo.toml', r'^edition\s*=\s*"([^"]+)"', 'Rust edition'],
      ['pyproject.toml', r'requires-python\s*=\s*"([^"]+)"', 'Python'],
    ];
    for (final probe in probes) {
      if (!exists(probe[0])) continue;
      String content;
      try {
        content = File(path(probe[0])).readAsStringSync();
      } catch (_) {
        continue;
      }
      final match = RegExp(probe[1], multiLine: true).firstMatch(content);
      if (match == null) continue;

      final version = match.group(1)!.trim().replaceAll(RegExp(r'''["']'''), '');
      final evidence = [
        _ev(EvidenceSource.configuration, probe[0], match.group(0)!.trim()),
      ];
      _addOriginEvidence(evidence, signals.addedBy(probe[0]));

      out.add(_Candidate(
        key: 'runtime:version',
        slot: 'runtime-version',
        subject: '${probe[2]} $version',
        type: 'Project Configuration',
        dimension: 'configuration',
        title: 'The project is pinned to ${probe[2]} $version',
        summary: 'Anyone building this needs ${probe[2]} $version. Fixing the '
            'version keeps the build identical on every machine instead of '
            'drifting with whatever happens to be installed.',
        reasoning: 'An unpinned runtime is a build that works until someone '
            'upgrades their machine.',
        consequences: 'Raising it drops anyone still on the older runtime.',
        evidence: evidence,
        affectedFiles: [probe[0]],
      ));
      break;
    }

    // --- Package manager, from the committed lockfile ---
    const lockfiles = {
      'pnpm-lock.yaml': 'pnpm',
      'yarn.lock': 'Yarn',
      'bun.lockb': 'Bun',
      'package-lock.json': 'npm',
      'poetry.lock': 'Poetry',
      'Cargo.lock': 'Cargo',
      'pubspec.lock': 'pub',
      'go.sum': 'Go modules',
    };
    for (final entry in lockfiles.entries) {
      if (!exists(entry.key)) continue;
      final evidence = [
        _ev(EvidenceSource.configuration, entry.key,
            'Lockfile committed to the repository.'),
      ];
      _addOriginEvidence(evidence, signals.addedBy(entry.key));

      out.add(_Candidate(
        key: 'deps:package-manager',
        slot: 'package-manager',
        subject: entry.value,
        type: 'Dependency',
        dimension: 'configuration',
        title: 'Packages are installed with ${entry.value}',
        summary: '${entry.key} is committed, which locks every package to an '
            'exact version. Everyone installing gets the same tree, so a build '
            'cannot break because someone picked up a newer release.',
        reasoning: 'A committed lockfile is what makes an install reproducible.',
        consequences: 'Switching package manager means regenerating the lockfile '
            'and re-resolving every dependency.',
        evidence: evidence,
        affectedFiles: [entry.key],
      ));
      break;
    }

    // --- Version pinning policy ---
    int floating = 0, exact = 0;
    for (final version in signals.dependencies.values) {
      if (version.isEmpty) continue;
      if (version.startsWith('^') || version.startsWith('~') ||
          version.startsWith('>') || version.contains('*')) {
        floating++;
      } else {
        exact++;
      }
    }
    if (floating + exact >= 4) {
      final loose = floating > exact;
      out.add(_Candidate(
        key: 'deps:version-policy',
        slot: 'version-policy',
        subject: loose ? 'ranges' : 'exact versions',
        type: 'Dependency',
        dimension: 'configuration',
        title: loose
            ? 'Dependency versions are allowed to move up'
            : 'Dependency versions are pinned exactly',
        summary: loose
            ? '$floating of ${floating + exact} dependencies use a range, so a '
                'fresh install picks up compatible newer releases. Current, but '
                'two machines can resolve differently.'
            : '$exact of ${floating + exact} dependencies name one exact '
                'version. Nothing moves unless someone changes it deliberately.',
        reasoning: loose
            ? 'Ranges keep the project current without manual work.'
            : 'Exact pins trade freshness for certainty.',
        consequences: loose
            ? 'A breaking patch release can reach the project without a code change.'
            : 'Security fixes only arrive when someone bumps them.',
        evidence: [
          _ev(EvidenceSource.manifest, _manifestFor(signals),
              '$floating flexible, $exact exact.', relevance: 0.8),
        ],
      ));
    }

    // --- Checks before a commit lands ---
    const hooks = {
      '.husky': 'Husky',
      'lefthook.yml': 'Lefthook',
      '.pre-commit-config.yaml': 'pre-commit',
    };
    for (final entry in hooks.entries) {
      if (!exists(entry.key)) continue;
      final evidence = [
        _ev(EvidenceSource.configuration, entry.key, '${entry.value} configuration.'),
      ];
      _addOriginEvidence(evidence, signals.addedBy(entry.key));

      out.add(_Candidate(
        key: 'quality:pre-commit',
        slot: 'pre-commit-checks',
        subject: entry.value,
        type: 'Code Quality',
        dimension: 'configuration',
        title: 'Checks run before every commit, via ${entry.value}',
        summary: 'Formatting and lint run on the developer machine at commit '
            'time, so problems are caught before they are shared.',
        reasoning: 'Catching it locally is cheaper than catching it in review.',
        consequences: 'A commit that fails the hooks is blocked until fixed.',
        evidence: evidence,
        affectedFiles: [entry.key],
      ));
      break;
    }

    // --- Schema change strategy ---
    const migrationFolders = [
      'migrations', 'prisma/migrations', 'db/migrate', 'alembic/versions',
      'supabase/migrations',
    ];
    for (final folder in migrationFolders) {
      if (!Directory(path(folder)).existsSync()) continue;
      int count;
      try {
        count = Directory(path(folder)).listSync().length;
      } catch (_) {
        continue;
      }
      if (count == 0) continue;

      out.add(_Candidate(
        key: 'db:migrations',
        slot: 'schema-strategy',
        subject: 'versioned migrations',
        type: 'Database',
        title: 'Database changes go through migrations',
        summary: 'There are $count migrations in $folder. The schema is never '
            'edited by hand — every change is a file that runs in order, so any '
            'database can be brought up to date and the history is auditable.',
        reasoning: 'Migrations make schema change reviewable and reversible.',
        consequences: 'Editing the database directly puts it out of step with '
            'the migration history.',
        evidence: [
          _ev(EvidenceSource.filesystem, folder, '$count migration files.'),
        ],
      ));
      break;
    }

    // --- Automated dependency updates ---
    const bots = {
      '.github/dependabot.yml': 'Dependabot',
      '.github/dependabot.yaml': 'Dependabot',
      'renovate.json': 'Renovate',
      '.renovaterc.json': 'Renovate',
    };
    for (final entry in bots.entries) {
      if (!exists(entry.key)) continue;
      final evidence = [
        _ev(EvidenceSource.configuration, entry.key, '${entry.value} configuration.'),
      ];
      _addOriginEvidence(evidence, signals.addedBy(entry.key));

      out.add(_Candidate(
        key: 'deps:update-bot',
        slot: 'dependency-updates',
        subject: entry.value,
        type: 'DevOps',
        dimension: 'configuration',
        title: 'Dependency updates are raised automatically by ${entry.value}',
        summary: '${entry.value} opens pull requests when a dependency has a new '
            'release, so the project does not quietly fall behind and security '
            'fixes surface on their own.',
        reasoning: 'Manual dependency upkeep is the first thing to slip.',
        consequences: 'A steady trickle of update pull requests to review.',
        evidence: evidence,
        affectedFiles: [entry.key],
      ));
      break;
    }

    // --- Shared editor settings ---
    final editorFiles = ['.editorconfig', '.prettierrc', '.prettierrc.json',
            'prettier.config.js', '.vscode']
        .where(exists)
        .toList();
    if (editorFiles.isNotEmpty) {
      final evidence = editorFiles
          .map((f) => _ev(EvidenceSource.configuration, f,
              'Shared editor configuration.', relevance: 0.7))
          .toList();
      _addOriginEvidence(evidence, signals.addedBy(editorFiles.first));

      out.add(_Candidate(
        key: 'quality:editor-config',
        slot: 'editor-settings',
        subject: editorFiles.join(', '),
        type: 'Code Quality',
        dimension: 'configuration',
        title: 'Editor settings are shared through the repository',
        summary: '${editorFiles.join(", ")} '
            '${editorFiles.length == 1 ? "is" : "are"} committed, so everyone\'s '
            'editor indents and formats the same way. Diffs then show real '
            'changes instead of whitespace churn.',
        reasoning: 'Shared formatting removes a whole category of noisy diff.',
        consequences: 'Everyone inherits these settings automatically.',
        evidence: evidence,
        affectedFiles: editorFiles,
      ));
    }

    // --- Platform reach ---
    const platforms = {
      'android': 'Android', 'ios': 'iOS', 'web': 'Web',
      'windows': 'Windows', 'macos': 'macOS', 'linux': 'Linux',
    };
    final shipped = platforms.entries
        .where((e) => signals.rootDirectories.contains(e.key))
        .toList();
    if (shipped.length >= 2) {
      out.add(_Candidate(
        key: 'infra:platforms',
        slot: 'platform-targets',
        subject: shipped.map((e) => e.value).join(', '),
        type: 'Infrastructure',
        dimension: 'configuration',
        title: 'The app ships to ${shipped.length} platforms',
        summary: 'It is built for ${shipped.map((e) => e.value).join(", ")}. '
            'Each has its own build folder in the repository, so any change has '
            'to keep working on all of them.',
        reasoning: 'Supporting more platforms widens reach and widens the '
            'surface every change has to survive.',
        consequences: 'A platform-specific API cannot be used without a fallback '
            'for the others.',
        evidence: shipped
            .map((e) => _ev(EvidenceSource.filesystem, e.key,
                '${e.value} build target.', relevance: 0.6))
            .toList(),
      ));
    }

    // --- Minimum Android version ---
    for (final gradle in ['android/app/build.gradle', 'android/app/build.gradle.kts']) {
      if (!exists(gradle)) continue;
      String content;
      try {
        content = File(path(gradle)).readAsStringSync();
      } catch (_) {
        continue;
      }
      final min = RegExp(r'minSdk(?:Version)?[\s=]+(\d+)').firstMatch(content);
      if (min == null) continue;

      out.add(_Candidate(
        key: 'infra:android-min-sdk',
        slot: 'android-support',
        subject: 'API ${min.group(1)}',
        type: 'Infrastructure',
        dimension: 'configuration',
        title: 'The app supports Android API ${min.group(1)} and above',
        summary: 'Anything older than API ${min.group(1)} cannot install it.',
        reasoning: 'The minimum version trades reach against access to newer '
            'platform features.',
        consequences: 'Raising it drops older devices; lowering it means '
            'avoiding newer APIs.',
        evidence: [
          _ev(EvidenceSource.configuration, gradle, min.group(0)!.trim()),
        ],
        affectedFiles: [gradle],
      ));
      break;
    }

    // --- Review ownership ---
    for (final name in ['CODEOWNERS', '.github/CODEOWNERS', 'docs/CODEOWNERS']) {
      if (!exists(name)) continue;
      List<String> rules;
      try {
        rules = File(path(name))
            .readAsLinesSync()
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty && !l.startsWith('#'))
            .toList();
      } catch (_) {
        continue;
      }
      if (rules.isEmpty) continue;

      out.add(_Candidate(
        key: 'process:codeowners',
        slot: 'review-ownership',
        subject: '${rules.length} ownership rules',
        type: 'Project Configuration',
        dimension: 'configuration',
        title: 'Parts of the codebase have named owners',
        summary: '${rules.length} ownership '
            '${rules.length == 1 ? "rule decides" : "rules decide"} who must '
            'review a change. Touching those paths pulls the owner into the '
            'pull request automatically.',
        reasoning: 'Named ownership stops changes in sensitive areas going '
            'through without the person who knows them.',
        consequences: 'Reviews in owned areas cannot be bypassed.',
        evidence: rules
            .take(4)
            .map((r) => _ev(EvidenceSource.configuration, name, r, relevance: 0.7))
            .toList(),
        affectedFiles: [name],
      ));
      break;
    }

    // --- Licence ---
    for (final name in ['LICENSE', 'LICENSE.md', 'LICENCE', 'COPYING']) {
      if (!exists(name)) continue;
      String head;
      try {
        head = File(path(name)).readAsLinesSync().take(4).join(' ');
      } catch (_) {
        continue;
      }
      const known = {
        'MIT': 'MIT License',
        'Apache': 'Apache License 2.0',
        'GNU GENERAL PUBLIC': 'GNU GPL',
        'BSD': 'BSD License',
        'Mozilla': 'Mozilla Public License',
        'ISC': 'ISC License',
      };
      for (final entry in known.entries) {
        if (!head.toUpperCase().contains(entry.key.toUpperCase())) continue;
        out.add(_Candidate(
          key: 'legal:licence',
          slot: 'licence',
          subject: entry.value,
          type: 'Project Configuration',
        dimension: 'configuration',
          title: 'A ${entry.value} file is present',
          summary: 'The $name file looks like the ${entry.value}. That governs '
              'what others may do with this code. Kravinn detects the file, it '
              'does not verify the licence — check the text yourself before '
              'relying on it.',
          reasoning: 'Without a licence, nobody else has permission to use the '
              'code at all.',
          consequences: 'Changing the licence later needs agreement from every '
              'contributor.',
          evidence: [
            _ev(EvidenceSource.documentation, name, head.trim()),
          ],
          affectedFiles: [name],
        ));
        break;
      }
      break;
    }

    // --- What is kept out of version control ---
    if (exists('.gitignore')) {
      List<String> rules;
      try {
        rules = File(path('.gitignore'))
            .readAsLinesSync()
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty && !l.startsWith('#'))
            .toList();
      } catch (_) {
        rules = const [];
      }
      if (rules.isNotEmpty) {
        out.add(_Candidate(
          key: 'vcs:ignore-policy',
          slot: 'ignore-policy',
          subject: '${rules.length} ignore rules',
          type: 'Project Configuration',
        dimension: 'configuration',
          title: 'Build output is deliberately kept out of git',
          summary: '${rules.length} patterns are ignored, including '
              '${rules.take(3).join(", ")}. Only files someone actually wrote go '
              'into the repository.',
          reasoning: 'Committing generated output causes conflicts and hides '
              'what really changed.',
          consequences: 'Anything the build produces has to be regenerated '
              'rather than pulled.',
          evidence: rules
              .take(5)
              .map((r) => _ev(EvidenceSource.configuration, '.gitignore', r,
                  relevance: 0.6))
              .toList(),
          affectedFiles: ['.gitignore'],
        ));
      }
    }

    // --- How work reaches the main line ---
    final branch = signals.gitInfo['branch']?.toString() ?? '';
    if (branch.isNotEmpty && signals.gitCommits.isNotEmpty) {
      final onMainLine = branch == 'main' || branch == 'master';
      final evidence = signals.gitCommits
          .take(3)
          .map((c) => _ev(
                EvidenceSource.git,
                c['hash']?.toString() ?? '',
                '${c['message']} — ${c['author']}, ${c['date']}',
                relevance: 0.7,
              ))
          .toList();

      out.add(_Candidate(
        key: 'process:branching',
        slot: 'branching-strategy',
        subject: onMainLine ? 'commit straight to $branch' : 'work on branches',
        type: 'DevOps',
        dimension: 'configuration',
        title: onMainLine
            ? 'Work goes straight onto $branch'
            : 'Work happens on branches away from the main line',
        summary: onMainLine
            ? 'Every commit lands directly on $branch with no branch in '
                'between. Simple, but anything committed is immediately part of '
                'the main line.'
            : 'Commits are going to $branch rather than the main line, so this '
                'work can be finished and reviewed before it joins everything else.',
        reasoning: onMainLine
            ? 'Trunk-based work keeps history linear and avoids long-lived '
                'merges, provided the main line is kept working.'
            : 'Branching isolates unfinished work from the main line.',
        consequences: onMainLine
            ? 'A broken commit affects everyone immediately.'
            : 'Branches need merging, and drift if left too long.',
        evidence: evidence,
      ));
    }

    return out;
  }

  /// Decisions the team wrote down themselves. These outrank anything inferred.
  static List<_Candidate> _detectRecordedDecisions(ProjectSignals signals) {
    const folders = [
      'docs/adr', 'docs/decisions', 'docs/architecture/decisions',
      'adr', 'decisions', 'doc/adr',
    ];

    for (final folder in folders) {
      final dir = Directory(
        '${signals.projectPath}${Platform.pathSeparator}'
        '${folder.replaceAll('/', Platform.pathSeparator)}',
      );
      if (!dir.existsSync()) continue;

      List<File> files;
      try {
        files = dir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.md'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
      } catch (_) {
        continue;
      }
      if (files.isEmpty) continue;

      final candidates = <_Candidate>[];
      for (final file in files.take(25)) {
        final name = file.path.split(Platform.pathSeparator).last;
        List<String> lines;
        try {
          lines = file.readAsLinesSync();
        } catch (_) {
          continue;
        }

        final title = lines
            .firstWhere((l) => l.trimLeft().startsWith('#'), orElse: () => name)
            .replaceAll(RegExp(r'^#+\s*'), '')
            .trim();
        if (title.isEmpty) continue;

        final body = _adrSection(lines, const ['context', 'rationale', 'why']) ?? '';
        final decisionText = _adrSection(lines, const ['decision']) ?? '';

        final evidence = <DecisionEvidence>[
          _ev(
            EvidenceSource.documentation,
            '$folder/$name',
            'Decision record written by the team.',
          ),
        ];
        _addOriginEvidence(evidence, signals.addedBy('$folder/$name'));

        candidates.add(
          _Candidate(
            key: 'adr:$name',
            slot: 'adr:$name',
            subject: title,
            type: 'Architecture',
            title: title,
            summary: decisionText.isNotEmpty ? decisionText : body,
            reasoning: body.isNotEmpty
                ? body
                : 'Recorded deliberately by the team in $folder/$name.',
            consequences: _adrSection(lines, const ['consequence', 'consequences']) ?? '',
            evidence: evidence,
            affectedFiles: ['$folder/$name'],
          ),
        );
      }

      if (candidates.isNotEmpty) return candidates;
    }

    return const [];
  }

  static String? _adrSection(List<String> lines, List<String> wanted) {
    for (int i = 0; i < lines.length; i++) {
      final line = lines[i].trimLeft();
      if (!line.startsWith('#')) continue;

      final heading = line.replaceAll(RegExp(r'^#+\s*'), '').trim().toLowerCase();
      if (!wanted.any(heading.startsWith)) continue;

      final body = <String>[];
      for (int j = i + 1; j < lines.length && body.length < 6; j++) {
        if (lines[j].trimLeft().startsWith('#')) break;
        if (lines[j].trim().isEmpty) continue;
        body.add(lines[j].trim());
      }
      if (body.isNotEmpty) return body.join(' ');
    }
    return null;
  }
}

/// What a library is for, in the project's terms.
class LibraryRole {
  final String slot;
  final String type;
  final String headline;
  final String body;

  const LibraryRole(this.slot, this.type, this.headline, this.body);
}

/// Package name to the job it does. Only packages listed here are classified;
/// anything unknown is left alone rather than guessed at.
const Map<String, LibraryRole> libraryRoles = {
  // Dart / Flutter
  'provider': LibraryRole('state-management', 'State Management',
      'Shared state is kept in {p}',
      'When one screen changes something another needs to see, {p} carries it across instead of it being passed down by hand.'),
  'riverpod': LibraryRole('state-management', 'State Management',
      'Shared state is kept in {p}',
      'When one screen changes something another needs to see, {p} carries it across instead of it being passed down by hand.'),
  'flutter_riverpod': LibraryRole('state-management', 'State Management',
      'Shared state is kept in {p}',
      'When one screen changes something another needs to see, {p} carries it across instead of it being passed down by hand.'),
  'flutter_bloc': LibraryRole('state-management', 'State Management',
      'Shared state is kept in {p}',
      'State changes flow through {p} as explicit events, so what caused a change is always traceable.'),
  'get_it': LibraryRole('dependency-injection', 'Architecture',
      'Services are wired together with {p}',
      '{p} hands each part of the app the services it needs, so nothing builds its own copy.'),
  'go_router': LibraryRole('navigation', 'UI Architecture',
      'Screens are navigated with {p}',
      'Moving between screens goes through {p}, so every route is defined in one place.'),
  'auto_route': LibraryRole('navigation', 'UI Architecture',
      'Screens are navigated with {p}',
      'Moving between screens goes through {p}, so every route is defined in one place.'),
  'http': LibraryRole('http-client', 'Library',
      'Server requests go through {p}',
      'Anything talking to a server does it through {p}, so headers, timeouts and errors behave the same everywhere.'),
  'dio': LibraryRole('http-client', 'Library',
      'Server requests go through {p}',
      'Anything talking to a server does it through {p}, so headers, timeouts and errors behave the same everywhere.'),
  'shared_preferences': LibraryRole('device-storage', 'Storage',
      'Small settings are stored on the device with {p}',
      'Preferences that must survive a restart are written to the device using {p}.'),
  'path_provider': LibraryRole('device-storage', 'Storage',
      'Files are written to the device using {p}',
      '{p} finds the correct place to write on each platform, so file paths are not hard-coded.'),
  'flutter_secure_storage': LibraryRole('secure-storage', 'Security',
      'Sensitive values are stored with {p}',
      'Tokens and credentials go into the platform keystore through {p} rather than plain storage.'),
  'freezed': LibraryRole('data-modelling', 'Data Model',
      'Data shapes are generated with {p}',
      '{p} generates the boilerplate for data classes, so each shape is written once.'),
  'google_fonts': LibraryRole('typography', 'UI Architecture',
      'Text uses fonts from {p}',
      'Fonts load through {p} rather than being bundled and wired up by hand.'),
  'flutter_svg': LibraryRole('vector-graphics', 'UI Architecture',
      'Vector images are drawn with {p}',
      'Illustrations render through {p}, so they stay sharp at any size.'),
  'lucide_icons': LibraryRole('iconography', 'UI Architecture',
      'Icons come from {p}',
      'Every icon is drawn from the {p} set, so they all match.'),
  'intl': LibraryRole('localisation', 'Library',
      'Dates and numbers are formatted with {p}',
      '{p} formats values the way each region expects.'),
  'web_socket_channel': LibraryRole('realtime', 'Architecture',
      'Live updates stream through {p}',
      'Instead of polling, {p} holds a connection open so changes arrive as they happen.'),
  'sentry_flutter': LibraryRole('error-reporting', 'Observability',
      'Crashes are reported by {p}',
      'When something breaks in front of a user, {p} sends the details back.'),

  // JavaScript / TypeScript
  'react': LibraryRole('ui-framework', 'Framework',
      'Screens are built with {p}',
      'Everything the user sees is built out of {p} components.'),
  'vue': LibraryRole('ui-framework', 'Framework',
      'Screens are built with {p}',
      'Everything the user sees is built out of {p} components.'),
  'next': LibraryRole('app-framework', 'Framework',
      'The app is built on {p}',
      '{p} handles routing, rendering and the build so those are not assembled by hand.'),
  'express': LibraryRole('server-framework', 'Framework',
      'Web requests are served by {p}',
      'Incoming requests are received and routed by {p}.'),
  'fastify': LibraryRole('server-framework', 'Framework',
      'Web requests are served by {p}',
      'Incoming requests are received and routed by {p}.'),
  'zustand': LibraryRole('state-management', 'State Management',
      'Shared state is kept in {p}',
      '{p} holds state outside the component tree, so any component can read it without prop drilling.'),
  'redux': LibraryRole('state-management', 'State Management',
      'Shared state is kept in {p}',
      'State changes flow through {p} as explicit actions, so what caused a change is traceable.'),
  '@tanstack/react-query': LibraryRole('server-state', 'Caching',
      'Server data is cached by {p}',
      '{p} remembers what the server already returned, so the same data is not fetched twice.'),
  'axios': LibraryRole('http-client', 'Library',
      'Server requests go through {p}',
      'Anything talking to a server does it through {p}, so headers and errors behave consistently.'),
  'tailwindcss': LibraryRole('styling', 'UI Architecture',
      'The interface is styled with {p}',
      'Colours, spacing and layout come from {p} rather than hand-written CSS per file.'),
  'vite': LibraryRole('build-tool', 'Infrastructure',
      'The app is bundled by {p}',
      '{p} turns the source into what actually ships, and rebuilds it while you work.'),
  'typescript': LibraryRole('type-system', 'Code Quality',
      'Types are checked by {p}',
      '{p} catches mistakes like a misspelled field before the code ever runs.'),
  'zod': LibraryRole('validation', 'Security',
      'Incoming data is validated with {p}',
      'Data from outside is checked by {p} first, so bad input is rejected at the edge.'),
  'dotenv': LibraryRole('configuration', 'Project Configuration',
      'Settings are loaded by {p}',
      '{p} reads configuration from the environment, so nothing sensitive is written into the code.'),
  'ws': LibraryRole('realtime', 'Architecture',
      'Live updates stream through {p}',
      '{p} holds a socket open so changes reach clients as they happen.'),
  'socket.io': LibraryRole('realtime', 'Architecture',
      'Live updates stream through {p}',
      '{p} holds a connection open so changes reach clients as they happen.'),
  'redis': LibraryRole('caching', 'Caching',
      'Hot data is cached in {p}',
      'Frequently read data is kept in {p} so it is not fetched or recomputed every time.'),
  'stripe': LibraryRole('payments', 'Security',
      'Payments are taken through {p}',
      'Card details go straight to {p} and never touch this codebase.'),
  'pino': LibraryRole('logging', 'Observability',
      'The server logs through {p}',
      '{p} writes structured logs, so what happened can be searched rather than guessed at.'),
  'winston': LibraryRole('logging', 'Observability',
      'The server logs through {p}',
      '{p} writes structured logs, so what happened can be searched rather than guessed at.'),
  'cors': LibraryRole('cors-policy', 'Security',
      'Cross-origin access is controlled by {p}',
      '{p} decides which other sites may call this server from a browser.'),

  // Python
  'django': LibraryRole('server-framework', 'Framework',
      'The app is built on {p}',
      '{p} provides the routing, ORM and admin layer this project is built around.'),
  'flask': LibraryRole('server-framework', 'Framework',
      'Web requests are served by {p}',
      'Incoming requests are received and routed by {p}.'),
  'fastapi': LibraryRole('server-framework', 'Framework',
      'Web requests are served by {p}',
      'Incoming requests are received and routed by {p}, with validation built in.'),
  'pydantic': LibraryRole('validation', 'Data Model',
      'Data shapes are validated with {p}',
      '{p} checks that data matches its declared shape before it is used.'),
  'requests': LibraryRole('http-client', 'Library',
      'Server requests go through {p}',
      'Outbound HTTP calls are made with {p}.'),
  'celery': LibraryRole('background-jobs', 'Architecture',
      'Slow work runs in the background through {p}',
      'Long jobs are handed to {p} so a request does not wait for them.'),
};
