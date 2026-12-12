import 'dart:convert';
import 'dart:io';

import 'project_data_store.dart';

/// Where a piece of evidence came from. Weight reflects how much a source can
/// be trusted to prove a decision was really made.
enum EvidenceSource {
  manifest,       // a dependency declared in package.json / pubspec.yaml
  configuration,  // a config file that switches the thing on
  implementation, // source files that actually import or call it
  git,            // the commit that introduced it, and its message
  test,           // tests that exercise it
  documentation,  // an ADR or README the team wrote
  developer,      // the developer said so, by hand
  filesystem,     // a directory or file layout
}

extension EvidenceSourceWeight on EvidenceSource {
  /// How much this kind of evidence moves confidence.
  ///
  /// A developer stating something outranks everything. A dependency line on
  /// its own proves only intent, so it is weighted lowest.
  double get weight {
    switch (this) {
      case EvidenceSource.developer:
        return 1.00;
      case EvidenceSource.documentation:
        return 0.85;
      case EvidenceSource.test:
        return 0.80;
      case EvidenceSource.implementation:
        return 0.75;
      case EvidenceSource.git:
        return 0.60;
      case EvidenceSource.configuration:
        return 0.55;
      case EvidenceSource.filesystem:
        return 0.40;
      case EvidenceSource.manifest:
        return 0.35;
    }
  }

  String get id => toString().split('.').last;

  static EvidenceSource parse(String value) {
    return EvidenceSource.values.firstWhere(
      (e) => e.id == value,
      orElse: () => EvidenceSource.filesystem,
    );
  }
}

/// One observable fact backing a decision.
class DecisionEvidence {
  final EvidenceSource sourceType;

  /// The file, commit hash or directory this came from.
  final String sourceId;

  final String description;
  final DateTime timestamp;

  /// How directly this bears on the decision, 0..1.
  final double relevance;

  /// How certain we are the observation itself is correct, 0..1.
  final double confidence;

  /// Descriptions are scrubbed on the way in, so a credential that appears in
  /// a config file or a commit message never reaches storage or the network.
  DecisionEvidence({
    required this.sourceType,
    required this.sourceId,
    required String description,
    required this.timestamp,
    this.relevance = 1.0,
    this.confidence = 1.0,
  }) : description = SecretRedactor.scrub(description);

  /// Stable identity, so re-scanning does not pile up copies of the same fact.
  String get fingerprint => '${sourceType.id}|$sourceId|$description';

  Map<String, dynamic> toJson() => {
        'sourceType': sourceType.id,
        'sourceId': sourceId,
        'description': description,
        'timestamp': timestamp.toIso8601String(),
        'relevance': relevance,
        'confidence': confidence,
      };

  factory DecisionEvidence.fromJson(Map<dynamic, dynamic> json) {
    return DecisionEvidence(
      sourceType: EvidenceSourceWeight.parse(json['sourceType']?.toString() ?? ''),
      sourceId: json['sourceId']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ?? DateTime.now(),
      relevance: (json['relevance'] as num?)?.toDouble() ?? 1.0,
      confidence: (json['confidence'] as num?)?.toDouble() ?? 1.0,
    );
  }
}

/// Lifecycle of a decision, from first sighting to retirement.
enum DecisionStatus { candidate, supported, verified, active, superseded, archived }

extension DecisionStatusId on DecisionStatus {
  String get id => toString().split('.').last;

  String get label {
    switch (this) {
      case DecisionStatus.candidate:
        return 'Possible';
      case DecisionStatus.supported:
        return 'Supported';
      case DecisionStatus.verified:
        return 'Verified';
      case DecisionStatus.active:
        return 'Active';
      case DecisionStatus.superseded:
        return 'Superseded';
      case DecisionStatus.archived:
        return 'Archived';
    }
  }

  static DecisionStatus parse(String value) {
    return DecisionStatus.values.firstWhere(
      (e) => e.id == value,
      orElse: () => DecisionStatus.candidate,
    );
  }
}

enum ApprovalStatus { none, approved, rejected, locked }

extension ApprovalStatusId on ApprovalStatus {
  String get id => toString().split('.').last;

  static ApprovalStatus parse(String value) {
    return ApprovalStatus.values.firstWhere(
      (e) => e.id == value,
      orElse: () => ApprovalStatus.none,
    );
  }
}

enum RiskLevel { low, medium, high, critical }

extension RiskLevelId on RiskLevel {
  String get id => toString().split('.').last;

