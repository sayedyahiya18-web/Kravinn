import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'fs';
import os from 'os';
import path from 'path';
import http from 'http';
import express from 'express';

import { MeteredUsageService } from '../src/services/metered_usage_service.js';
import {
  createTokenMeterProxy,
  ensureOpenAiUsageReporting,
  usageFromBody,
  StreamUsageReader,
} from '../src/services/token_meter_proxy.js';

function workspace(): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'kravinn-meter-'));
}

/** Stands in for the provider, so nothing here spends money or needs a key. */
function stubProvider(handler: express.RequestHandler): Promise<{ url: string; close: () => Promise<void> }> {
  const app = express();
  app.use(express.raw({ type: '*/*' }));
  app.all('*', handler);

  return new Promise(resolve => {
    const server = http.createServer(app).listen(0, '127.0.0.1', () => {
      const port = (server.address() as any).port;
      resolve({
        url: `http://127.0.0.1:${port}`,
        close: () => new Promise<void>(done => server.close(() => done())),
      });
    });
  });
}

function proxyServer(usage: MeteredUsageService, upstreams: Record<string, string>) {
  const app = express();
  app.use(express.raw({ type: '*/*' }));
  app.use(createTokenMeterProxy({ usage, upstreams }));

  return new Promise<{ url: string; close: () => Promise<void> }>(resolve => {
    const server = http.createServer(app).listen(0, '127.0.0.1', () => {
      const port = (server.address() as any).port;
      resolve({
        url: `http://127.0.0.1:${port}`,
        close: () => new Promise<void>(done => server.close(() => done())),
      });
    });
  });
}

test('a plain Anthropic response is relayed and its usage recorded', async () => {
  const ws = workspace();
  const usage = new MeteredUsageService(ws);

  const provider = await stubProvider((req, res) => {
    assert.equal(req.url, '/v1/messages', 'the upstream path was not preserved');
    assert.equal(req.headers['x-api-key'], 'secret-key', 'auth headers must pass through');
    res.json({
      model: 'claude-opus-5',
      content: [{ type: 'text', text: 'hi' }],
      usage: {
        input_tokens: 11,
        output_tokens: 22,
        cache_read_input_tokens: 33,
        cache_creation_input_tokens: 40,
        cache_creation: { ephemeral_5m_input_tokens: 10, ephemeral_1h_input_tokens: 30 },
      },
    });
  });
  const proxy = await proxyServer(usage, { anthropic: provider.url });

  const res = await fetch(`${proxy.url}/meter/proj123/codex/anthropic/v1/messages`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-api-key': 'secret-key' },
    body: JSON.stringify({ model: 'claude-opus-5', messages: [] }),
  });
  const body = await res.json() as any;

  assert.equal(res.status, 200);
  assert.equal(body.content[0].text, 'hi', 'the agent must still get its answer');

  const calls = usage.all();
  assert.equal(calls.length, 1);
  assert.equal(calls[0].projectKey, 'proj123');
  assert.equal(calls[0].agent, 'codex');
  assert.equal(calls[0].model, 'claude-opus-5');
  assert.equal(calls[0].inputTokens, 11);
  assert.equal(calls[0].outputTokens, 22);
  assert.equal(calls[0].cacheReadTokens, 33);
  assert.equal(calls[0].cacheWrite5mTokens, 10);
  assert.equal(calls[0].cacheWrite1hTokens, 30);

  await proxy.close();
  await provider.close();
  fs.rmSync(ws, { recursive: true, force: true });
});

test('a streamed response is relayed intact and still measured', async () => {
  const ws = workspace();
  const usage = new MeteredUsageService(ws);

  const events = [
    'event: message_start',
    'data: {"type":"message_start","message":{"model":"claude-opus-5","usage":{"input_tokens":5,"cache_read_input_tokens":50,"cache_creation_input_tokens":8,"cache_creation":{"ephemeral_5m_input_tokens":8,"ephemeral_1h_input_tokens":0}}}}',
    '',
    'event: content_block_delta',
    'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"hello"}}',
    '',
    'event: message_delta',
    'data: {"type":"message_delta","usage":{"output_tokens":77}}',
    '',
  ].join('\n') + '\n';

  const provider = await stubProvider((_req, res) => {
    res.setHeader('content-type', 'text/event-stream');
    // Split across writes, so the reader has to cope with a partial line.
    res.write(events.slice(0, 60));
    setTimeout(() => { res.write(events.slice(60)); res.end(); }, 10);
  });
  const proxy = await proxyServer(usage, { anthropic: provider.url });

  const res = await fetch(`${proxy.url}/meter/proj123/cursor/anthropic/v1/messages`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ stream: true }),
  });
  const relayed = await res.text();

  assert.equal(relayed, events, 'the stream reached the agent altered');

  const calls = usage.all();
  assert.equal(calls.length, 1, 'a streamed call was not measured');
  assert.equal(calls[0].inputTokens, 5);
  assert.equal(calls[0].outputTokens, 77, 'the running output total was not picked up');
  assert.equal(calls[0].cacheReadTokens, 50);
  assert.equal(calls[0].agent, 'cursor');

  await proxy.close();
  await provider.close();
  fs.rmSync(ws, { recursive: true, force: true });
});

