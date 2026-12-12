import 'dart:convert';
import 'package:crypto/crypto.dart';

/// Risk classification for agent command execution.
enum CommandRiskLevel {
  low,
  medium,
  high,
  critical,
}

extension CommandRiskLevelX on CommandRiskLevel {
  String toLabel() {
    switch (this) {
      case CommandRiskLevel.low:
        return 'LOW';
      case CommandRiskLevel.medium:
        return 'MEDIUM';
      case CommandRiskLevel.high:
        return 'HIGH';
      case CommandRiskLevel.critical:
        return 'CRITICAL';
    }
  }

  String toHexColor() {
    switch (this) {
      case CommandRiskLevel.low:
        return '#10B981'; // Emerald Green
      case CommandRiskLevel.medium:
        return '#F59E0B'; // Amber Yellow
      case CommandRiskLevel.high:
        return '#F97316'; // Deep Orange
      case CommandRiskLevel.critical:
        return '#EF4444'; // Bright Red
    }
  }
}

/// Security Policy verdict decision.
enum PolicyDecision {
  allow,
  approvalRequired,
  block,
}

extension PolicyDecisionX on PolicyDecision {
  String toLabel() {
    switch (this) {
      case PolicyDecision.allow:
        return 'ALLOW';
      case PolicyDecision.approvalRequired:
        return 'APPROVAL_REQUIRED';
      case PolicyDecision.block:
        return 'BLOCK';
    }
  }
}

/// Normalized canonical command model for Kravinn Command Gate.
class CommandRequest {
  final String commandId;
  final String projectId;
  final String sessionId;
  final String taskId;
  final String agentId;
  final String toolName;
  final String toolType;
  final String executable;
  final List<String> arguments;
  final String rawCommand;
  final String workingDirectory;
  final String timestamp;
  String status; // 'pending', 'approved', 'rejected', 'expired', 'blocked'
  String? verdictAt;
  final String commandHash;
  CommandRiskLevel riskLevel;
  PolicyDecision decision;
  List<String> reasons;

  CommandRequest({
    required this.commandId,
    required this.projectId,
    required this.sessionId,
    required this.taskId,
    required this.agentId,
    required this.toolName,
    required this.toolType,
    required this.executable,
    required this.arguments,
    required this.rawCommand,
    required this.workingDirectory,
    required this.timestamp,
    this.status = 'pending',
    this.verdictAt,
    required this.commandHash,
    required this.riskLevel,
    required this.decision,
    required this.reasons,
  });

  /// Factory constructor to parse raw command payload from DSH or REST input.
  factory CommandRequest.fromRaw({
    required String rawCommand,
    required String projectPath,
    String? commandId,
    String? agentId,
    String? cwd,
    String? sessionId,
    String? taskId,
    String? toolName,
  }) {
    final now = DateTime.now().toUtc().toIso8601String();
    final effectiveAgent = (agentId != null && agentId.isNotEmpty && agentId != 'DeepSeek Harness')
        ? agentId
        : 'AI Agent';
    final effectiveTool = (toolName != null && toolName.isNotEmpty) ? toolName : 'run_command';
    final effectiveCwd = (cwd != null && cwd.isNotEmpty) ? cwd : projectPath;
    final effectiveSession = (sessionId != null && sessionId.isNotEmpty) ? sessionId : 'default_session';
    final effectiveTask = (taskId != null && taskId.isNotEmpty) ? taskId : 'task_1';

    final normalized = CommandNormalizer.normalize(rawCommand);
    final id = (commandId != null && commandId.isNotEmpty)
        ? commandId
        : 'cmd_${rawCommand.hashCode.abs()}_${DateTime.now().millisecondsSinceEpoch}';

    final hashInput = '$rawCommand|$projectPath|$effectiveCwd|$effectiveSession';
    final hash = sha256.convert(utf8.encode(hashInput)).toString().substring(0, 16);

    final req = CommandRequest(
      commandId: id,
      projectId: projectPath,
      sessionId: effectiveSession,
      taskId: effectiveTask,
      agentId: effectiveAgent,
      toolName: effectiveTool,
      toolType: 'terminal',
      executable: normalized.executable,
      arguments: normalized.arguments,
      rawCommand: rawCommand,
      workingDirectory: effectiveCwd,
      timestamp: now,
      status: 'pending',
      commandHash: hash,
      riskLevel: CommandRiskLevel.low,
      decision: PolicyDecision.approvalRequired,
      reasons: [],
    );

    SecurityPolicyEngine.evaluate(req, projectPath: projectPath);
    return req;
  }