  static RiskLevel parse(String value) {
    return RiskLevel.values.firstWhere(
      (e) => e.id == value,
      orElse: () => RiskLevel.low,
    );
  }
}

/// A dated note on how a decision changed.
class DecisionHistoryEntry {
  final DateTime at;
  final String event;

  const DecisionHistoryEntry({required this.at, required this.event});

  Map<String, dynamic> toJson() => {'at': at.toIso8601String(), 'event': event};

  factory DecisionHistoryEntry.fromJson(Map<dynamic, dynamic> json) {
    return DecisionHistoryEntry(
      at: DateTime.tryParse(json['at']?.toString() ?? '') ?? DateTime.now(),
      event: json['event']?.toString() ?? '',
    );
  }
}

/// A technical decision discovered in a real project.
///
/// Everything here is derived from something observable. Nothing is invented:
/// if the project does not show it, the field stays empty.
class Decision {
  /// Stable identity across scans. Two sightings of the same choice share this,
  /// which is what stops "Use Postgres" and "Postgres selected" becoming two
  /// separate records.
  final String key;

  final String decisionId;
  final String projectId;

  String title;
  String summary;
  String type;

  /// The question this answers, e.g. `database` or `state-management`.
  /// Two active decisions in one slot are in conflict.
  String slot;

  /// What the project settled on, e.g. `riverpod`.
  String subject;

  /// What sort of evidence this decision can ever accumulate.
  ///
  /// A library choice can be implemented and tested, so it is held to that
  /// standard. A licence or a platform target cannot be — the file either
  /// exists or it does not — so demanding implementation evidence would leave
  /// a certain fact stuck at "possible" forever.
  String dimension;

  DecisionStatus status;
  ApprovalStatus approvalStatus;

  double confidence;
  RiskLevel risk;
  List<String> riskReasons;

  DateTime createdAt;
  DateTime updatedAt;
  DateTime detectedAt;
  DateTime? lastVerifiedAt;

  String createdBy;
  String actorType;

  String currentState;
  String previousState;

  List<DecisionEvidence> evidence;
  List<String> affectedFiles;
  List<String> affectedModules;
  List<String> affectedDependencies;
  List<String> affectedTests;
  List<String> relatedCommits;

  List<String> alternatives;
  String reasoningSummary;
  String consequences;
  String recommendation;

  String? supersedesDecisionId;
  String? supersededByDecisionId;

  List<DecisionHistoryEntry> history;

  Decision({
    required this.key,
    required this.decisionId,
    required this.projectId,
    required this.title,
    required this.summary,
    required this.type,
    required this.slot,
    required this.subject,
    required this.status,
    this.dimension = 'code',
    this.approvalStatus = ApprovalStatus.none,
    this.confidence = 0.0,
    this.risk = RiskLevel.low,
    List<String>? riskReasons,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? detectedAt,
    this.lastVerifiedAt,
    this.createdBy = 'Kravinn decision engine',
    this.actorType = 'engine',
    this.currentState = '',
    this.previousState = '',
    List<DecisionEvidence>? evidence,
    List<String>? affectedFiles,
    List<String>? affectedModules,
    List<String>? affectedDependencies,
    List<String>? affectedTests,
    List<String>? relatedCommits,
    List<String>? alternatives,
    this.reasoningSummary = '',
    this.consequences = '',
    this.recommendation = '',
    this.supersedesDecisionId,
    this.supersededByDecisionId,
    List<DecisionHistoryEntry>? history,
  })  : riskReasons = riskReasons ?? [],
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now(),
        detectedAt = detectedAt ?? DateTime.now(),
        evidence = evidence ?? [],
        affectedFiles = affectedFiles ?? [],
        affectedModules = affectedModules ?? [],
        affectedDependencies = affectedDependencies ?? [],
        affectedTests = affectedTests ?? [],
        relatedCommits = relatedCommits ?? [],
        alternatives = alternatives ?? [],
        history = history ?? [];

  bool get isLive =>
      status != DecisionStatus.superseded && status != DecisionStatus.archived;

  /// Total supporting observations, shown in the UI as "N supporting events".
  int get evidenceCount => evidence.length;

