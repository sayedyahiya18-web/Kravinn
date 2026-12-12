import assert from 'node:assert/strict';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { after, before, describe, it } from 'node:test';

import * as identity from '../src/identity';
import { CODE_LIFETIME_SECONDS, PairingService } from '../src/pairing';
import { projectKey, scan } from '../src/scanner';
import { collectLessonSources, scrubSecrets } from '../src/lessons';
import { KravinnServer } from '../src/server';

/**
 * What the extension promises, checked against the real code.
 *
 * These run against a throwaway folder on disk and a real HTTPS listener on a
 * spare port, so a test that passes is a behaviour that works, not a mock
 * agreeing with itself.
 */

// The server presents a self-signed certificate. That is the design: the phone
// pins its fingerprint rather than trusting a CA. Here we are the phone.
process.env.NODE_TLS_REJECT_UNAUTHORIZED = '0';

const PORT = 8097;

function tempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

/** A small project: a manifest, some source, and a dependency folder to prune. */
function makeProject(): string {
  const root = tempDir('kravinn-proj-');
  fs.writeFileSync(path.join(root, 'package.json'), JSON.stringify({
    name: 'sample', dependencies: { react: '^18.0.0' },
  }));
  fs.mkdirSync(path.join(root, 'src'));
  for (let i = 0; i < 12; i++) {
    fs.writeFileSync(path.join(root, 'src', `unit${i}.ts`), `export const unit${i} = ${i};\n// line 2\n`);
  }
  fs.mkdirSync(path.join(root, 'node_modules', 'left-pad'), { recursive: true });
  fs.writeFileSync(path.join(root, 'node_modules', 'left-pad', 'index.js'), 'module.exports = 1;\n');
  return root;
}

describe('identity', () => {
  it('generates a certificate and keeps it across loads', () => {
    const store = tempDir('kravinn-id-');
    const first = identity.loadOrCreate(store);
    assert.ok(first, 'a certificate is generated on first use');
    assert.match(first.fingerprint, /^[0-9a-f]{64}$/, 'fingerprint is sha256 hex, as the phone pins');

    const second = identity.loadOrCreate(store);
    assert.equal(second?.fingerprint, first.fingerprint,
      'a regenerated certificate would break every phone already paired');
  });

  it('fingerprints the DER, not the PEM text', () => {
    const store = tempDir('kravinn-id-');
    const id = identity.loadOrCreate(store)!;
    const reflowed = id.certificatePem.replace(/\n/g, '\r\n');
    assert.equal(identity.fingerprintOf(reflowed), id.fingerprint,
      'line endings must not change the fingerprint');
  });
});

describe('pairing', () => {
  it('mints six digits with a lifetime', () => {
    const p = new PairingService();
    const code = p.rotateCode();
    assert.match(code, /^\d{6}$/);
    assert.ok(p.secondsRemaining > 0 && p.secondsRemaining <= CODE_LIFETIME_SECONDS);
  });

  it('accepts the code in any form the phone sends it', () => {
    const forms: Array<(code: string) => string> = [
      (code) => code,
      (code) => `${code.slice(0, 3)} ${code.slice(3)}`,
      (code) => `kravinn-pairing://10.0.0.5:8080/${code}-1700000000000?project=x&name=y`,
    ];
    for (const form of forms) {
      const p = new PairingService();
      const code = p.rotateCode();
      assert.equal(p.claim(form(code), 'd', 'phone').ok, true, `form: ${form(code)}`);
    }
  });

  it('spends the code on first use', () => {
    const p = new PairingService();
    const code = p.rotateCode();
    assert.equal(p.claim(code, 'a', 'first').ok, true);
    assert.equal(p.claim(code, 'b', 'second').ok, false,
      'a second device must not get in on a code shown once');
  });

  it('does not count an empty submission as an attempt', () => {
    const p = new PairingService();
    const code = p.rotateCode();
    for (let i = 0; i < 20; i++) {
      p.claim('', 'probe', 'probe');
    }
    assert.equal(p.claim(code, 'd', 'phone').ok, true,
      'probes with no code must never lock the real phone out');
  });

  it('locks out after five wrong guesses', () => {
    const p = new PairingService();
    p.rotateCode();
    for (let i = 0; i < 5; i++) {
      p.claim('000000', 'x', 'x');
    }
    const result = p.claim('000000', 'x', 'x');
    assert.equal(result.ok, false);
    assert.equal((result as { reason: string }).reason, 'too many attempts');
  });

  it('a paired phone stops the code rotating', () => {
    const p = new PairingService();
    const code = p.rotateCode();
    p.claim(code, 'd', 'phone');
    assert.equal(p.needsNewCode(), false);
  });

  it('revoking drops the session', () => {
    const p = new PairingService();
    const code = p.rotateCode();
    const r = p.claim(code, 'd', 'phone');
    assert.equal(r.ok, true);
    const token = (r as { token: string }).token;
    assert.ok(p.session(token));
    p.revokeAll();
    assert.equal(p.session(token), null);
  });
});

