import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/project_details.dart';
import 'export_gate.dart';
import 'security_config.dart';

/// Builds exactly what a paired device needs, and nothing else.
///
/// The previous behaviour serialised the whole internal `ProjectDetails`
/// object, which carried the raw text of `pubspec.yaml`, the parsed
/// `package.json`, absolute filesystem paths and git author names over the
/// network. Serialising an internal model is how data leaves by accident, so
/// every field a device receives is now listed here on purpose.
class TelemetryDto {
  /// The mobile dashboard payload.
  ///
  /// Metadata only: names, counts, hashes, statuses. No file contents, no raw
  /// manifests, no absolute paths.
  static Map<String, dynamic> projectSummary(ProjectDetails details) {
    final payload = <String, dynamic>{
      'status': 'connected',
      'paired': true,
      'schemaVersion': 1,

      // Identity: the folder name, not where it lives on disk. An absolute
      // path leaks the user's account name and directory layout.
      'projectName': details.projectName,
      'name': details.projectName,
      'projectId': _projectId(details.projectPath),
      'projectKey': projectKey(details.projectPath),
      'techStack': details.techStack,

      // Counts and metrics.
      'totalFiles': details.totalFiles,
      'totalLinesOfCode': details.totalLinesOfCode,
      'totalSizeInBytes': details.totalSizeInBytes,
      'overallProgressPercent': details.overallProgressPercent,

      // Names only — the manifest itself stays on the desktop.
      'keyFiles': details.keyFiles,
      'keyFeatures': details.keyFeatures,
      'dependencies':
          (details.packageConfig['detectedDependencies'] as List?) ?? const [],

      'gitInfo': _gitInfo(details.gitInfo),
      'gitCommits': details.gitCommits.map(_commit).toList(),

      'recentModifications':
          details.recentModifications.map(_modification).toList(),
      'progressFiles': details.progressFiles.map(_progressFile).toList(),
      'progressTimeline': details.progressTimeline.map(_timelineEntry).toList(),
      'progressActivity': details.progressActivity,

      'exactDecisions': details.exactDecisions,
      'completionAudit': details.completionAudit,
      'activeAgents': details.activeAgents.map(_agent).toList(),

      // Agent Control: pending commands for mobile approval.
      // Strip absolute cwd paths — expose only the directory basename.
      'pendingCommands': details.pendingCommands.map((cmd) {
        final sanitised = Map<String, dynamic>.from(cmd);
        final cwd = sanitised['cwd']?.toString() ?? '';
        if (cwd.isNotEmpty) {
          sanitised['cwd'] = cwd.split(RegExp(r'[/\\]')).last;
        }
        return sanitised;
      }).toList(),

      // Agent Deploy: the deployment record and, while an agent is deployed,
      // the senior developer's review of the project. The review is built from
      // relative paths, counts and commit subjects only — it carries no file
      // contents and no absolute path, so it needs no special handling beyond
      // the gate every other field goes through.
      'agentDeploy': details.agentDeploy,
    };

    // Project memory — the binding rules and observations Kravinn extracted —
    // travels only when the setting allows it. The switch existed but nothing
    // honoured it, so turning it off changed nothing; now it does, and the
    // device is told the difference between "no memory" and "memory withheld"
    // so it can say which.
    if (SecurityConfig.current.allowMemoryExport) {
      payload['autoMemories'] = details.autoMemories;
    } else {
      payload['autoMemories'] = const <Map<String, dynamic>>[];
      payload['memoryExportDisabled'] = true;
    }

    // Deliberately absent: packageConfig (raw manifest text), fileTree
    // (complete path listing), agentMetadata, knowledgeNodes, projectPath.

    return ExportGate.sanitiseMap(payload, context: 'project summary');
  }

  /// A short, stable handle for a project that is not its path.
  static String _projectId(String projectPath) =>
      'prj_${projectPath.hashCode.toUnsigned(32).toRadixString(16)}';