  void note(String event) {
    // Repeating the last note on every scan would drown the real changes.
    if (history.isNotEmpty && history.last.event == event) return;
    history.add(DecisionHistoryEntry(at: DateTime.now(), event: event));
    if (history.length > 40) history.removeAt(0);
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'decisionId': decisionId,
        'projectId': projectId,
        'title': title,
        'summary': summary,
        'type': type,
        'slot': slot,
        'subject': subject,
        'dimension': dimension,
        'status': status.id,
        'statusLabel': status.label,
        'approvalStatus': approvalStatus.id,
        'confidence': confidence,
        'confidencePercent': (confidence * 100).round(),
        'risk': risk.id,
        'riskReasons': riskReasons,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'detectedAt': detectedAt.toIso8601String(),
        'lastVerifiedAt': lastVerifiedAt?.toIso8601String(),
        'createdBy': createdBy,
        'actorType': actorType,
        'currentState': currentState,
        'previousState': previousState,
        'evidence': evidence.map((e) => e.toJson()).toList(),
        'evidenceCount': evidence.length,
        'affectedFiles': affectedFiles,
        'affectedModules': affectedModules,
        'affectedDependencies': affectedDependencies,
        'affectedTests': affectedTests,
        'relatedCommits': relatedCommits,
        'alternatives': alternatives,
        'reasoningSummary': reasoningSummary,
        'consequences': consequences,
        'recommendation': recommendation,
        'supersedesDecisionId': supersedesDecisionId,
        'supersededByDecisionId': supersededByDecisionId,
        'history': history.map((h) => h.toJson()).toList(),
      };

  factory Decision.fromJson(Map<dynamic, dynamic> json) {
    List<String> strings(String field) =>
        ((json[field] as List?) ?? const []).map((e) => e.toString()).toList();

    return Decision(
      key: json['key']?.toString() ?? '',
      decisionId: json['decisionId']?.toString() ?? '',
      projectId: json['projectId']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      summary: json['summary']?.toString() ?? '',
      type: json['type']?.toString() ?? 'Other',
      slot: json['slot']?.toString() ?? '',
      subject: json['subject']?.toString() ?? '',
      dimension: json['dimension']?.toString() ?? 'code',
      status: DecisionStatusId.parse(json['status']?.toString() ?? ''),
      approvalStatus: ApprovalStatusId.parse(json['approvalStatus']?.toString() ?? ''),
      confidence: (json['confidence'] as num?)?.toDouble() ?? 0.0,
      risk: RiskLevelId.parse(json['risk']?.toString() ?? ''),
      riskReasons: strings('riskReasons'),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? ''),
      detectedAt: DateTime.tryParse(json['detectedAt']?.toString() ?? ''),
      lastVerifiedAt: DateTime.tryParse(json['lastVerifiedAt']?.toString() ?? ''),
      createdBy: json['createdBy']?.toString() ?? 'Kravinn decision engine',
      actorType: json['actorType']?.toString() ?? 'engine',
      currentState: json['currentState']?.toString() ?? '',
      previousState: json['previousState']?.toString() ?? '',
      evidence: ((json['evidence'] as List?) ?? const [])
          .whereType<Map>()
          .map(DecisionEvidence.fromJson)
          .toList(),
      affectedFiles: strings('affectedFiles'),
      affectedModules: strings('affectedModules'),
      affectedDependencies: strings('affectedDependencies'),
      affectedTests: strings('affectedTests'),
      relatedCommits: strings('relatedCommits'),
      alternatives: strings('alternatives'),
      reasoningSummary: json['reasoningSummary']?.toString() ?? '',
      consequences: json['consequences']?.toString() ?? '',
      recommendation: json['recommendation']?.toString() ?? '',
      supersedesDecisionId: json['supersedesDecisionId']?.toString(),
      supersededByDecisionId: json['supersededByDecisionId']?.toString(),
      history: ((json['history'] as List?) ?? const [])
          .whereType<Map>()
          .map(DecisionHistoryEntry.fromJson)
          .toList(),
    );
  }
}

/// The project's decision record on disk.
///
/// Kept in Kravinn's own settings directory, in a folder for this project.
///
/// It used to live inside the project, at `.kravinn/decisions.json`, so it
/// would travel with the code and could be committed if a team wanted the
/// history shared. That cost the one claim worth making — that Kravinn only
/// reads what you point it at — so it moved out. An existing file is migrated
/// on first read.
class DecisionStore {
  static const String fileName = 'decisions.json';

  final String projectPath;
  final Map<String, Decision> _byKey = {};

  DecisionStore(this.projectPath);

  List<Decision> get all => _byKey.values.toList();

  Decision? byKey(String key) => _byKey[key];

