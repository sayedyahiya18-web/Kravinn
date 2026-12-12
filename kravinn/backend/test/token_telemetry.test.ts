import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'fs';
import os from 'os';
import path from 'path';

import {
  TokenTelemetryService,
  projectKeyForPath,
} from '../src/services/token_telemetry_service.js';

const PROJECT_A = 'E:\\demo\\alpha';
const PROJECT_B = 'E:\\demo\\beta';

/** Builds a throwaway home directory with a Claude Code projects tree in it. */
function makeHome(): string {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'kravinn-telemetry-'));
  fs.mkdirSync(path.join(home, '.claude', 'projects', 'e--demo-alpha'), { recursive: true });
  return home;
}

/**
 * A session file inside [projectDir].
 *
 * Claude Code keeps one folder per project root and a session belongs to
 * exactly one of them, so a fixture for a second project needs its own folder
 * rather than extra records in the first project's file.
 */
function sessionFile(home: string, name: string, projectDir = 'e--demo-alpha'): string {
  const dir = path.join(home, '.claude', 'projects', projectDir);
  fs.mkdirSync(dir, { recursive: true });
  return path.join(dir, name);
}

/** A prompt a person typed, in the shape Claude Code writes to its session log. */
function humanPrompt(opts: { uuid: string; at: string; cwd?: string }): string {
  return JSON.stringify({
    type: 'user',
    cwd: opts.cwd ?? PROJECT_A,
    timestamp: opts.at,
    uuid: opts.uuid,
    origin: { kind: 'human' },
    message: { role: 'user', content: [{ type: 'text', text: 'do the thing' }] },
  }) + '\n';
}

/** A tool result — also a user-role record, but nobody typed it. */
function toolResult(opts: { uuid: string; at: string; cwd?: string }): string {
  return JSON.stringify({
    type: 'user',
    cwd: opts.cwd ?? PROJECT_A,
    timestamp: opts.at,
    uuid: opts.uuid,
    message: {
      role: 'user',
      content: [{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'ok' }],
    },
  }) + '\n';
}

/** One assistant turn, in the shape Claude Code writes to its session log. */
function assistantTurn(opts: {
  id: string;
  at?: string;
  cwd?: string;
  /** Files the turn's tool calls named, as Write/Edit record them. */
  files?: string[];
  model?: string;
  input?: number;
  output?: number;
  write1h?: number;
  write5m?: number;
  read?: number;
}): string {
  const write1h = opts.write1h ?? 0;
  const write5m = opts.write5m ?? 0;
  return JSON.stringify({
    type: 'assistant',
    cwd: opts.cwd ?? PROJECT_A,
    timestamp: opts.at ?? '2026-08-30T07:00:00.000Z',
    requestId: `req_${opts.id}`,
    message: {
      id: opts.id,
      role: 'assistant',
      model: opts.model ?? 'claude-opus-5',
      content: (opts.files ?? []).map((file, i) => ({
        type: 'tool_use',
        id: `toolu_${opts.id}_$${i}`,
        name: 'Write',
        input: { file_path: file, content: 'x' },
      })),
      usage: {
        input_tokens: opts.input ?? 0,
        output_tokens: opts.output ?? 0,
        cache_creation_input_tokens: write5m + write1h,
        cache_read_input_tokens: opts.read ?? 0,
        cache_creation: {
          ephemeral_5m_input_tokens: write5m,
          ephemeral_1h_input_tokens: write1h,
        },
      },
    },
  }) + '\n';
}