  Map<String, dynamic> toJson() => {
        'id': commandId,
        'commandId': commandId,
        'projectId': projectId,
        'sessionId': sessionId,
        'taskId': taskId,
        'agent': agentId,
        'agentId': agentId,
        'toolName': toolName,
        'toolType': toolType,
        'executable': executable,
        'arguments': arguments,
        'command': rawCommand,
        'rawCommand': rawCommand,
        'cwd': workingDirectory,
        'workingDirectory': workingDirectory,
        'proposedAt': timestamp,
        'timestamp': timestamp,
        'status': status,
        'verdictAt': verdictAt,
        'commandHash': commandHash,
        'riskLevel': riskLevel.toLabel(),
        'riskColorHex': riskLevel.toHexColor(),
        'decision': decision.toLabel(),
        'reasons': reasons,
      };

  factory CommandRequest.fromJson(Map<String, dynamic> json, {required String projectPath}) {
    final rawCommand = (json['command'] ?? json['rawCommand'] ?? '').toString();
    final req = CommandRequest.fromRaw(
      rawCommand: rawCommand,
      projectPath: projectPath,
      commandId: json['id']?.toString() ?? json['commandId']?.toString(),
      agentId: json['agent']?.toString() ?? json['agentId']?.toString(),
      cwd: json['cwd']?.toString() ?? json['workingDirectory']?.toString(),
      sessionId: json['sessionId']?.toString(),
      taskId: json['taskId']?.toString(),
      toolName: json['toolName']?.toString(),
    );

    req.status = (json['status'] ?? 'pending').toString();
    req.verdictAt = json['verdictAt']?.toString();
    return req;
  }
}

/// Parsed normalized command components.
class NormalizedCommand {
  final String executable;
  final List<String> arguments;
  final bool hasPipes;
  final bool hasRedirection;
  final bool hasChaining;

  NormalizedCommand({
    required this.executable,
    required this.arguments,
    required this.hasPipes,
    required this.hasRedirection,
    required this.hasChaining,
  });
}

/// Normalizes shell string commands into canonical executable and args.
class CommandNormalizer {
  static NormalizedCommand normalize(String rawCommand) {
    final trimmed = rawCommand.trim();
    final hasPipes = trimmed.contains('|');
    final hasRedirection = trimmed.contains('>') || trimmed.contains('<');
    final hasChaining = trimmed.contains('&&') || trimmed.contains('||') || trimmed.contains(';');

    final tokens = _tokenize(trimmed);
    if (tokens.isEmpty) {
      return NormalizedCommand(
        executable: 'unknown',
        arguments: [],
        hasPipes: hasPipes,
        hasRedirection: hasRedirection,
        hasChaining: hasChaining,
      );
    }

    String exec = tokens.first;
    // Normalize path slashes and strip extensions for known CLI tools
    if (exec.contains('/') || exec.contains('\\')) {
      exec = exec.split(RegExp(r'[/\\]')).last;
    }
    if (exec.toLowerCase().endsWith('.exe') || exec.toLowerCase().endsWith('.bat') || exec.toLowerCase().endsWith('.cmd')) {
      exec = exec.substring(0, exec.lastIndexOf('.'));
    }

    return NormalizedCommand(
      executable: exec.toLowerCase(),
      arguments: tokens.skip(1).toList(),
      hasPipes: hasPipes,
      hasRedirection: hasRedirection,
      hasChaining: hasChaining,
    );
  }