  Decision? byId(String id) {
    for (final decision in _byKey.values) {
      if (decision.decisionId == id) return decision;
    }
    return null;
  }

  void put(Decision decision) => _byKey[decision.key] = decision;

  void remove(String key) => _byKey.remove(key);

  File get _file => ProjectDataStore.migratedFile(projectPath, fileName);

  Future<void> load() async {
    _byKey.clear();
    try {
      if (!await _file.exists()) return;
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is! Map) return;

      for (final entry in (decoded['decisions'] as List?) ?? const []) {
        if (entry is! Map) continue;
        final decision = Decision.fromJson(entry);
        if (decision.key.isNotEmpty) _byKey[decision.key] = decision;
      }
    } catch (_) {
      // A damaged store must not stop the project from being scanned; the
      // engine will simply rebuild what it can observe.
    }
  }

  Future<void> save() async {
    try {
      await _file.parent.create(recursive: true);
      final payload = {
        'version': 1,
        'decisions': all.map((d) => d.toJson()).toList(),
      };
      await _file.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    } catch (_) {
      // Saving is best effort — the in-memory record still serves this session.
    }
  }
}

/// Keeps credentials out of anything Kravinn stores or transmits.
///
/// Evidence descriptions are built from real file contents and commit messages,
/// and either can contain a key someone pasted by mistake. A stored secret is a
/// breach waiting to happen, so values that look like credentials are masked
/// before they are ever written to disk or sent to a paired device.
class SecretRedactor {
  static final List<RegExp> _patterns = [
    // key = value / "key": "value" where the key names something sensitive.
    // The key itself may be quoted, as it is in JSON.
    RegExp(
      r'''(['"]?\b(?:api[_-]?key|secret|token|password|passwd|pwd|credential|private[_-]?key|access[_-]?key|auth)\b['"]?\s*[:=]\s*)(['"]?)([^\s'",;]{6,})''',
      caseSensitive: false,
    ),
    // Common vendor key shapes
    RegExp(r'\b(sk|pk|rk)_(live|test)_[A-Za-z0-9]{8,}\b'),
    // AI provider keys: the ones a Kravinn user is most likely to have pasted
    // somewhere near their agents. Anthropic and OpenAI both begin sk-, so
    // the Anthropic shape is listed first and the generic one needs length.
    RegExp(r'\bsk-ant-[A-Za-z0-9_\-]{10,}'),
    RegExp(r'\bsk-[A-Za-z0-9_\-]{20,}'),
    RegExp(r'\bgsk_[A-Za-z0-9_\-]{20,}'),
    RegExp(r'\bxai-[A-Za-z0-9_\-]{20,}'),
    RegExp(r'\bgh[pousr]_[A-Za-z0-9]{20,}\b'),
    RegExp(r'\bAKIA[0-9A-Z]{16}\b'),
    RegExp(r'\bAIza[0-9A-Za-z_\-]{30,}\b'),
    RegExp(r'\bxox[baprs]-[A-Za-z0-9-]{10,}\b'),
    // Bearer tokens and JWTs
    RegExp(r'\bey[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b'),
    // Credentials embedded in a URL
    RegExp(r'([a-zA-Z][a-zA-Z0-9+.-]*://)([^:/\s]+):([^@/\s]+)@'),
    // PEM blocks
    RegExp(r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----'),
  ];

  static const String mask = '[redacted]';

  /// Returns [value] with anything credential-shaped replaced by [mask].
  static String scrub(String value) {
    if (value.isEmpty) return value;
    var out = value;

    // Keep the name, drop the value: "API_KEY = [redacted]" still tells the
    // reader which setting was involved without exposing it.
    out = out.replaceAllMapped(_patterns[0], (m) => '${m[1]}${m[2] ?? ''}$mask');
    // The URL pattern keeps the scheme and user and masks only the password;
    // it is found by identity so adding a pattern above it cannot shift it.
    final urlCredential = _patterns.firstWhere((p) => p.pattern.startsWith('([a-zA-Z]'));
    out = out.replaceAllMapped(urlCredential, (m) => '${m[1]}${m[2]}:$mask@');

    for (var i = 1; i < _patterns.length; i++) {
      if (identical(_patterns[i], urlCredential)) continue;
      out = out.replaceAll(_patterns[i], mask);
    }

    return out;
  }

  /// True when [value] still looks like it carries a credential.
  static bool looksSensitive(String value) => scrub(value) != value;
}
