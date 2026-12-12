import 'dart:convert';
import 'dart:io';

import 'decision_models.dart' show SecretRedactor;

/// One thing the user actually told a coding agent to do.
class UserInstruction {
  final String id;
  final String text;
  final DateTime at;
  final String agent;

  const UserInstruction({
    required this.id,
    required this.text,
    required this.at,
    this.agent = 'Coding Agent',
  });
}

/// Per-file reading state, so a rescan only costs the bytes that are new.
class _SessionState {
  int offset = 0;
  int mtimeMs = 0;
  String leftover = '';

  /// The directory the session was started in or touches.
  String? root;

  final List<UserInstruction> instructions = [];
}

/// Reads what the user has told their coding agents, straight from the agents'
/// own session logs.
///
/// Supports both Claude Code and Google Antigravity session transcripts.
/// Prompts are extracted dynamically and scrubbed before being displayed or
/// transmitted.
class UserInstructionService {
  static final Map<String, _SessionState> _sessions = {};

  /// How many instructions are kept for display, newest first.
  static const int maxInstructions = 60;

  static String? _homeDir() {
    final env = Platform.environment;
    return env['USERPROFILE'] ?? env['HOME'];
  }

  static String _normalise(String value) =>
      value.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();

  /// The instructions the user gave while working on [projectPath], newest first.
  static Future<List<UserInstruction>> readForProject(String projectPath) async {
    final home = _homeDir();
    if (home == null) return const [];

    final wanted = _normalise(projectPath);
    final collected = <UserInstruction>[];

    // 1. Claude Code session logs in ~/.claude/projects/
    final claudeRoot = Directory('$home${Platform.pathSeparator}.claude'
        '${Platform.pathSeparator}projects');
    if (await claudeRoot.exists()) {
      try {
        final projectDirs = claudeRoot.listSync().whereType<Directory>();
        for (final dir in projectDirs) {
          try {
            final files = dir
                .listSync()
                .whereType<File>()
                .where((f) => f.path.endsWith('.jsonl'));
            for (final file in files) {
              final state = await _ingest(file, isAntigravity: false, wanted: wanted);
              if (state == null) continue;
              if (state.root == null || _normalise(state.root!) != wanted) continue;
              collected.addAll(state.instructions);
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    // 2. Google Antigravity session logs in ~/.gemini/antigravity-ide/brain/ and ~/.gemini/antigravity/brain/
    final sep = Platform.pathSeparator;
    final antigravityRoots = [
      Directory('$home${sep}.gemini${sep}antigravity-ide${sep}brain'),
      Directory('$home${sep}.gemini${sep}antigravity${sep}brain'),
      Directory('$home${sep}.gemini${sep}brain'),
    ];

    for (final brainRoot in antigravityRoots) {
      if (!await brainRoot.exists()) continue;
      try {
        final convDirs = brainRoot.listSync().whereType<Directory>();
        for (final convDir in convDirs) {
          final transcriptFile = File(
            '${convDir.path}${sep}.system_generated${sep}logs${sep}transcript.jsonl',
          );
          if (!await transcriptFile.exists()) continue;

          final state = await _ingest(transcriptFile, isAntigravity: true, wanted: wanted);
          if (state == null) continue;
          if (state.root == null || _normalise(state.root!) != wanted) continue;
          collected.addAll(state.instructions);
        }
      } catch (_) {}
    }

    // Deduplicate by ID and sort newest first
    final seenIds = <String>{};
    final unique = <UserInstruction>[];
    for (final inst in collected) {
      if (seenIds.add(inst.id)) {
        unique.add(inst);
      }
    }

    unique.sort((a, b) => b.at.compareTo(a.at));
    return unique.length > maxInstructions
        ? unique.sublist(0, maxInstructions)
        : unique;
  }

  static Future<_SessionState?> _ingest(
    File file, {
    required bool isAntigravity,
    required String wanted,
  }) async {
    FileStat stat;
    try {
      stat = await file.stat();
    } catch (_) {
      return null;
    }

    var state = _sessions[file.path];

    // A file that shrank was rewritten; start over rather than read garbage.
    if (state != null && stat.size < state.offset) {
      _sessions.remove(file.path);
      state = null;
    }

    state ??= _sessions[file.path] = _SessionState();

    final mtimeMs = stat.modified.millisecondsSinceEpoch;
    if (stat.size == state.offset && mtimeMs == state.mtimeMs) return state;
    state.mtimeMs = mtimeMs;

    var chunk = '';
    if (stat.size > state.offset) {
      RandomAccessFile? handle;
      try {
        handle = await file.open();
        await handle.setPosition(state.offset);
        final bytes = await handle.read(stat.size - state.offset);
        chunk = utf8.decode(bytes, allowMalformed: true);
        state.offset += bytes.length;
      } catch (_) {
        return state;
      } finally {
        await handle?.close();
      }
    }

    final lines = (state.leftover + chunk).split('\n');
    // Whatever follows the last newline may still be being written.
    state.leftover = lines.removeLast();

    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      if (isAntigravity) {
        _ingestAntigravityLine(line, state, wanted, file);
      } else {
        _ingestClaudeLine(line, state);
      }
    }

    return state;
  }

  static void _ingestClaudeLine(String line, _SessionState state) {
    Map<String, dynamic> entry;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) return;
      entry = decoded;
    } catch (_) {
      return;
    }

    final cwd = entry['cwd'];
    if (state.root == null && cwd is String && cwd.isNotEmpty) {
      state.root = cwd;
    }

    if (entry['type'] != 'user') return;
    final origin = entry['origin'];
    if (origin is! Map || origin['kind'] != 'human') return;

    final text = _extractText(entry['message']);
    if (text.isEmpty) return;

    final at = DateTime.tryParse(entry['timestamp']?.toString() ?? '');
    if (at == null) return;

    final id = entry['uuid']?.toString() ?? '${state.instructions.length}';
    if (state.instructions.any((i) => i.id == id)) return;

    state.instructions.add(UserInstruction(
      id: id,
      text: SecretRedactor.scrub(text),
      at: at,
      agent: 'Claude Code',
    ));
  }

  static bool _lineMatchesWanted(String line, String wanted) {
    final lower = line.toLowerCase();
    final backWanted = wanted.replaceAll('/', '\\\\');
    final singleBack = wanted.replaceAll('/', '\\');
    return lower.contains(wanted) ||
        lower.contains(backWanted) ||
        lower.contains(singleBack);
  }

  static void _ingestAntigravityLine(
    String line,
    _SessionState state,
    String wanted,
    File file,
  ) {
    // If project root not yet determined, check if this line references our project
    if (state.root == null && _lineMatchesWanted(line, wanted)) {
      state.root = wanted;
    }

    Map<String, dynamic> entry;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, dynamic>) return;
      entry = decoded;
    } catch (_) {
      return;
    }

    // Double-check tool call arguments or active documents for project path
    if (state.root == null) {
      final toolCalls = entry['tool_calls'];
      if (toolCalls is List) {
        for (final tc in toolCalls) {
          if (tc is Map && tc['args'] is Map) {
            final args = tc['args'] as Map;
            for (final val in args.values) {
              if (val is String && _lineMatchesWanted(val, wanted)) {
                state.root = wanted;
                break;
              }
            }
          }
        }
      }
    }

    // Only process USER_INPUT or USER_EXPLICIT entries
    final isUserInput = entry['type'] == 'USER_INPUT' ||
        entry['source'] == 'USER_EXPLICIT';
    if (!isUserInput) return;

    final rawContent = entry['content'];
    final text = _extractAntigravityText(rawContent);
    if (text.isEmpty) return;

    // Skip internal system progress notifications
    if (text.startsWith('[Message]') && text.contains('priority=')) return;

    final at = DateTime.tryParse(
      entry['created_at']?.toString() ?? entry['timestamp']?.toString() ?? '',
    );
    if (at == null) return;

    // Derive conversation ID from file path: ~/.gemini/antigravity-ide/brain/<convId>/.system_generated/logs/transcript.jsonl
    final parts = file.path.split(Platform.pathSeparator);
    final brainIndex = parts.indexOf('brain');
    final convId = (brainIndex != -1 && brainIndex + 1 < parts.length)
        ? parts[brainIndex + 1]
        : file.parent.parent.parent.path.split(Platform.pathSeparator).last;
    final stepIndex = entry['step_index']?.toString() ?? '${state.instructions.length}';
    final id = 'ag_${convId}_$stepIndex';

    if (state.instructions.any((i) => i.id == id)) return;

    state.instructions.add(UserInstruction(
      id: id,
      text: SecretRedactor.scrub(text),
      at: at,
      agent: 'Antigravity',
    ));
  }

