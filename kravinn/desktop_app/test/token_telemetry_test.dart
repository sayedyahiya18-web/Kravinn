import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/token_telemetry_service.dart';

/// A synthetic home directory holding Claude Code transcripts.
class _Home {
  _Home() : dir = Directory.systemTemp.createTempSync('kravinn-telemetry');

  final Directory dir;

  String get path => dir.path;

  /// Writes one session transcript under a project folder.
  void session(String projectFolder, String sessionId, List<Map<String, dynamic>> records) {
    final target = Directory(
      '${dir.path}${Platform.pathSeparator}.claude'
      '${Platform.pathSeparator}projects'
      '${Platform.pathSeparator}$projectFolder',
    )..createSync(recursive: true);

    File('${target.path}${Platform.pathSeparator}$sessionId.jsonl')
        .writeAsStringSync(records.map(jsonEncode).join('\n') + '\n');
  }

  /// Writes one Antigravity session transcript under a brain conversation folder.
  void antigravitySession(String convId, List<Map<String, dynamic>> records) {
    final target = Directory(
      '${dir.path}${Platform.pathSeparator}.gemini'
      '${Platform.pathSeparator}antigravity-ide'
      '${Platform.pathSeparator}brain'
      '${Platform.pathSeparator}$convId'
      '${Platform.pathSeparator}.system_generated'
      '${Platform.pathSeparator}logs',
    )..createSync(recursive: true);

    File('${target.path}${Platform.pathSeparator}transcript.jsonl')
        .writeAsStringSync(records.map(jsonEncode).join('\n') + '\n');
  }

  void dispose() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

/// One assistant turn as Claude Code records it.
Map<String, dynamic> turn({
  required String id,
  required String cwd,
  String model = 'claude-opus-5',
  int input = 0,
  int output = 0,
  int write1h = 0,
  int cacheRead = 0,
  String timestamp = '2026-08-31T10:00:00.000Z',
  List<Map<String, dynamic>>? content,
}) =>
    {
      'type': 'assistant',
      'cwd': cwd,
      'timestamp': timestamp,
      'message': {
        'id': id,
        'role': 'assistant',
        'model': model,
        'content': content ?? const [],
        'usage': {
          'input_tokens': input,
          'output_tokens': output,
          'cache_creation': {'ephemeral_1h_input_tokens': write1h},
          'cache_read_input_tokens': cacheRead,
        },
      },
    };

Map<String, dynamic> humanPrompt({
  required String uuid,
  required String cwd,
  String timestamp = '2026-08-31T10:00:00.000Z',
}) =>
    {
      'type': 'user',
      'cwd': cwd,
      'uuid': uuid,
      'timestamp': timestamp,
      'origin': {'kind': 'human'},
    };

void main() {
  late _Home home;

  setUp(() => home = _Home());
  tearDown(() => home.dispose());

  TokenTelemetryService service() =>
      TokenTelemetryService(homeDirectory: home.path);

  test('a replayed message is counted once, not once per appearance', () async {
    // The bug this exists for. Claude Code replays earlier history into a
    // resumed or branched session, so the same assistant message appears in
    // several transcripts and often more than once within one. On the machine
    // this was written on that was 1,704 repeats against 2,024 unique
    // messages, and counting them all reported more than double the real spend.
    const cwd = r'E:\work\alpha';
    final t = turn(id: 'msg-1', cwd: cwd, output: 1000);

    // Twice in one file, and again in a second file.
    home.session('alpha', 'session-a', [t, t]);
    home.session('alpha', 'session-b', [t]);

    final summary = await service().summary();
    expect(summary['outputTokens'], 1000,
        reason: 'the same message was counted more than once');
  });

  test('distinct messages all count', () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      turn(id: 'msg-1', cwd: cwd, output: 100),
      turn(id: 'msg-2', cwd: cwd, output: 200),
      turn(id: 'msg-3', cwd: cwd, output: 300),
    ]);

