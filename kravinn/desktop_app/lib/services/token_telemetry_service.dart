import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

/// Reads what the AI agents on this machine have spent, and prices it.
///
/// This used to live in a Node server the user had to start themselves with
/// `npm run dev`. Nothing launched it, so anybody who installed the two apps
/// got a permanently empty Token Utilization tab. It also served plain HTTP,
/// which Android blocks in a release build — so the feature could not have
/// worked from a published app even if the server had been running.
///
/// It reads agent session logs from the user's own home directory and nothing
/// else. No request leaves the machine: the numbers are derived from files the
/// agents already wrote.
///
/// The shapes here match what the phone already renders, field for field.
class TokenTelemetryService {
  TokenTelemetryService({String? homeDirectory})
      : _home = homeDirectory ?? _defaultHome();

  final String _home;

  /// The instance the app uses.
  ///
  /// Transcripts are read incrementally from the last byte offset and each
  /// record id is claimed once, so a second instance would re-read every file
  /// from zero and keep its own duplicate of the claimed-id set. The telemetry
  /// endpoint and the project scan both go through this one.
  static final TokenTelemetryService shared = TokenTelemetryService();

  static String _defaultHome() {
    final env = Platform.environment;
    return env['USERPROFILE'] ?? env['HOME'] ?? '.';
  }

  // --- Pricing --------------------------------------------------------------
  //
  // Per million tokens. Cache writes cost more than fresh input and cache reads
  // cost far less, so the multipliers below are applied to the input rate
  // rather than each having its own column.

  static const double cacheWrite5mMultiplier = 1.25;
  static const double cacheWrite1hMultiplier = 2.0;
  static const double cacheReadMultiplier = 0.1;

  /// A run is still "active" while the agent has been heard from recently.
  static const int runActiveWindowMs = 3 * 60 * 1000;

  static const Map<String, List<double>> _pricing = {
    // model: [inputPer1M, outputPer1M]
    'claude-fable-5': [10.00, 50.00],
    'claude-mythos-5': [10.00, 50.00],
    'claude-opus-5': [5.00, 25.00],
    'claude-opus-4-8': [5.00, 25.00],
    'claude-opus-4-7': [5.00, 25.00],
    'claude-opus-4-6': [5.00, 25.00],
    'claude-opus-4-5': [5.00, 25.00],
    'claude-opus-4-1': [15.00, 75.00],
    'claude-opus-4-0': [15.00, 75.00],
    'claude-sonnet-5': [3.00, 15.00],
    'claude-sonnet-4-6': [3.00, 15.00],
    'claude-sonnet-4-5': [3.00, 15.00],
    'claude-sonnet-4-0': [3.00, 15.00],
    'claude-haiku-4-5': [1.00, 5.00],
  };

  static const Map<String, String> _displayNames = {
    'claude-fable-5': 'Claude Fable 5',
    'claude-mythos-5': 'Claude Mythos 5',
    'claude-opus-5': 'Claude Opus 5',
    'claude-opus-4-8': 'Claude Opus 4.8',
    'claude-opus-4-7': 'Claude Opus 4.7',
    'claude-opus-4-6': 'Claude Opus 4.6',
    'claude-opus-4-5': 'Claude Opus 4.5',
    'claude-opus-4-1': 'Claude Opus 4.1',
    'claude-opus-4-0': 'Claude Opus 4',
    'claude-sonnet-5': 'Claude Sonnet 5',
    'claude-sonnet-4-6': 'Claude Sonnet 4.6',
    'claude-sonnet-4-5': 'Claude Sonnet 4.5',
    'claude-sonnet-4-0': 'Claude Sonnet 4',
    'claude-haiku-4-5': 'Claude Haiku 4.5',
  };

  /// Where section labels stop splitting.
  static const int _maxSectionDepth = 3;
  static const String rootSection = 'Project root';

  /// Prices a bucket set, or reports that the model is unknown.
  ///
  /// An unpriced model contributes tokens but no cost, and marks the total as
  /// estimated rather than quietly counting as free.
  static ({double cost, bool known}) _cost(String model, _Buckets b) {
    final rate = _lookupPricing(model);
    if (rate == null) return (cost: 0, known: false);
    final input = rate[0];
    final output = rate[1];
    final cost = (b.input / 1000000) * input +
        (b.output / 1000000) * output +
        (b.write5m / 1000000) * input * cacheWrite5mMultiplier +
        (b.write1h / 1000000) * input * cacheWrite1hMultiplier +
        (b.cacheRead / 1000000) * input * cacheReadMultiplier;
    return (cost: cost, known: true);
  }

  static List<double>? _lookupPricing(String model) {
    final exact = _pricing[model];
    if (exact != null) return exact;
    // Dated snapshots such as claude-haiku-4-5-20251001 resolve to their alias.
    for (final entry in _pricing.entries) {
      if (model.startsWith('${entry.key}-')) return entry.value;
    }
    return null;
  }