  static String _extractAntigravityText(dynamic rawContent) {
    if (rawContent is! String) return '';
    var text = rawContent;

    // Extract inside <USER_REQUEST>...</USER_REQUEST> if present
    final reqMatch = RegExp(r'<USER_REQUEST>([\s\S]*?)</USER_REQUEST>').firstMatch(text);
    if (reqMatch != null) {
      return reqMatch.group(1)!.trim();
    }

    // Remove metadata and system blocks
    text = text.replaceAll(RegExp(r'<ADDITIONAL_METADATA>[\s\S]*?</ADDITIONAL_METADATA>'), '');
    text = text.replaceAll(RegExp(r'<USER_SETTINGS_CHANGE>[\s\S]*?</USER_SETTINGS_CHANGE>'), '');
    text = text.replaceAll(RegExp(r'<SYSTEM_MESSAGE>[\s\S]*?</SYSTEM_MESSAGE>'), '');
    text = text.replaceAll(RegExp(r'<user_rules>[\s\S]*?</user_rules>'), '');
    text = text.replaceAll(RegExp(r'<user_information>[\s\S]*?</user_information>'), '');
    text = text.replaceAll(RegExp(r'<guidelines>[\s\S]*?</guidelines>'), '');
    text = text.replaceAll(RegExp(r'<skills>[\s\S]*?</skills>'), '');
    text = text.replaceAll(RegExp(r'<artifacts>[\s\S]*?</artifacts>'), '');
    text = text.replaceAll(RegExp(r'<knowledge_items>[\s\S]*?</knowledge_items>'), '');

    return text.trim();
  }

  static String _extractText(dynamic message) {
    if (message is! Map) return '';
    final content = message['content'];
    if (content is String) return content.trim();
    if (content is! List) return '';

    final parts = <String>[];
    for (final block in content) {
      if (block is Map && block['type'] == 'text') {
        final text = block['text']?.toString().trim() ?? '';
        if (text.isNotEmpty) parts.add(text);
      }
    }
    return parts.join('\n').trim();
  }
}