test('only the appended bytes are read, and totals accumulate', () => {
  const home = makeHome();
  const file = sessionFile(home, 'session-a.jsonl');
  fs.writeFileSync(file, assistantTurn({ id: 'msg_1', input: 100, output: 50 }));

  const svc = new TokenTelemetryService(home, home);
  const first = svc.getSummary();
  assert.equal(first.inputTokens, 100);
  assert.equal(first.outputTokens, 50);

  fs.appendFileSync(file, assistantTurn({ id: 'msg_2', input: 7, output: 3 }));
  const second = svc.getSummary();
  assert.equal(second.inputTokens, 107, 'appended turn was not picked up');
  assert.equal(second.outputTokens, 53);

  // Re-reading with nothing new must not double-count what was already read.
  const third = svc.getSummary();
  assert.equal(third.inputTokens, 107, 'a re-scan double-counted existing turns');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a half-written final line is held back until it is complete', () => {
  const home = makeHome();
  const file = sessionFile(home, 'session-a.jsonl');
  const turn = assistantTurn({ id: 'msg_1', input: 1000, output: 10 });

  // Everything except the closing newline — the shape of a record mid-write.
  fs.writeFileSync(file, turn.slice(0, turn.length - 5));
  const svc = new TokenTelemetryService(home, home);
  assert.equal(svc.getSummary().inputTokens, 0, 'a partial record was counted');

  fs.appendFileSync(file, turn.slice(turn.length - 5));
  assert.equal(svc.getSummary().inputTokens, 1000, 'the completed record was dropped');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a turn copied into a forked transcript is counted once', () => {
  const home = makeHome();
  const shared = assistantTurn({ id: 'msg_shared', input: 500, output: 250 });
  fs.writeFileSync(sessionFile(home, 'original.jsonl'), shared);
  // Resuming a session copies the earlier transcript into the new file.
  fs.writeFileSync(
    sessionFile(home, 'resumed.jsonl'),
    shared + assistantTurn({ id: 'msg_new', input: 1, output: 1 }),
  );

  const summary = new TokenTelemetryService(home, home).getSummary();
  assert.equal(summary.inputTokens, 501, 'the shared turn was counted twice');
  assert.equal(summary.outputTokens, 251);

  fs.rmSync(home, { recursive: true, force: true });
});

test('a rewritten (shorter) file is re-read from the start', () => {
  const home = makeHome();
  const file = sessionFile(home, 'session-a.jsonl');
  fs.writeFileSync(
    file,
    assistantTurn({ id: 'msg_1', input: 100 }) + assistantTurn({ id: 'msg_2', input: 100 }),
  );

  const svc = new TokenTelemetryService(home, home);
  assert.equal(svc.getSummary().inputTokens, 200);

  fs.writeFileSync(file, assistantTurn({ id: 'msg_3', input: 5 }));
  assert.equal(svc.getSummary().inputTokens, 5, 'stale totals survived a rewrite');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a deleted transcript stops being counted', () => {
  const home = makeHome();
  const file = sessionFile(home, 'session-a.jsonl');
  fs.writeFileSync(file, assistantTurn({ id: 'msg_1', input: 42 }));

  const svc = new TokenTelemetryService(home, home);
  assert.equal(svc.getSummary().inputTokens, 42);

  fs.rmSync(file);
  assert.equal(svc.getSummary().inputTokens, 0, 'a deleted transcript still counted');

  fs.rmSync(home, { recursive: true, force: true });
});

test('cost prices cache writes and reads at their own rates', () => {
  const home = makeHome();
  // Opus 5 is $5 input / $25 output per 1M. A 1-hour cache write is 2x input,
  // a 5-minute write 1.25x, and a cache read a tenth.
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({
      id: 'msg_1',
      model: 'claude-opus-5',
      input: 1_000_000,
      output: 1_000_000,
      write1h: 1_000_000,
      write5m: 1_000_000,
      read: 1_000_000,
    }),
  );

  const summary = new TokenTelemetryService(home, home).getSummary();
  // 5 + 25 + (5 * 2) + (5 * 1.25) + (5 * 0.1)
  assert.equal(summary.estimatedCostUsd, 46.75);
  assert.equal(summary.promptTokens, 3_000_000, 'cache writes belong in prompt tokens');
  assert.equal(summary.cachedTokens, 1_000_000);
  assert.equal(summary.totalTokens, 4_000_000, 'cache reads must not inflate total tokens');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a model with no published rate reports zero cost and says so', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({ id: 'msg_1', model: 'some-unreleased-model', input: 1_000_000 }),
  );

  const summary = new TokenTelemetryService(home, home).getSummary();
  assert.equal(summary.estimatedCostUsd, 0, 'an unknown model was priced at a made-up rate');
  assert.equal(summary.pricingKnown, false);
  assert.equal(summary.inputTokens, 1_000_000, 'tokens should still be reported');

  fs.rmSync(home, { recursive: true, force: true });
});