  static String _displayName(String model) {
    final exact = _displayNames[model];
    if (exact != null) return exact;
    for (final entry in _displayNames.entries) {
      if (model.startsWith('${entry.key}-')) return entry.value;
    }
    return model;
  }

  // --- Project identity -----------------------------------------------------

  /// The same handle `TelemetryDto.projectKey` produces, so a phone can ask for
  /// one project's spend by the key it was already given when it paired.
  static String projectKeyForPath(String projectPath) {
    final normalised = projectPath
        .replaceAll(r'\', '/')
        .replaceAll(RegExp(r'/+$'), '')
        .toLowerCase();
    return sha256.convert(utf8.encode(normalised)).toString().substring(0, 16);
  }

  static String projectNameForPath(String projectPath) {
    final parts = projectPath
        .replaceAll(r'\', '/')
        .replaceAll(RegExp(r'/+$'), '')
        .split('/');
    final base = parts.isEmpty ? '' : parts.last;
    return base.isEmpty ? projectPath : base;
  }

  // --- Incremental state ----------------------------------------------------
  //
  // Session transcripts grow while an agent works. Re-reading them in full
  // every few seconds does not scale, so each file is read only from where the
  // last pass stopped, and a record id is claimed once so a re-read cannot
  // count the same turn twice.

  final Map<String, _FileState> _files = {};
  final Map<String, String> _recordOwner = {};
  final Map<String, _AntigravitySessionState> _agSessions = {};

  String get _claudeProjectsDir =>
      '$_home${Platform.pathSeparator}.claude${Platform.pathSeparator}projects';

  List<String> get _antigravityBrainDirs {
    final sep = Platform.pathSeparator;
    return [
      '$_home${sep}.gemini${sep}antigravity-ide${sep}brain',
      '$_home${sep}.gemini${sep}antigravity${sep}brain',
      '$_home${sep}.gemini${sep}brain',
    ];
  }

  /// Reads whatever is new and returns the summary the phone renders.
  Future<Map<String, dynamic>> summary({
    String? projectKey,
    String? projectName,
  }) async {
    _scanClaudeCode();
    _scanAntigravity();
    return _build(projectKey: projectKey, projectName: projectName);
  }

  /// The projects the local agents have actually logged work against.
  Future<List<Map<String, dynamic>>> listProjects() async {
    _scanClaudeCode();
    _scanAntigravity();
    final built = _build();
    final projects = (built['projects'] as List).cast<Map<String, dynamic>>();
    return projects;
  }

  void _scanAntigravity() {
    final seen = <String>{};
    final sep = Platform.pathSeparator;

    for (final brainPath in _antigravityBrainDirs) {
      final brainDir = Directory(brainPath);
      if (!brainDir.existsSync()) continue;

      try {
        final subDirs = brainDir.listSync().whereType<Directory>();
        for (final dir in subDirs) {
          final transcriptFile = File(
            '${dir.path}${sep}.system_generated${sep}logs${sep}transcript.jsonl',
          );
          if (!transcriptFile.existsSync()) continue;

          seen.add(transcriptFile.path);
          final sessionId = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
          _ingestAntigravity(transcriptFile, sessionId);
        }
      } catch (e) {
        debugPrint('Kravinn: cannot read Antigravity brain directory: $e');
        continue;
      }
    }

    // Forget sessions whose transcript was deleted.
    for (final path in _agSessions.keys.toList()) {
      if (!seen.contains(path)) _agSessions.remove(path);
    }
  }

  void _ingestAntigravity(File file, String sessionId) {
    FileStat stat;
    try {
      stat = file.statSync();
    } catch (_) {
      return;
    }

    var state = _agSessions[file.path];
    if (state != null && stat.size < state.offset) {
      _agSessions.remove(file.path);
      state = null;
    }

    state ??= _agSessions[file.path] = _AntigravitySessionState(
      sessionId: sessionId,
      filePath: file.path,
    );

    if (stat.size == state.offset && stat.modified == state.modified) return;
    state.modified = stat.modified;

    var chunk = '';
    if (stat.size > state.offset) {
      RandomAccessFile? handle;
      try {
        handle = file.openSync();
        handle.setPositionSync(state.offset);
        final bytes = handle.readSync(stat.size - state.offset);
        chunk = utf8.decode(bytes, allowMalformed: true);
        state.offset += bytes.length;
      } catch (e) {
        debugPrint('Kravinn: cannot read Antigravity transcript: $e');
        return;
      } finally {
        handle?.closeSync();
      }
    }

    if (chunk.isEmpty) return;

    final text = state.leftover + chunk;
    final lines = text.split('\n');
    state.leftover = lines.removeLast();

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      _consumeAntigravityLine(trimmed, state);
    }
  }

  void _consumeAntigravityLine(String line, _AntigravitySessionState state) {
    Map<String, dynamic> entry;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return;
      entry = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    state.turnCount += 1;
    final ts = _timestamp(entry['created_at'] ?? entry['timestamp']);
    if (ts != null && (state.lastActivityMs == null || ts > state.lastActivityMs!)) {
      state.lastActivityMs = ts;
    }

    final content = entry['content']?.toString() ?? '';
    if (content.isNotEmpty) {
      final modelMatch = RegExp(r'`Model Selection` from [^\n`]+ to `?([^`\n\.]+)\.?`?')
          .firstMatch(content);
      if (modelMatch != null) {
        final m = modelMatch.group(1)?.trim();
        if (m != null && m.isNotEmpty) {
          state.models.add(m);
        }
      }
    }

    if (state.projectPath == null) {
      final detected = _extractAntigravityProjectPath(entry, content);
      if (detected != null) {
        final root = _resolveProjectRoot(detected);
        state.projectPath = root;
        state.projectKey = projectKeyForPath(root);
        state.projectName = projectNameForPath(root);
      }
    }
  }

  static String? _extractAntigravityProjectPath(Map<String, dynamic> entry, String content) {
    final toolCalls = entry['tool_calls'];
    if (toolCalls is List) {
      for (final tc in toolCalls) {
        if (tc is Map && tc['args'] is Map) {
          final args = tc['args'] as Map;
          final cwd = args['Cwd']?.toString();
          if (cwd != null && cwd.isNotEmpty) return cwd;
          for (final key in const ['AbsolutePath', 'SearchPath', 'TargetFile', 'DirectoryPath']) {
            final p = args[key]?.toString();
            if (p != null && p.isNotEmpty) return p;
          }
        }
      }
    }

    if (content.isNotEmpty) {
      final activeDocMatch = RegExp(r'Active Document:\s*([^\r\n]+)').firstMatch(content);
      if (activeDocMatch != null) {
        final doc = activeDocMatch.group(1)?.replaceAll(RegExp(r'\s*\([^)]*\)$'), '').trim();
        if (doc != null && doc.isNotEmpty) return doc;
      }
      final uriMatch = RegExp(r'([a-zA-Z]:[\\/][^\r\n->]+)\s*->').firstMatch(content);
      if (uriMatch != null) {
        final uri = uriMatch.group(1)?.trim();
        if (uri != null && uri.isNotEmpty) return uri;
      }
    }
    return null;
  }

  static String _resolveProjectRoot(String pathStr) {
    var clean = pathStr.replaceAll('"', '').trim().replaceAll(r'\', '/');
    clean = clean.replaceAll(RegExp(r'/+$'), '');

    if (clean.contains('.') && !clean.endsWith('/') && clean.lastIndexOf('.') > clean.lastIndexOf('/')) {
      final lastSlash = clean.lastIndexOf('/');
      if (lastSlash != -1) clean = clean.substring(0, lastSlash);
    }

    for (final sub in const ['/lib', '/test', '/src', '/bin', '/web', '/packages', '/assets']) {
      if (clean.toLowerCase().endsWith(sub)) {
        clean = clean.substring(0, clean.length - sub.length);
        break;
      }
    }

    Directory current = Directory(clean);
    try {
      if (FileSystemEntity.isFileSync(clean)) {
        current = File(clean).parent;
      }
    } catch (_) {}

    Directory? bestRoot;
    if (current.existsSync()) {
      var cursor = current;
      for (var i = 0; i < 10; i++) {
        try {
          final git = Directory('${cursor.path}${Platform.pathSeparator}.git');
          final kravinn = Directory('${cursor.path}${Platform.pathSeparator}.kravinn');
          if (git.existsSync() || kravinn.existsSync()) {
            bestRoot = cursor;
            break;
          }
        } catch (_) {}
        if (cursor.parent.path == cursor.path) break;
        cursor = cursor.parent;
      }
    }

    final chosen = bestRoot ?? current;
    return chosen.path.replaceAll(r'\', '/');
  }

  void _scanClaudeCode() {
    final root = Directory(_claudeProjectsDir);
    if (!root.existsSync()) return;

    final seen = <String>{};
    try {
      for (final dir in root.listSync().whereType<Directory>()) {
        List<File> files;
        try {
          files = dir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.jsonl'))
              .toList();
        } catch (_) {
          continue;
        }

        for (final file in files) {
          seen.add(file.path);
          final sessionId =
              file.uri.pathSegments.last.replaceAll(RegExp(r'\.jsonl$'), '');
          _ingest(file, sessionId);
        }
      }
    } catch (e) {
      debugPrint('Kravinn: cannot read the Claude Code projects directory: $e');
      return;
    }

    // Forget sessions whose transcript was deleted.
    for (final path in _files.keys.toList()) {
      if (!seen.contains(path)) _release(path);
    }
  }

  void _ingest(File file, String sessionId) {
    FileStat stat;
    try {
      stat = file.statSync();
    } catch (_) {
      return;
    }

    var state = _files[file.path];

    // A file that shrank was rewritten: drop what was derived from it.
    if (state != null && stat.size < state.offset) {
      _release(file.path);
      state = null;
    }

    state ??= _files[file.path] = _FileState();

    if (stat.size == state.offset && stat.modified == state.modified) return;
    state.modified = stat.modified;

    var chunk = '';
    if (stat.size > state.offset) {
      RandomAccessFile? handle;
      try {
        handle = file.openSync();
        handle.setPositionSync(state.offset);
        final bytes = handle.readSync(stat.size - state.offset);
        chunk = utf8.decode(bytes, allowMalformed: true);
        state.offset += bytes.length;
      } catch (e) {
        debugPrint('Kravinn: cannot read ${file.uri.pathSegments.last}: $e');
        return;
      } finally {
        handle?.closeSync();
      }
    }

    if (chunk.isEmpty) return;

    // A chunk can end mid-line; the remainder waits for the next pass.
    final text = state.leftover + chunk;
    final lines = text.split('\n');
    state.leftover = lines.removeLast();

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      _consumeLine(trimmed, file.path, sessionId, state);
    }
  }

  void _consumeLine(
    String line,
    String filePath,
    String sessionId,
    _FileState state,
  ) {
    Map<String, dynamic> entry;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return;
      entry = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    // The session's own root, taken from the first cwd the transcript records.
    // Later records report wherever the agent's shell walked to, which is a
    // subfolder of the same project rather than a different one.
    final cwd = entry['cwd']?.toString() ?? '';
    if (cwd.isEmpty) return;
    state.projectPath ??= cwd;
    final projectPath = state.projectPath!;
    final key = projectKeyForPath(projectPath);

    // A prompt a person typed. Tool results arrive as user-role records too but
    // carry no human origin, and only this marks the start of a run.
    final origin = entry['origin'];
    if (entry['type'] == 'user' &&
        origin is Map &&
        origin['kind'] == 'human') {
      final ts = _timestamp(entry['timestamp']);
      final id = 'prompt:${entry['uuid'] ?? entry['promptId'] ?? ''}';
      if (ts == null || id == 'prompt:') return;
      if (!_claim(id, filePath, state)) return;
      state.prompts.add(_Prompt(ts, key));
      return;
    }

    final message = entry['message'];
    if (message is! Map || message['role'] != 'assistant') return;

    final usage = message['usage'];
    if (usage is! Map) return;

    final model = message['model']?.toString() ?? '';
    // Locally generated placeholder turns carry a synthetic model and no spend.
    if (model.isEmpty || model == '<synthetic>') return;

    final messageId =
        (message['id'] ?? entry['requestId'] ?? entry['uuid'])?.toString();
    if (messageId == null || messageId.isEmpty) return;
    if (!_claim(messageId, filePath, state)) return;

    final creation = usage['cache_creation'];
    final write1h = _num(creation is Map
        ? creation['ephemeral_1h_input_tokens']
        : null);
    final write5mReported = _num(creation is Map
        ? creation['ephemeral_5m_input_tokens']
        : null);
    final totalWrite = _num(usage['cache_creation_input_tokens']);
    // Fall back to the aggregate only when the per-TTL split is absent.
    final write5m = write5mReported != 0
        ? write5mReported
        : (totalWrite - write1h).clamp(0, totalWrite).toInt();

    final buckets = _Buckets(
      input: _num(usage['input_tokens']),
      output: _num(usage['output_tokens']),
      write5m: write5m,
      write1h: write1h,
      cacheRead: _num(usage['cache_read_input_tokens']),
    );
    if (buckets.isZero) return;

    state.turns.add(_Turn(
      tsMs: _timestamp(entry['timestamp']) ?? 0,
      agent: 'claude_code',
      sessionId: sessionId,
      projectKey: key,
      projectName: projectNameForPath(projectPath),
      model: model,
      buckets: buckets,
      sectionSegments:
          _sectionSegments(projectPath, message['content'], cwd),
    ));
  }

  /// Claims a record id, so the same turn is only ever counted once.
  ///
  /// Refuses an id that has been claimed at all, not merely one claimed by a
  /// different transcript. Claude Code replays earlier history into a resumed
  /// or branched session, so the same assistant message appears many times —
  /// 1,704 repeats against 2,024 unique messages on the machine this was
  /// written on. Allowing a repeat within one file counted most spend twice.
  ///
  /// The owner is still recorded so that deleting a transcript can release the
  /// ids it introduced.
  bool _claim(String id, String filePath, _FileState state) {
    if (_recordOwner.containsKey(id)) return false;
    _recordOwner[id] = filePath;
    state.ownedIds.add(id);
    return true;
  }

  void _release(String filePath) {
    final state = _files.remove(filePath);
    if (state == null) return;
    for (final id in state.ownedIds) {
      if (_recordOwner[id] == filePath) _recordOwner.remove(id);
    }
  }

  // --- Section attribution --------------------------------------------------

  static const Set<String> _filePathKeys = {
    'file_path',
    'notebook_path',
    'path',
  };

  static String _normalise(String value) =>
      value.replaceAll(r'\', '/').replaceAll(RegExp(r'/+$'), '');

  /// The part of [target] inside [root], as segments, or null when outside it.
  static List<String>? _segmentsUnderRoot(String root, String target) {
    final r = _normalise(root).toLowerCase();
    final t = _normalise(target);
    final tl = t.toLowerCase();

    if (tl == r) return const [];
    if (!tl.startsWith('$r/')) return null;
    return t
        .substring(r.length + 1)
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
  }

  /// Which part of the project a turn worked on.
  ///
  /// The files its tool calls named, and failing that the directory its shell
  /// was in — which every record carries, so no turn goes unattributed. A turn
  /// that touched several places is charged whole to the one it touched most,
  /// rather than split by a ratio the logs never recorded.
  static List<String> _sectionSegments(
    String projectPath,
    Object? content,
    String cwd,
  ) {
    final tally = <String, ({List<String> segments, int count})>{};

    if (content is List) {
      for (final block in content) {
        if (block is! Map) continue;
        if (block['type'] != 'tool_use') continue;
        final input = block['input'];
        if (input is! Map) continue;

        for (final entry in input.entries) {
          if (!_filePathKeys.contains(entry.key)) continue;
          final value = entry.value;
          if (value is! String || value.isEmpty) continue;

          final segments = _segmentsUnderRoot(projectPath, value);
          if (segments == null) continue;

          // A file names the directory holding it, not the file itself.
          final dirSegments =
              segments.isEmpty ? <String>[] : segments.sublist(0, segments.length - 1);
          final label = dirSegments.join('/');
          final seen = tally[label];
          tally[label] = seen == null
              ? (segments: dirSegments, count: 1)
              : (segments: seen.segments, count: seen.count + 1);
        }
      }
    }

    ({List<String> segments, int count})? best;
    for (final entry in tally.values) {
      if (best == null || entry.count > best.count) best = entry;
    }
    if (best != null) return best.segments;

    return _segmentsUnderRoot(projectPath, cwd) ?? const [];
  }

  /// How deep to cut a path before it becomes a section label.
  ///
  /// A repo laid out as src/, test/, docs/ separates at the first segment. One
  /// that keeps everything under a single folder would collapse into one
  /// meaningless bucket there, so the cut moves deeper until the parts come
  /// apart.
  static int _sectionDepth(List<_Turn> turns) {
    for (var depth = 1; depth < _maxSectionDepth; depth++) {
      final labels = <String>{};
      for (final turn in turns) {
        if (turn.sectionSegments.isEmpty) continue;
        labels.add(turn.sectionSegments.take(depth).join('/'));
      }
      if (labels.length >= 2) return depth;
    }
    return _maxSectionDepth;
  }

  static String _sectionLabel(List<String> segments, int depth) {
    if (segments.isEmpty) return rootSection;
    return segments.take(depth).join('/');
  }

  // --- Assembly -------------------------------------------------------------

  Map<String, dynamic> _build({String? projectKey, String? projectName}) {
    final allTurns = <_Turn>[];
    final allPrompts = <_Prompt>[];
    for (final state in _files.values) {
      allTurns.addAll(state.turns);
      allPrompts.addAll(state.prompts);
    }

    // The project index is built from everything, so the phone can list other
    // projects even while scoped to one.
    final index = _projectIndex(allTurns, _agSessions.values.toList());

    final wantedKey = (projectKey != null && projectKey.isNotEmpty)
        ? projectKey
        : null;
    final wantedName = (projectName != null &&
            projectName.trim().isNotEmpty &&
            projectName.toUpperCase() != 'ALL')
        ? projectName.trim().toLowerCase()
        : null;

    final turns = allTurns.where((t) {
      if (wantedKey != null) return t.projectKey == wantedKey;
      if (wantedName != null) return t.projectName.toLowerCase() == wantedName;
      return true;
    }).toList()
      ..sort((a, b) => a.tsMs.compareTo(b.tsMs));

    final scopedAg = _agSessions.values.where((ag) {
      if (ag.projectPath == null) return false;
      if (wantedKey != null) return ag.projectKey == wantedKey;
      if (wantedName != null) {
        return ag.projectName?.toLowerCase() == wantedName;
      }
      return true;
    }).toList();

    final totals = _Totals();
    final byModel = <String, _Totals>{};
    final byAgent = <String, _Totals>{};
    final byProject = <String, _Totals>{};
    final bySection = <String, _Totals>{};
    final sessions = <String>{};
    final agents = <String>{};
    final modelsByAgent = <String, Set<String>>{};
    final sessionsByAgent = <String, Set<String>>{};
    final sessionsByProject = <String, Set<String>>{};
    int? lastActivityMs;

    final depth = _sectionDepth(turns);

    for (final turn in turns) {
      final cost = _cost(turn.model, turn.buckets);

      totals.add(turn.buckets, cost);
      (byModel[turn.model] ??= _Totals()).add(turn.buckets, cost);
      (byAgent[turn.agent] ??= _Totals()).add(turn.buckets, cost);
      (byProject[turn.projectKey] ??= _Totals()).add(turn.buckets, cost);
      (bySection[_sectionLabel(turn.sectionSegments, depth)] ??= _Totals())
          .add(turn.buckets, cost);

      sessions.add('${turn.agent}:${turn.sessionId}');
      agents.add(turn.agent);
      (modelsByAgent[turn.agent] ??= {}).add(turn.model);
      (sessionsByAgent[turn.agent] ??= {}).add(turn.sessionId);
      (sessionsByProject[turn.projectKey] ??= {}).add(turn.sessionId);

      if (lastActivityMs == null || turn.tsMs > lastActivityMs) {
        lastActivityMs = turn.tsMs;
      }
      (bySection[_sectionLabel(turn.sectionSegments, depth)])!.bumpTurn(turn.tsMs);
      (byProject[turn.projectKey])!.bumpTurn(turn.tsMs);
    }

    // Names for the projects that appear in the breakdown.
    final projectNames = <String, String>{};
    for (final turn in turns) {
      projectNames[turn.projectKey] = turn.projectName;
    }

    // Worked out before the map literal rather than inside it: nested inside,
    // this was an unreadable expression and `? projectNames[...]` also parses
    // as a conditional followed by a list literal.
    String? scopeName;
    if (wantedKey != null) {
      scopeName = projectNames[wantedKey];
      if (scopeName == null) {
        for (final entry in index) {
          if (entry['projectKey'] == wantedKey) {
            scopeName = entry['projectName']?.toString();
            break;
          }
        }
      }
    } else if (projectName != null && projectName.trim().isNotEmpty) {
      scopeName = projectName.trim();
    }

    final claudeProjects = <String, dynamic>{};
    for (final entry in byProject.entries) {
      claudeProjects[entry.key] = {
        'project': projectNames[entry.key] ?? entry.key,
        'projectKey': entry.key,
        'sessionCount': sessionsByProject[entry.key]?.length ?? 0,
        'totalTokens': entry.value.toJson()['totalTokens'],
        'estimatedCostUsd': entry.value.toJson()['estimatedCostUsd'],
        'lastActivity': _iso(entry.value.lastActivityMs),
      };
    }

    final agentMap = <String, Map<String, dynamic>>{
      for (final entry in byAgent.entries)
        entry.key: {
          ...entry.value.toJson(),
          'agent': entry.key,
          'displayName': entry.key == 'claude_code' ? 'Claude Code' : entry.key,
          'sessionCount': sessionsByAgent[entry.key]?.length ?? 0,
          'models': (modelsByAgent[entry.key] ?? <String>{}).toList()..sort(),
          'logSource': r'~/.claude/projects/*/*.jsonl',
          'tokenReportingSupported': true,
          'projects': claudeProjects,
        },
    };

    if (scopedAg.isNotEmpty) {
      final agProjects = <String, Map<String, dynamic>>{};
      for (final ag in scopedAg) {
        final key = ag.projectKey!;
        final existing = agProjects[key];
        final count = (existing?['sessionCount'] as int? ?? 0) + 1;
        final existingMs = existing?['lastActivityMs'] as int?;
        final lastMs = (existingMs == null || (ag.lastActivityMs != null && ag.lastActivityMs! > existingMs))
            ? ag.lastActivityMs
            : existingMs;

        agProjects[key] = {
          'project': ag.projectName ?? key,
          'projectKey': key,
          'sessionCount': count,
          'totalTokens': 0,
          'estimatedCostUsd': 0.0,
          'lastActivity': _iso(lastMs),
          'lastActivityMs': lastMs,
        };
      }

      final allAgModels = <String>{};
      for (final ag in scopedAg) {
        allAgModels.addAll(ag.models.isEmpty ? {'Antigravity Agent'} : ag.models);
      }

      agentMap['antigravity'] = {
        'inputTokens': 0,
        'outputTokens': 0,
        'cacheWrite5mTokens': 0,
        'cacheWrite1hTokens': 0,
        'cacheReadTokens': 0,
        'promptTokens': 0,
        'completionTokens': 0,
        'cachedTokens': 0,
        'totalTokens': 0,
        'estimatedCostUsd': 0.0,
        'pricingKnown': true,
        'agent': 'antigravity',
        'displayName': 'Google Antigravity',
        'sessionCount': scopedAg.length,
        'models': allAgModels.toList()..sort(),
        'logSource': r'~/.gemini/antigravity-ide/brain/*/.system_generated/logs/transcript.jsonl',
        'tokenReportingSupported': false,
        'projects': {
          for (final entry in agProjects.entries)
            entry.key: {
              'project': entry.value['project'],
              'projectKey': entry.value['projectKey'],
              'sessionCount': entry.value['sessionCount'],
              'totalTokens': 0,
              'estimatedCostUsd': 0.0,
              'lastActivity': entry.value['lastActivity'],
            }
        },
      };

      agents.add('antigravity');
      for (final ag in scopedAg) {
        sessions.add('antigravity:${ag.sessionId}');
        if (ag.lastActivityMs != null &&
            (lastActivityMs == null || ag.lastActivityMs! > lastActivityMs)) {
          lastActivityMs = ag.lastActivityMs;
        }
      }
    }

    return {
      ...totals.toJson(),
      'scope': {
        'projectKey': wantedKey,
        'projectName': scopeName,
      },
      'currentRun': _currentRun(turns, allPrompts, wantedKey),
      'bySection': {
        for (final entry in bySection.entries)
          entry.key: {
            ...entry.value.toJson(),
            'section': entry.key,
            'turnCount': entry.value.turnCount,
            'lastActivity': _iso(entry.value.lastActivityMs),
          },
      },
      'byModel': {
        for (final entry in byModel.entries)
          entry.key: {
            ...entry.value.toJson(),
            'model': entry.key,
            'displayName': _displayName(entry.key),
          },
      },
      'byAgent': agentMap,
      'byProject': {
        for (final entry in byProject.entries)
          entry.key: {
            ...entry.value.toJson(),
            'project': projectNames[entry.key] ?? entry.key,
            'projectKey': entry.key,
            'sessionCount': sessionsByProject[entry.key]?.length ?? 0,
            'lastActivity': _iso(entry.value.lastActivityMs),
          },
      },
      'projects': index,
      'sessionCount': sessions.length,
      'activeAgents': agents.toList()..sort(),
      'lastActivity': _iso(lastActivityMs),
      'lastUpdated': DateTime.now().toUtc().toIso8601String(),
    };
  }

  List<Map<String, dynamic>> _projectIndex(
    List<_Turn> turns,
    List<_AntigravitySessionState> agSessions,
  ) {
    final totals = <String, _Totals>{};
    final names = <String, String>{};
    final sessions = <String, Set<String>>{};
    final agents = <String, Set<String>>{};

    for (final turn in turns) {
      final t = totals[turn.projectKey] ??= _Totals();
      t.add(turn.buckets, _cost(turn.model, turn.buckets));
      t.bumpTurn(turn.tsMs);
      names[turn.projectKey] = turn.projectName;
      (sessions[turn.projectKey] ??= {}).add(turn.sessionId);
      (agents[turn.projectKey] ??= {}).add(turn.agent);
    }

    for (final ag in agSessions) {
      if (ag.projectKey == null) continue;
      final t = totals[ag.projectKey!] ??= _Totals();
      if (ag.lastActivityMs != null &&
          (t.lastActivityMs == null || ag.lastActivityMs! > t.lastActivityMs!)) {
        t.lastActivityMs = ag.lastActivityMs;
      }
      names[ag.projectKey!] ??= (ag.projectName ?? ag.projectKey!);
      (sessions[ag.projectKey!] ??= {}).add(ag.sessionId);
      (agents[ag.projectKey!] ??= {}).add('antigravity');
    }

    final out = totals.entries.map((entry) {
      final json = entry.value.toJson();
      return {
        'projectKey': entry.key,
        'projectName': names[entry.key] ?? entry.key,
        'sessionCount': sessions[entry.key]?.length ?? 0,
        'totalTokens': json['totalTokens'],
        'estimatedCostUsd': json['estimatedCostUsd'],
        'lastActivity': _iso(entry.value.lastActivityMs),
        'agents': (agents[entry.key] ?? <String>{}).toList()..sort(),
      };
    }).toList();

    out.sort((a, b) =>
        (b['totalTokens'] as int).compareTo(a['totalTokens'] as int));
    return out;
  }

  /// Everything spent since the most recent human prompt.
  ///
  /// The prompt is the run boundary, so this counts exactly the work the
  /// current instruction set off, and keeps climbing while the agent works.
  Map<String, dynamic>? _currentRun(
    List<_Turn> turns,
    List<_Prompt> prompts,
    String? projectKey,
  ) {
    final relevant = projectKey == null
        ? prompts
        : prompts.where((p) => p.projectKey == projectKey).toList();
    if (relevant.isEmpty || turns.isEmpty) return null;

    final startedMs =
        relevant.map((p) => p.tsMs).reduce((a, b) => a > b ? a : b);
    final inRun = turns.where((t) => t.tsMs >= startedMs).toList();
    if (inRun.isEmpty) return null;

    final totals = _Totals();
    final models = <String>{};
    int? lastMs;
    for (final turn in inRun) {
      totals.add(turn.buckets, _cost(turn.model, turn.buckets));
      models.add(turn.model);
      if (lastMs == null || turn.tsMs > lastMs) lastMs = turn.tsMs;
    }

    final sinceLast =
        lastMs == null ? null : DateTime.now().millisecondsSinceEpoch - lastMs;

    return {
      ...totals.toJson(),
      'startedAt': _iso(startedMs),
      'lastActivity': _iso(lastMs),
      'isActive':
          sinceLast != null && sinceLast >= 0 && sinceLast <= runActiveWindowMs,
      'elapsedMs': (lastMs ?? startedMs) - startedMs,
      'models': models.toList()..sort(),
      'turnCount': inRun.length,
    };
  }

  static int _num(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static int? _timestamp(Object? value) {
    if (value is! String) return null;
    final parsed = DateTime.tryParse(value);
    return parsed?.millisecondsSinceEpoch;
  }

  static String? _iso(int? ms) => ms == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true)
          .toIso8601String();
}

/// Token counts as the provider reports them.
class _Buckets {
  final int input;
  final int output;
  final int write5m;
  final int write1h;
  final int cacheRead;

  const _Buckets({
    this.input = 0,
    this.output = 0,
    this.write5m = 0,
    this.write1h = 0,
    this.cacheRead = 0,
  });

  bool get isZero =>
      input == 0 && output == 0 && write5m == 0 && write1h == 0 && cacheRead == 0;
}

/// A running total, in the shape the phone reads.
class _Totals {
  int input = 0;
  int output = 0;
  int write5m = 0;
  int write1h = 0;
  int cacheRead = 0;
  double cost = 0;
  bool pricingKnown = true;
  int turnCount = 0;
  int? lastActivityMs;

  void add(_Buckets b, ({double cost, bool known}) priced) {
    input += b.input;
    output += b.output;
    write5m += b.write5m;
    write1h += b.write1h;
    cacheRead += b.cacheRead;
    cost += priced.cost;
    // One unpriced model makes the whole total an estimate; saying so is more
    // useful than a number that silently treats it as free.
    if (!priced.known) pricingKnown = false;
  }

  void bumpTurn(int tsMs) {
    turnCount += 1;
    if (lastActivityMs == null || tsMs > lastActivityMs!) lastActivityMs = tsMs;
  }

  Map<String, dynamic> toJson() {
    final prompt = input + write5m + write1h;
    return {
      'inputTokens': input,
      'outputTokens': output,
      'cacheWrite5mTokens': write5m,
      'cacheWrite1hTokens': write1h,
      'cacheReadTokens': cacheRead,
      'promptTokens': prompt,
      'completionTokens': output,
      'cachedTokens': cacheRead,
      'totalTokens': prompt + output,
      'estimatedCostUsd': double.parse(cost.toStringAsFixed(6)),
      'pricingKnown': pricingKnown,
    };
  }
}

class _Turn {
  final int tsMs;
  final String agent;
  final String sessionId;
  final String projectKey;
  final String projectName;
  final String model;
  final _Buckets buckets;
  final List<String> sectionSegments;

  const _Turn({
    required this.tsMs,
    required this.agent,
    required this.sessionId,
    required this.projectKey,
    required this.projectName,
    required this.model,
    required this.buckets,
    required this.sectionSegments,
  });
}

class _Prompt {
  final int tsMs;
  final String projectKey;
  const _Prompt(this.tsMs, this.projectKey);
}

/// Where reading of one transcript stopped, and what came out of it.
class _FileState {
  int offset = 0;
  DateTime? modified;
  String leftover = '';
  String? projectPath;
  final Set<String> ownedIds = {};
  final List<_Turn> turns = [];
  final List<_Prompt> prompts = [];
}

/// Tracks Antigravity session state read incrementally from brain transcript logs.
class _AntigravitySessionState {
  final String sessionId;
  final String filePath;
  int offset = 0;
  DateTime? modified;
  String leftover = '';
  String? projectPath;
  String? projectKey;
  String? projectName;
  final Set<String> models = {};
  int? lastActivityMs;
  int turnCount = 0;

  _AntigravitySessionState({
    required this.sessionId,
    required this.filePath,
  });
}