    final summary = await service().summary();
    expect(summary['outputTokens'], 600);
  });

  test('buckets and totals are derived the way the phone expects', () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      turn(id: 'm', cwd: cwd, input: 10, output: 20, write1h: 30, cacheRead: 40),
    ]);

    final s = await service().summary();
    expect(s['inputTokens'], 10);
    expect(s['outputTokens'], 20);
    expect(s['cacheWrite1hTokens'], 30);
    expect(s['cacheReadTokens'], 40);
    // Prompt tokens are the uncached input actually processed: fresh input plus
    // cache writes. Cache reads are counted separately and are not in the total.
    expect(s['promptTokens'], 40);
    expect(s['completionTokens'], 20);
    expect(s['cachedTokens'], 40);
    expect(s['totalTokens'], 60);
  });

  test('cost uses the model rate, with cache writes and reads weighted', () async {
    const cwd = r'E:\work\alpha';
    // claude-opus-5 is $5/M input, $25/M output.
    home.session('alpha', 'session-a', [
      turn(
        id: 'm',
        cwd: cwd,
        model: 'claude-opus-5',
        input: 1000000,
        output: 1000000,
        write1h: 1000000,
        cacheRead: 1000000,
      ),
    ]);

    final s = await service().summary();
    // 5 (input) + 25 (output) + 5*2.0 (1h write) + 5*0.1 (read) = 40.5
    expect(s['estimatedCostUsd'], closeTo(40.5, 0.0001));
    expect(s['pricingKnown'], isTrue);
  });

  test('a dated model snapshot resolves to its rate', () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      turn(id: 'm', cwd: cwd, model: 'claude-haiku-4-5-20251001', input: 1000000),
    ]);

    final s = await service().summary();
    expect(s['estimatedCostUsd'], closeTo(1.0, 0.0001));
    expect(s['pricingKnown'], isTrue);
  });

  test('an unknown model contributes tokens but flags the cost as estimated',
      () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      turn(id: 'm', cwd: cwd, model: 'some-other-model', output: 500),
    ]);

    final s = await service().summary();
    expect(s['outputTokens'], 500);
    expect(s['estimatedCostUsd'], 0);
    expect(s['pricingKnown'], isFalse,
        reason: 'an unpriced model must not be reported as free');
  });

  test('synthetic and usage-less turns are ignored', () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      turn(id: 'real', cwd: cwd, output: 100),
      turn(id: 'fake', cwd: cwd, model: '<synthetic>', output: 999999),
      {'type': 'assistant', 'cwd': cwd, 'message': {'role': 'assistant'}},
      {'type': 'user', 'cwd': cwd, 'message': {'role': 'user'}},
      'not json at all',
    ].map((e) => e is Map<String, dynamic> ? e : {'raw': e}).toList());

    final s = await service().summary();
    expect(s['outputTokens'], 100);
  });

  test('spend is attributed to the project the session ran in', () async {
    home.session('alpha', 'session-a',
        [turn(id: 'a', cwd: r'E:\work\alpha', output: 100)]);
    home.session('beta', 'session-b',
        [turn(id: 'b', cwd: r'E:\work\beta', output: 400)]);

    final all = await service().summary();
    expect(all['outputTokens'], 500);
    expect((all['projects'] as List).length, 2);

    // Scoped the way the phone asks, by the key it was given when it paired.
    final key = TokenTelemetryService.projectKeyForPath(r'E:\work\beta');
    final scoped = await service().summary(projectKey: key);
    expect(scoped['outputTokens'], 400);
    expect((scoped['scope'] as Map)['projectName'], 'beta');
  });

  test('the project key matches the one the desktop hands to a device', () async {
    // The phone asks for one project's spend using the key it received when it
    // paired, so these two must be the same function.
    expect(
      TokenTelemetryService.projectKeyForPath(r'E:\Work\Alpha\'),
      TokenTelemetryService.projectKeyForPath('e:/work/alpha'),
      reason: 'the key must ignore case, separators and a trailing slash',
    );
  });

  test('a turn is charged to the folder its tool calls touched', () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      turn(id: 'a', cwd: cwd, output: 100, content: [
        {
          'type': 'tool_use',
          'input': {'file_path': r'E:\work\alpha\lib\main.dart'},
        },
      ]),
      turn(id: 'b', cwd: cwd, output: 200, content: [
        {
          'type': 'tool_use',
          'input': {'file_path': r'E:\work\alpha\test\a_test.dart'},
        },
      ]),
    ]);

    final s = await service().summary();
    final sections = s['bySection'] as Map;
    expect(sections.keys.toSet(), {'lib', 'test'});
    expect((sections['lib'] as Map)['outputTokens'], 100);
    expect((sections['test'] as Map)['outputTokens'], 200);
  });

  test('a turn that touched nothing is charged to the working directory',
      () async {
    home.session('alpha', 'session-a', [
      turn(id: 'a', cwd: r'E:\work\alpha', output: 100),
    ]);

    final s = await service().summary();
    expect((s['bySection'] as Map).keys.single, TokenTelemetryService.rootSection);
  });

  test('the current run starts at the most recent human prompt', () async {
    const cwd = r'E:\work\alpha';
    home.session('alpha', 'session-a', [
      humanPrompt(uuid: 'p1', cwd: cwd, timestamp: '2026-08-31T10:00:00.000Z'),
      turn(id: 'a', cwd: cwd, output: 100, timestamp: '2026-08-31T10:00:10.000Z'),
      humanPrompt(uuid: 'p2', cwd: cwd, timestamp: '2026-08-31T11:00:00.000Z'),
      turn(id: 'b', cwd: cwd, output: 250, timestamp: '2026-08-31T11:00:10.000Z'),
      turn(id: 'c', cwd: cwd, output: 250, timestamp: '2026-08-31T11:00:20.000Z'),
    ]);

    final s = await service().summary();
    final run = s['currentRun'] as Map;
    // Only the work the latest prompt set off.
    expect(run['outputTokens'], 500);
    expect(run['turnCount'], 2);
    expect(run['startedAt'], '2026-08-31T11:00:00.000Z');
  });

  test('appended lines are picked up without recounting the old ones', () async {
    // The transcript grows while an agent works, so it is read from where the
    // last pass stopped. Re-reading it whole would be slow; re-counting it
    // would be wrong.
    const cwd = r'E:\work\alpha';
    final dir = '${home.path}${Platform.pathSeparator}.claude'
        '${Platform.pathSeparator}projects${Platform.pathSeparator}alpha';
    Directory(dir).createSync(recursive: true);
    final file = File('$dir${Platform.pathSeparator}session-a.jsonl');

    file.writeAsStringSync(
        '${jsonEncode(turn(id: 'a', cwd: cwd, output: 100))}\n');

    final svc = service();
    expect((await svc.summary())['outputTokens'], 100);

    file.writeAsStringSync(
      '${jsonEncode(turn(id: 'b', cwd: cwd, output: 200))}\n',
      mode: FileMode.append,
    );

    expect((await svc.summary())['outputTokens'], 300);
    // And again with nothing new.
    expect((await svc.summary())['outputTokens'], 300);
  });

  test('an empty machine reports zeros rather than failing', () async {
    final s = await service().summary();
    expect(s['totalTokens'], 0);
    expect(s['sessionCount'], 0);
    expect(s['projects'], isEmpty);
    expect(s['currentRun'], isNull);
  });

  test('Antigravity sessions are discovered and reported with tokenReportingSupported false', () async {
    home.antigravitySession('ag-conv-1', [
      {
        'step_index': 0,
        'source': 'USER_EXPLICIT',
        'type': 'USER_INPUT',
        'created_at': '2026-08-31T10:00:00Z',
        'content': '<USER_REQUEST>\ncheck the files\n</USER_REQUEST>\nActive Document: E:\\work\\alpha\\lib\\main.dart',
      },
      {
        'step_index': 1,
        'source': 'MODEL',
        'type': 'PLANNER_RESPONSE',
        'created_at': '2026-08-31T10:00:05Z',
        'tool_calls': [
          {
            'name': 'view_file',
            'args': {'AbsolutePath': r'E:\work\alpha\lib\main.dart'},
          }
        ],
      },
    ]);

    final s = await service().summary();
    expect(s['activeAgents'], contains('antigravity'));
    expect(s['sessionCount'], 1);
    expect(s['totalTokens'], 0);
    expect(s['estimatedCostUsd'], 0.0);

    final byAgent = s['byAgent'] as Map;
    expect(byAgent.containsKey('antigravity'), isTrue);
    final ag = byAgent['antigravity'] as Map;
    expect(ag['displayName'], 'Google Antigravity');
    expect(ag['tokenReportingSupported'], isFalse);
    expect(ag['sessionCount'], 1);
    expect(ag['totalTokens'], 0);
    expect(ag['estimatedCostUsd'], 0.0);
    expect(ag['projects'], isNotEmpty);
  });

  test('Antigravity and Claude Code sessions live together without colliding', () async {
    const project = r'E:\work\alpha';
    home.session('alpha', 'session-claude', [
      turn(id: 'm1', cwd: project, output: 500),
    ]);
    home.antigravitySession('ag-conv-2', [
      {
        'step_index': 0,
        'source': 'USER_EXPLICIT',
        'created_at': '2026-08-31T10:30:00Z',
        'content': 'Active Document: E:\\work\\alpha\\lib\\main.dart',
      },
    ]);

    final s = await service().summary();
    expect(s['activeAgents'], equals(['antigravity', 'claude_code']));
    expect(s['sessionCount'], 2);
    // Tokens and spend come solely from Claude Code without any fabricated values added
    expect(s['outputTokens'], 500);
    expect(s['totalTokens'], 500);

    final byAgent = s['byAgent'] as Map;
    expect(byAgent['claude_code']['tokenReportingSupported'], isTrue);
    expect(byAgent['claude_code']['outputTokens'], 500);
    expect(byAgent['antigravity']['tokenReportingSupported'], isFalse);
    expect(byAgent['antigravity']['totalTokens'], 0);
  });

  test('Antigravity projects are filtered by projectKey scope', () async {
    home.antigravitySession('ag-alpha', [
      {
        'created_at': '2026-08-31T10:00:00Z',
        'content': 'Active Document: E:\\work\\alpha\\lib\\main.dart',
      },
    ]);
    home.antigravitySession('ag-beta', [
      {
        'created_at': '2026-08-31T11:00:00Z',
        'content': 'Active Document: E:\\work\\beta\\lib\\main.dart',
      },
    ]);

    final all = await service().summary();
    expect(all['byAgent']['antigravity']['sessionCount'], 2);

    final keyAlpha = TokenTelemetryService.projectKeyForPath(r'E:\work\alpha');
    final scoped = await service().summary(projectKey: keyAlpha);
    expect(scoped['byAgent']['antigravity']['sessionCount'], 1);
  });
}