test('a call that reports no usage records nothing rather than a zero', async () => {
  const ws = workspace();
  const usage = new MeteredUsageService(ws);

  const provider = await stubProvider((_req, res) => res.json({ model: 'x', object: 'list' }));
  const proxy = await proxyServer(usage, { openai: provider.url });

  await fetch(`${proxy.url}/meter/proj123/codex/openai/v1/models`, { method: 'GET' });
  assert.deepEqual(usage.all(), []);

  await proxy.close();
  await provider.close();
  fs.rmSync(ws, { recursive: true, force: true });
});

test('an unknown provider is refused rather than forwarded somewhere', async () => {
  const ws = workspace();
  const usage = new MeteredUsageService(ws);
  const proxy = await proxyServer(usage, {});

  const res = await fetch(`${proxy.url}/meter/proj123/codex/somewhere-else/v1/messages`);
  assert.equal(res.status, 404);

  await proxy.close();
  fs.rmSync(ws, { recursive: true, force: true });
});

test("OpenAI streams are asked to report usage, which they otherwise omit", () => {
  const asked = JSON.parse(
    ensureOpenAiUsageReporting(Buffer.from(JSON.stringify({ stream: true, model: 'gpt-4o' })))
      .toString(),
  );
  assert.equal(asked.stream_options.include_usage, true);
  assert.equal(asked.model, 'gpt-4o', 'the rest of the request must be untouched');

  // A non-streaming call already reports usage; nothing is added.
  const plain = Buffer.from(JSON.stringify({ model: 'gpt-4o' }));
  assert.deepEqual(ensureOpenAiUsageReporting(plain), plain);

  // A caller that already opted in is left exactly as it was.
  const opted = Buffer.from(JSON.stringify({ stream: true, stream_options: { include_usage: true } }));
  assert.deepEqual(ensureOpenAiUsageReporting(opted), opted);

  // A body that is not JSON at all must pass through untouched.
  const raw = Buffer.from('not json');
  assert.deepEqual(ensureOpenAiUsageReporting(raw), raw);
});

test("OpenAI's cached tokens are not double counted as fresh input", () => {
  const measured = usageFromBody('openai', JSON.stringify({
    model: 'gpt-4o',
    usage: {
      prompt_tokens: 1000,
      completion_tokens: 200,
      prompt_tokens_details: { cached_tokens: 800 },
    },
  }));

  assert.ok(measured);
  // prompt_tokens includes the cached part, so fresh input is the remainder.
  assert.equal(measured.buckets.inputTokens, 200);
  assert.equal(measured.buckets.cacheReadTokens, 800);
  assert.equal(measured.buckets.outputTokens, 200);
});

test('a stream reader ignores keep-alive noise and the done marker', () => {
  const reader = new StreamUsageReader('openai');
  reader.push(': ping\n\n');
  reader.push('data: {"model":"gpt-4o","usage":{"prompt_tokens":10,"completion_tokens":4}}\n\n');
  reader.push('data: [DONE]\n\n');

  assert.equal(reader.hasUsage, true);
  assert.equal(reader.buckets.inputTokens, 10);
  assert.equal(reader.buckets.outputTokens, 4);
  assert.equal(reader.model, 'gpt-4o');
});

test('measured calls survive a gateway restart', () => {
  const ws = workspace();
  const first = new MeteredUsageService(ws);
  first.record({
    projectKey: 'proj123', agent: 'codex', model: 'gpt-4o', atMs: 1,
    inputTokens: 1, outputTokens: 2,
    cacheWrite5mTokens: 0, cacheWrite1hTokens: 0, cacheReadTokens: 0,
  });
  first.flush();

  assert.equal(new MeteredUsageService(ws).all().length, 1);
  fs.rmSync(ws, { recursive: true, force: true });
});