describe('scanner', () => {
  it('derives the same project key as the desktop app', () => {
    // Desktop: sha256 of the lowercased, forward-slashed path, first 16 hex.
    assert.equal(projectKey('E:\\Some Folder\\proj\\'), projectKey('e:/some folder/proj'));
    assert.match(projectKey('/a/b'), /^[0-9a-f]{16}$/);
  });

  it('measures the folder rather than describing it', async () => {
    const root = makeProject();
    const d = await scan(root);
    assert.equal(d.totalFiles, 13, 'package.json + 12 source files; node_modules pruned');
    assert.equal(d.totalLinesOfCode, 12 * 2 + 1);
    assert.equal(d.techStack, 'React / Web Frontend');
    assert.deepEqual(d.keyFiles, ['package.json']);
    assert.ok(d.recentModifications.every((f) => !f.path.startsWith('node_modules')));
    assert.deepEqual(d.gitInfo, { hasGit: false }, 'no repository means no git claims');
    assert.deepEqual(d.gitCommits, []);
  });

  it('survives a folder that does not exist', async () => {
    const d = await scan(path.join(os.tmpdir(), 'kravinn-definitely-missing'));
    assert.equal(d.totalFiles, 0);
  });
});

describe('server', () => {
  let root: string;
  let server: KravinnServer;
  let pairing: PairingService;
  let lessonsOn = false;
  const base = `https://127.0.0.1:${PORT}`;

  const get = (p: string, token?: string) =>
    fetch(base + p, token ? { headers: { authorization: `Bearer ${token}` } } : {});
  const post = (p: string, body: unknown) =>
    fetch(base + p, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(body),
    });

  before(async () => {
    root = makeProject();
    const id = identity.loadOrCreate(tempDir('kravinn-srv-'))!;
    pairing = new PairingService();
    server = new KravinnServer(root, 'sample', id, pairing, {
      onPairingChanged() {},
      log() {},
      lessonSourcesEnabled: () => lessonsOn,
    });
    await server.start(PORT);
  });

  after(() => server.dispose());

  it('answers every unpaired request the same way', async () => {
    const bodies = new Set<string>();
    for (const p of ['/', '/api/project', '/agent/deploy', '/api/token-telemetry', '/nope']) {
      const r = await get(p);
      assert.equal(r.status, 401, p);
      bodies.add(await r.text());
    }
    assert.equal(bodies.size, 1, 'an identical body reveals nothing about which routes exist');
    assert.equal([...bodies][0], '{"status":"unauthorized","reason":"pair this device first"}');
  });

  it('only pairs over POST', async () => {
    assert.equal((await get('/api/pair')).status, 405);
  });

  it('rejects a wrong code, then pairs on the right one', async () => {
    const code = pairing.rotateCode();
    const wrong = await post('/api/pair', { code: '000000', deviceId: 'd', deviceName: 'P' });
    assert.equal(wrong.status, 401);

    const right = await post('/api/pair', { code, deviceId: 'd', deviceName: 'OnePlus' });
    assert.equal(right.status, 200);
    const body = await right.json() as Record<string, string>;
    assert.ok(body.token);
    assert.equal(body.projectKey, projectKey(root), 'the key must not wait for a scan');
    assert.equal(body.projectName, 'sample');
  });

  it('serves a real scan to a paired phone', async () => {
    const code = pairing.rotateCode();
    const r = await post('/api/pair', { code, deviceId: 'd2', deviceName: 'P2' });
    const { token } = await r.json() as { token: string };

    const project = await get('/api/project', token);
    assert.equal(project.status, 200);
    const d = await project.json() as Record<string, unknown>;
    assert.equal(d.totalFiles, 13);
    assert.equal(d.projectKey, projectKey(root));
  });

  it('says plainly which panels are not served here', async () => {
    const code = pairing.rotateCode();
    const r = await post('/api/pair', { code, deviceId: 'd3', deviceName: 'P3' });
    const { token } = await r.json() as { token: string };
    const res = await get('/api/decisions', token);
    const body = await res.json() as { status: string };
    assert.equal(body.status, 'not_available_here',
      'an empty list dressed as data would read on the phone as nothing happened');
  });

  it('refuses a bad token', async () => {
    assert.equal((await get('/api/project', 'not-a-token')).status, 401);
    assert.equal((await fetch(`${base}/api/project?token=bad`)).status, 401);
  });

  it('accepts the header the phone actually sends', async () => {
    // The Kravinn phone app authenticates with X-Kravinn-Token, not Bearer.
    // Until this passed, the phone could pair but never read anything.
    const code = pairing.rotateCode();
    const r = await post('/api/pair', { code, deviceId: 'phone', deviceName: 'Phone' });
    const { token } = await r.json() as { token: string };
    const res = await fetch(`${base}/api/project`, { headers: { 'x-kravinn-token': token } });
    assert.equal(res.status, 200);
  });

  it('serves no file contents for lessons until the user allows it', async () => {
    const code = pairing.rotateCode();
    const r = await post('/api/pair', { code, deviceId: 'l1', deviceName: 'L' });
    const { token } = await r.json() as { token: string };

    lessonsOn = false;
    type Reply = { status: string; files: Array<{ path: string; content: string }> };
    let res = await get('/api/lessons/sources', token);
    let body = await res.json() as Reply;
    assert.equal(body.status, 'source_export_off');
    assert.equal(body.files.length, 0);

    lessonsOn = true;
    res = await get('/api/lessons/sources', token);
    body = await res.json() as Reply;
    assert.equal(body.status, 'ok');
    assert.ok(body.files.length > 0, 'the fixture has fresh source files');
    assert.ok(body.files.every((f) => !f.path.startsWith('node_modules')));
    assert.ok(body.files.some((f) => f.content.includes('export const unit')));
  });
});