test('locally generated synthetic turns are not spend', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({ id: 'msg_1', model: '<synthetic>', input: 9_000, output: 9_000 }),
  );

  assert.equal(new TokenTelemetryService(home, home).getSummary().totalTokens, 0);
  fs.rmSync(home, { recursive: true, force: true });
});

test('projects are separated by the root their session was started in', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({ id: 'msg_a', cwd: PROJECT_A, input: 100 }),
  );
  fs.writeFileSync(
    sessionFile(home, 'session-b.jsonl', 'e--demo-beta'),
    assistantTurn({ id: 'msg_b', cwd: PROJECT_B, input: 900 }),
  );

  const svc = new TokenTelemetryService(home, home);
  const keyA = projectKeyForPath(PROJECT_A);

  const scoped = svc.getSummary({ projectKey: keyA });
  assert.equal(scoped.inputTokens, 100, 'scoped totals leaked another project');
  assert.equal(scoped.scope.projectName, 'alpha');
  assert.deepEqual(Object.keys(scoped.byProject), ['alpha']);

  assert.equal(svc.getSummary().inputTokens, 1000, 'unscoped totals should cover both');
  assert.equal(svc.getSummary({ projectName: 'beta' }).inputTokens, 900);

  fs.rmSync(home, { recursive: true, force: true });
});

test('a session stays one project even as the agent walks into subfolders', () => {
  const home = makeHome();
  // Every record carries a cwd, but it follows the agent's shell. A session
  // rooted at E:\demo\alpha that cd's into its own subfolders is still one
  // project, not one project per folder visited.
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    humanPrompt({ uuid: 'p1', at: '2026-08-01T10:00:00.000Z', cwd: PROJECT_A }) +
      assistantTurn({ id: 'm1', cwd: PROJECT_A, input: 100 }) +
      assistantTurn({ id: 'm2', cwd: `${PROJECT_A}\\backend`, input: 200 }) +
      assistantTurn({ id: 'm3', cwd: `${PROJECT_A}\\mobile`, input: 300 }) +
      // The drive letter's case also varies between records.
      assistantTurn({ id: 'm4', cwd: 'e:\\demo\\alpha', input: 400 }),
  );

  const svc = new TokenTelemetryService(home, home);
  const projects = svc.listProjects();
  assert.equal(projects.length, 1, `subfolders became separate projects: ` +
    projects.map(p => p.projectName).join(', '));
  assert.equal(projects[0].projectName, 'alpha');

  const scoped = svc.getSummary({ projectKey: projectKeyForPath(PROJECT_A) });
  assert.equal(scoped.inputTokens, 1000, 'work done in a subfolder was dropped');
  assert.equal(scoped.currentRun?.inputTokens, 1000);

  fs.rmSync(home, { recursive: true, force: true });
});

test('same-named folders in different places stay separate projects', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({ id: 'msg_a', cwd: 'E:\\one\\mobile', input: 100 }),
  );
  fs.writeFileSync(
    sessionFile(home, 'two.jsonl', 'e--two-mobile'),
    assistantTurn({ id: 'msg_b', cwd: 'E:\\two\\mobile', input: 900 }),
  );

  const svc = new TokenTelemetryService(home, home);
  const scoped = svc.getSummary({ projectKey: projectKeyForPath('E:\\two\\mobile') });
  assert.equal(scoped.inputTokens, 900, 'two different projects were merged by folder name');

  fs.rmSync(home, { recursive: true, force: true });
});

test('an unknown project scopes to nothing rather than to everything', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({ id: 'msg_a', input: 100 }),
  );

  const summary = new TokenTelemetryService(home, home).getSummary({ projectName: 'ghost' });
  assert.equal(summary.totalTokens, 0);
  assert.equal(summary.sessionCount, 0);
  assert.deepEqual(Object.keys(summary.byAgent), []);

  fs.rmSync(home, { recursive: true, force: true });
});

