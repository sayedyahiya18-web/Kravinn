import 'dart:convert';

/// Comprehensive data model containing every detail of a selected project.
class ProjectDetails {
  final String projectPath;
  final String projectName;
  final String techStack;
  final int totalFiles;
  final int totalLinesOfCode;
  final int totalSizeInBytes;
  final List<String> keyFiles;
  final List<String> keyFeatures;
  final Map<String, dynamic> packageConfig;
  final Map<String, dynamic> gitInfo;
  final List<Map<String, dynamic>> fileTree;
  final Map<String, dynamic> agentMetadata;
  final List<Map<String, dynamic>> recentModifications;
  final List<Map<String, dynamic>> autoMemories;
  final List<Map<String, dynamic>> exactDecisions;
  final List<Map<String, dynamic>> knowledgeNodes;
  final List<Map<String, dynamic>> activeAgents;
  final Map<String, dynamic> completionAudit;
  final List<Map<String, dynamic>> gitCommits;
  final List<Map<String, dynamic>> progressFiles;
  final List<Map<String, dynamic>> progressTimeline;
  final Map<String, dynamic> progressActivity;
  final int overallProgressPercent;
  final List<Map<String, dynamic>> pendingCommands;

  /// Agent Deploy: whether a review agent is deployed against this project and,
  /// when it is, the senior developer's review it produced.
  final Map<String, dynamic> agentDeploy;

  ProjectDetails({
    required this.projectPath,
    required this.projectName,
    required this.techStack,
    required this.totalFiles,
    required this.totalLinesOfCode,
    required this.totalSizeInBytes,
    required this.keyFiles,
    this.keyFeatures = const [],
    required this.packageConfig,
    required this.gitInfo,
    required this.fileTree,
    required this.agentMetadata,
    required this.recentModifications,
    required this.autoMemories,
    required this.exactDecisions,
    required this.knowledgeNodes,
    required this.activeAgents,
    required this.completionAudit,
    required this.gitCommits,
    required this.progressFiles,
    required this.progressTimeline,
    required this.progressActivity,
    required this.overallProgressPercent,
    this.pendingCommands = const [],
    this.agentDeploy = const {},
  });

  Map<String, dynamic> toJson() {
    return {
      'status': 'connected',
      'paired': true,
      'name': projectName,
      'projectName': projectName,
      'path': projectPath,
      'projectPath': projectPath,
      'techStack': techStack,
      'totalFiles': totalFiles,
      'totalLinesOfCode': totalLinesOfCode,
      'totalSizeInBytes': totalSizeInBytes,
      'keyFiles': keyFiles,
      'keyFeatures': keyFeatures,
      'packageConfig': packageConfig,
      'gitInfo': gitInfo,
      'fileTree': fileTree,
      'agentMetadata': agentMetadata,
      'recentModifications': recentModifications,
      'autoMemories': autoMemories,
      'exactDecisions': exactDecisions,
      'knowledgeNodes': knowledgeNodes,
      'activeAgents': activeAgents,
      'completionAudit': completionAudit,
      'gitCommits': gitCommits,
      'progressFiles': progressFiles,
      'progressTimeline': progressTimeline,
      'progressActivity': progressActivity,
      'overallProgressPercent': overallProgressPercent,
      'pendingCommands': pendingCommands,
      'agentDeploy': agentDeploy,
    };
  }

  factory ProjectDetails.fromJson(Map<String, dynamic> json) {
    return ProjectDetails(
      projectPath: json['projectPath'] ?? '',
      projectName: json['projectName'] ?? '',
      techStack: json['techStack'] ?? 'Unknown',
      totalFiles: json['totalFiles'] ?? 0,
      totalLinesOfCode: json['totalLinesOfCode'] ?? 0,
      totalSizeInBytes: json['totalSizeInBytes'] ?? 0,
      keyFiles: List<String>.from(json['keyFiles'] ?? []),
      keyFeatures: List<String>.from(json['keyFeatures'] ?? []),
      packageConfig: Map<String, dynamic>.from(json['packageConfig'] ?? {}),
      gitInfo: Map<String, dynamic>.from(json['gitInfo'] ?? {}),
      fileTree: List<Map<String, dynamic>>.from(json['fileTree'] ?? []),
      agentMetadata: Map<String, dynamic>.from(json['agentMetadata'] ?? {}),
      recentModifications: List<Map<String, dynamic>>.from(json['recentModifications'] ?? []),
      autoMemories: List<Map<String, dynamic>>.from(json['autoMemories'] ?? []),
      exactDecisions: List<Map<String, dynamic>>.from(json['exactDecisions'] ?? []),
      knowledgeNodes: List<Map<String, dynamic>>.from(json['knowledgeNodes'] ?? []),
      activeAgents: List<Map<String, dynamic>>.from(json['activeAgents'] ?? []),
      completionAudit: Map<String, dynamic>.from(json['completionAudit'] ?? {}),
      gitCommits: List<Map<String, dynamic>>.from(json['gitCommits'] ?? []),
      progressFiles: List<Map<String, dynamic>>.from(json['progressFiles'] ?? []),
      progressTimeline: List<Map<String, dynamic>>.from(json['progressTimeline'] ?? []),
      progressActivity: Map<String, dynamic>.from(json['progressActivity'] ?? {}),
      overallProgressPercent: json['overallProgressPercent'] ?? 0,
      pendingCommands: List<Map<String, dynamic>>.from(json['pendingCommands'] ?? []),
      agentDeploy: Map<String, dynamic>.from(json['agentDeploy'] ?? {}),
    );
  }

  @override
  String toString() => jsonEncode(toJson());
}