describe('lesson sources', () => {
  it('is off by default and says so', async () => {
    const out = await collectLessonSources(makeProject(), false);
    assert.equal(out.status, 'source_export_off');
    assert.deepEqual(out.files, []);
  });

  it('scrubs every key shape it knows before anything leaves', () => {
    const text = [
      "const a = 'sk-ant-api03-ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdef';",
      "const b = 'sk-proj-ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';",
      "const c = 'gsk_ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';",
      "const d = 'AIzaSyABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';",
      'API_KEY = supersecretvalue123',
    ].join('\n');
    const out = scrubSecrets(text);
    assert.ok(!out.includes('ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'));
    assert.ok(!out.includes('supersecretvalue123'));
    assert.ok(out.includes('API_KEY = [redacted]'), 'the name survives, the value does not');
  });

  it('walks the whole codebase in a stable order, skipping what was taught', async () => {
    const root = makeProject();
    // Make one file old: "recent" must leave it out; "all" must include it.
    const old = path.join(root, 'src', 'unit0.ts');
    const past = new Date(Date.now() - 30 * 24 * 60 * 60 * 1000);
    fs.utimesSync(old, past, past);

    const recent = await collectLessonSources(root, true, { scope: 'recent' });
    assert.ok(!recent.files.some((f) => f.path === 'src/unit0.ts'));

    const all = await collectLessonSources(root, true, { scope: 'all' });
    assert.ok(all.files.some((f) => f.path === 'src/unit0.ts'));
    const paths = all.files.map((f) => f.path);
    assert.deepEqual(paths, [...paths].sort(), 'path order, so lessons progress predictably');

    const taught = paths.slice(0, 5);
    const next = await collectLessonSources(root, true, { scope: 'all', exclude: taught });
    assert.ok(next.files.every((f) => !taught.includes(f.path)), 'taught files are not sent again');
    assert.equal(next.files.length, all.files.length - 5);
  });

  it('never shares credential files or dependency folders', async () => {
    const root = makeProject();
    fs.writeFileSync(path.join(root, '.env'), 'SECRET=1\n');
    fs.writeFileSync(path.join(root, 'firebase_options.dart'), 'const x = 1;\n');
    const out = await collectLessonSources(root, true);
    const paths = out.files.map((f) => f.path);
    assert.ok(!paths.includes('.env'));
    assert.ok(!paths.includes('firebase_options.dart'));
    assert.ok(paths.every((p) => !p.startsWith('node_modules')));
    assert.ok(paths.length > 0);
  });
});