test('a run starts at the user prompt, not at the tool results after it', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    // Earlier work that a new prompt should not carry forward.
    humanPrompt({ uuid: 'p1', at: '2026-08-01T09:00:00.000Z' }) +
      assistantTurn({ id: 'old', input: 5000, output: 1000, at: '2026-08-01T09:00:05.000Z' }) +
      // The prompt that begins the run under test.
      humanPrompt({ uuid: 'p2', at: '2026-08-01T10:00:00.000Z' }) +
      assistantTurn({ id: 'new1', input: 10, output: 20, at: '2026-08-01T10:00:01.000Z' }) +
      toolResult({ uuid: 'tr1', at: '2026-08-01T10:00:02.000Z' }) +
      assistantTurn({ id: 'new2', input: 30, output: 40, at: '2026-08-01T10:00:03.000Z' }),
  );

  const run = new TokenTelemetryService(home, home).getSummary().currentRun;
  assert.ok(run, 'no run was reported');
  assert.equal(run.startedAt, '2026-08-01T10:00:00.000Z');
  assert.equal(run.inputTokens, 40, 'the run picked up work from before the prompt');
  assert.equal(run.outputTokens, 60);
  assert.equal(run.turnCount, 2, 'a tool result was counted as a turn');
  assert.equal(run.lastActivity, '2026-08-01T10:00:03.000Z');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a run stays live while the agent is working and goes idle after', () => {
  const home = makeHome();
  const recent = new Date(Date.now() - 5_000).toISOString();
  fs.writeFileSync(
    sessionFile(home, 'live.jsonl'),
    humanPrompt({ uuid: 'p1', at: new Date(Date.now() - 60_000).toISOString() }) +
      assistantTurn({ id: 'a1', input: 10, at: recent }),
  );
  const live = new TokenTelemetryService(home, home).getSummary().currentRun;
  assert.equal(live?.isActive, true, 'a run with just-written output is not live');

  fs.writeFileSync(
    sessionFile(home, 'live.jsonl'),
    humanPrompt({ uuid: 'p2', at: '2026-08-01T09:00:00.000Z' }) +
      assistantTurn({ id: 'a2', input: 10, at: '2026-08-01T09:00:01.000Z' }),
  );
  const stale = new TokenTelemetryService(home, home).getSummary().currentRun;
  assert.equal(stale?.isActive, false, 'an old run is still reported as live');

  fs.rmSync(home, { recursive: true, force: true });
});

test('each project has its own run', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    humanPrompt({ uuid: 'pa', at: '2026-08-01T10:00:00.000Z', cwd: PROJECT_A }) +
      assistantTurn({ id: 'a1', cwd: PROJECT_A, input: 111, at: '2026-08-01T10:00:01.000Z' }),
  );
  // A later prompt in a different project must not end project A's run.
  fs.writeFileSync(
    sessionFile(home, 'session-b.jsonl', 'e--demo-beta'),
    humanPrompt({ uuid: 'pb', at: '2026-08-01T11:00:00.000Z', cwd: PROJECT_B }) +
      assistantTurn({ id: 'b1', cwd: PROJECT_B, input: 999, at: '2026-08-01T11:00:01.000Z' }),
  );

  const svc = new TokenTelemetryService(home, home);
  const runA = svc.getSummary({ projectKey: projectKeyForPath(PROJECT_A) }).currentRun;
  assert.equal(runA?.startedAt, '2026-08-01T10:00:00.000Z');
  assert.equal(runA?.inputTokens, 111, "project A's run picked up project B's work");

  const runB = svc.getSummary({ projectKey: projectKeyForPath(PROJECT_B) }).currentRun;
  assert.equal(runB?.inputTokens, 999);

  fs.rmSync(home, { recursive: true, force: true });
});

test('a project nobody has prompted in reports no run', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({ id: 'a1', input: 100 }),
  );
  assert.equal(new TokenTelemetryService(home, home).getSummary().currentRun, null);
  fs.rmSync(home, { recursive: true, force: true });
});