  /// A cross-process handle for the project the user picked.
  ///
  /// The token telemetry service derives the same value from the `cwd` an agent
  /// recorded in its own session log, so a paired device can ask for one
  /// project's token usage by name-independent identity. It is one-way: the
  /// device learns which project its numbers belong to, never where that
  /// project lives on disk. [_projectId] stays as it is because devices already
  /// key their local state on it, and Dart's `hashCode` is not reproducible
  /// outside this process.
  static String projectKey(String projectPath) {
    final normalised =
        projectPath.replaceAll(r'\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();
    return sha256.convert(utf8.encode(normalised)).toString().substring(0, 16);
  }

  static Map<String, dynamic> _gitInfo(Map<String, dynamic> git) {
    final latest = (git['latestCommit'] as Map?) ?? const {};
    return {
      'hasGit': git['hasGit'] ?? false,
      'branch': git['branch'],
      'isClean': git['isClean'],
      'uncommittedCount': git['uncommittedCount'],
      if (latest.isNotEmpty)
        'latestCommit': {
          'hash': latest['hash'],
          'message': latest['message'],
          'date': latest['date'],
          'author': _author(latest['author']?.toString()),
        },
      // Remote URLs can embed credentials and reveal the hosting account, and
      // the dashboard has no use for them.
    };
  }

  static Map<String, dynamic> _commit(Map<String, dynamic> commit) => {
        'hash': commit['hash'],
        'message': commit['message'],
        'date': commit['date'],
        'author': _author(commit['author']?.toString()),
      };

  static Map<String, dynamic> _modification(Map<String, dynamic> mod) => {
        'path': mod['path'],
        'size': mod['size'],
        'modified': mod['modified'],
      };

  static Map<String, dynamic> _progressFile(Map<String, dynamic> file) => {
        'name': file['name'],
        'path': file['path'],
        'additions': file['additions'],
        'deletions': file['deletions'],
        'totalChanges': file['totalChanges'],
        'timeAgo': file['timeAgo'],
        'extension': file['extension'],
        'sizeLabel': file['sizeLabel'],
        'heading': file['heading'],
        'description': file['description'],
      };

  static Map<String, dynamic> _timelineEntry(Map<String, dynamic> entry) => {
        'time': entry['time'],
        'timestampMs': entry['timestampMs'],
        'dateGroup': entry['dateGroup'],
        'type': entry['type'],
        'action': entry['action'],
        'heading': entry['heading'],
        'target': entry['target'],
        'name': entry['name'],
        'detail': entry['detail'],
        'timeAgo': entry['timeAgo'],
        'description': entry['description'],
        if (entry['author'] != null) 'author': _author(entry['author']?.toString()),
        // DeepSeek Harness trajectory fields (empty for non-dsh events)
        if (entry['dshEventType'] != null) 'dshEventType': entry['dshEventType'],
        if (entry['dshRawContent'] != null) 'dshRawContent': entry['dshRawContent'],
        if (entry['dshToolName'] != null) 'dshToolName': entry['dshToolName'],
        if (entry['dshOutput'] != null) 'dshOutput': entry['dshOutput'],
      };

  /// Agent status without process internals.
  ///
  /// PIDs and memory figures describe the user's machine rather than their
  /// project, and a paired device has no use for them.
  static Map<String, dynamic> _agent(Map<String, dynamic> agent) => {
        'id': agent['id'],
        'name': agent['name'],
        'type': agent['type'],
        'status': agent['status'],
        'workingTask': agent['workingTask'],
        'permissions': agent['permissions'],
      };

  static String? _author(String? name) {
    if (name == null || name.isEmpty) return null;
    final config = SecurityConfig.current;
    if (!config.allowAuthorExport) {
      return config.anonymiseAuthors ? ExportGate.pseudonym(name) : null;
    }
    return config.anonymiseAuthors ? ExportGate.pseudonym(name) : name;
  }
}