  static List<String> _tokenize(String input) {
    final List<String> result = [];
    final StringBuffer current = StringBuffer();
    bool inQuote = false;
    String quoteChar = '';

    for (int i = 0; i < input.length; i++) {
      final char = input[i];
      if (inQuote) {
        if (char == quoteChar) {
          inQuote = false;
        } else {
          current.write(char);
        }
      } else {
        if (char == '"' || char == "'") {
          inQuote = true;
          quoteChar = char;
        } else if (char.trim().isEmpty) {
          if (current.isNotEmpty) {
            result.add(current.toString());
            current.clear();
          }
        } else {
          current.write(char);
        }
      }
    }
    if (current.isNotEmpty) {
      result.add(current.toString());
    }
    return result;
  }
}

/// Deterministic Security Policy & Risk Evaluation Engine.
class SecurityPolicyEngine {
  static void evaluate(CommandRequest req, {required String projectPath}) {
    final reasons = <String>[];
    final exec = req.executable.toLowerCase();
    final raw = req.rawCommand.toLowerCase();
    final cwd = req.workingDirectory.toLowerCase().replaceAll('\\', '/');
    final normProject = projectPath.toLowerCase().replaceAll('\\', '/');

    CommandRiskLevel risk = CommandRiskLevel.low;
    PolicyDecision decision = PolicyDecision.approvalRequired;

    // 1. Boundary Check: Ensure working directory is inside project root
    if (cwd.isNotEmpty && !cwd.startsWith(normProject) && !normProject.startsWith(cwd)) {
      if (cwd.contains('..') || cwd.contains('/etc') || cwd.contains('/system') || cwd.contains('.ssh') || cwd.contains('.aws')) {
        risk = CommandRiskLevel.critical;
        decision = PolicyDecision.block;
        reasons.add('Access outside canonical project boundary detected');
      }
    }

    // 2. Privilege Escalation Check
    if (exec == 'sudo' || exec == 'su' || exec == 'runas' || raw.contains('sudo ') || raw.contains('runas ')) {
      risk = CommandRiskLevel.critical;
      decision = PolicyDecision.block;
      reasons.add('Privilege escalation attempt (sudo/runas)');
    }

    // 3. Destructive Command Patterns
    if (raw.contains('rm -rf') ||
        raw.contains('del /s') ||
        raw.contains('format ') ||
        raw.contains('mkfs') ||
        raw.contains('git reset --hard') ||
        raw.contains('git push --force') ||
        raw.contains('git push -f')) {
      risk = CommandRiskLevel.critical;
      decision = PolicyDecision.approvalRequired;
      reasons.add('Potentially destructive operation detected');
    }

    // 4. Dangerous Shell Constructs
    if (raw.contains('\$(') || raw.contains('`') || raw.contains('; rm') || raw.contains('&& rm')) {
      risk = CommandRiskLevel.high;
      decision = PolicyDecision.approvalRequired;
      reasons.add('Complex subshell or chained command injection pattern');
    }

    // 5. Dependency & State Modifications
    if (exec == 'npm' || exec == 'pnpm' || exec == 'yarn' || exec == 'flutter' || exec == 'cargo' || exec == 'pip') {
      if (raw.contains('install') || raw.contains('add') || raw.contains('pub get') || raw.contains('upgrade')) {
        if (risk.index < CommandRiskLevel.medium.index) {
          risk = CommandRiskLevel.medium;
        }
        reasons.add('Package manifest / dependency modification');
      }
    }

    // 6. Network Access Operations
    if (exec == 'curl' || exec == 'wget' || exec == 'ssh' || exec == 'scp' || exec == 'nc') {
      if (risk.index < CommandRiskLevel.medium.index) {
        risk = CommandRiskLevel.medium;
      }
      reasons.add('External network request');
    }

    // 7. Known Safe Read-Only Commands
    if ((exec == 'git' && (raw.contains('status') || raw.contains('diff') || raw.contains('log'))) ||
        (exec == 'flutter' && (raw.contains('analyze') || raw.contains('doctor'))) ||
        (exec == 'npm' && (raw.contains('test') || raw.contains('run test')))) {
      if (risk == CommandRiskLevel.low) {
        reasons.add('Safe read-only / static check command');
      }
    }

    req.riskLevel = risk;
    req.decision = decision;
    req.reasons = reasons;
  }
}