test('tokens are attributed to the part of the project a turn worked on', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    // Files it wrote name the section directly.
    assistantTurn({ id: 'm1', files: [`${PROJECT_A}\\backend\\src\\index.ts`], input: 100 }) +
      assistantTurn({ id: 'm2', files: [`${PROJECT_A}\\mobile\\lib\\main.dart`], input: 200 }) +
      // No files touched, so the directory it was working in stands in.
      assistantTurn({ id: 'm3', cwd: `${PROJECT_A}\\mobile`, input: 30 }) +
      // Work on the project root itself.
      assistantTurn({ id: 'm4', files: [`${PROJECT_A}\\README.md`], input: 7 }),
  );

  const summary = new TokenTelemetryService(home, home)
    .getSummary({ projectKey: projectKeyForPath(PROJECT_A) });

  assert.equal(summary.bySection['backend'].inputTokens, 100);
  assert.equal(summary.bySection['mobile'].inputTokens, 230,
    'the cwd fallback did not land in the same section as the file writes');
  assert.equal(summary.bySection['mobile'].turnCount, 2);
  assert.equal(summary.bySection['Project root'].inputTokens, 7);

  const bucketed = Object.values(summary.bySection)
    .reduce((sum, s) => sum + s.inputTokens, 0);
  assert.equal(bucketed, summary.inputTokens, 'sections do not add up to the project total');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a turn touching several places is charged to the one it touched most', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    assistantTurn({
      id: 'm1',
      files: [
        `${PROJECT_A}\\backend\\a.ts`,
        `${PROJECT_A}\\backend\\b.ts`,
        `${PROJECT_A}\\mobile\\c.dart`,
      ],
      input: 90,
    }),
  );

  const summary = new TokenTelemetryService(home, home)
    .getSummary({ projectKey: projectKeyForPath(PROJECT_A) });

  // Charged whole rather than split by a ratio the logs never recorded.
  assert.equal(summary.bySection['backend'].inputTokens, 90);
  assert.equal(summary.bySection['mobile'], undefined);

  fs.rmSync(home, { recursive: true, force: true });
});

test('sections split deeper when everything sits under one folder', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    // Nothing separates at depth 1 — every path starts with "packages".
    assistantTurn({ id: 'm1', files: [`${PROJECT_A}\\packages\\backend\\i.ts`], input: 100 }) +
      assistantTurn({ id: 'm2', files: [`${PROJECT_A}\\packages\\mobile\\m.dart`], input: 200 }),
  );

  const summary = new TokenTelemetryService(home, home)
    .getSummary({ projectKey: projectKeyForPath(PROJECT_A) });

  assert.equal(summary.bySection['packages/backend'].inputTokens, 100);
  assert.equal(summary.bySection['packages/mobile'].inputTokens, 200);
  assert.equal(summary.bySection['packages'], undefined,
    'the label collapsed into one meaningless bucket');

  fs.rmSync(home, { recursive: true, force: true });
});

test('a file outside the project is not charged to one of its sections', () => {
  const home = makeHome();
  fs.writeFileSync(
    sessionFile(home, 'session-a.jsonl'),
    // A scratch file elsewhere on disk, written while working at the root.
    assistantTurn({ id: 'm1', files: ['C:\\temp\\scratch.txt'], input: 40 }) +
      assistantTurn({ id: 'm2', files: [`${PROJECT_A}\\backend\\x.ts`], input: 60 }),
  );

  const summary = new TokenTelemetryService(home, home)
    .getSummary({ projectKey: projectKeyForPath(PROJECT_A) });

  assert.equal(summary.bySection['backend'].inputTokens, 60);
  assert.equal(summary.bySection['Project root'].inputTokens, 40,
    'an outside path should fall back to where the shell was, not vanish');
  assert.equal(
    Object.values(summary.bySection).reduce((s, v) => s + v.inputTokens, 0),
    summary.inputTokens,
  );

  fs.rmSync(home, { recursive: true, force: true });
});

test('the project key is the value the desktop computes for the same folder', () => {
  // Pinned against desktop_app/test/project_key_test.dart — if either side
  // changes, a paired device silently sees an empty Token Utilization section.
  assert.equal(projectKeyForPath('E:\\kravinn whole frontend'), '76b49ff8d4699da3');
  assert.equal(projectKeyForPath('e:/kravinn whole frontend/'), '76b49ff8d4699da3');
  assert.equal(projectKeyForPath('F:\\multiemployee'), 'd5301227588c6120');
  assert.equal(projectKeyForPath('/home/dev/proj'), 'bb97ae4cdb5b0dd7');
});
