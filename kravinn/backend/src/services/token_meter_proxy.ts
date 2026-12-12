import { Request, Response, Router } from 'express';

import { TokenBuckets } from './token_telemetry_service.js';
import { MeteredUsageService } from './metered_usage_service.js';

/**
 * Measures token usage for agents that keep no usage log of their own.
 *
 * Cursor and Codex record nothing locally, so there is nothing to read after
 * the fact. What they do allow is being pointed at a different API base URL —
 * so requests are routed through here, forwarded untouched to the real
 * provider, and the `usage` the provider reports in its own response is
 * recorded on the way back. Nothing is estimated: these are the provider's
 * numbers.
 *
 * Point an agent at:
 *   http://<host>:4000/meter/<projectKey>/<agent>/anthropic
 *   http://<host>:4000/meter/<projectKey>/<agent>/openai/v1
 *
 * The project and agent are in the URL because the provider's response cannot
 * say which project a call belongs to — the person routing the agent can.
 */

const UPSTREAMS: Record<string, string> = {
  anthropic: 'https://api.anthropic.com',
  openai: 'https://api.openai.com',
};

/** Headers that describe this hop and must not be replayed upstream. */
const HOP_BY_HOP = new Set([
  'host', 'connection', 'keep-alive', 'proxy-authenticate', 'proxy-authorization',
  'te', 'trailer', 'transfer-encoding', 'upgrade', 'content-length',
]);

function emptyBuckets(): TokenBuckets {
  return {
    inputTokens: 0,
    outputTokens: 0,
    cacheWrite5mTokens: 0,
    cacheWrite1hTokens: 0,
    cacheReadTokens: 0,
  };
}

function isZero(b: TokenBuckets): boolean {
  return b.inputTokens === 0 && b.outputTokens === 0 && b.cacheWrite5mTokens === 0
    && b.cacheWrite1hTokens === 0 && b.cacheReadTokens === 0;
}

/** Reads Anthropic's usage shape, including the per-TTL cache-write split. */
export function readAnthropicUsage(usage: any, into: TokenBuckets): void {
  if (!usage) return;
  const creation = usage.cache_creation ?? {};
  const write1h = Number(creation.ephemeral_1h_input_tokens ?? 0);
  const write5mReported = Number(creation.ephemeral_5m_input_tokens ?? 0);
  const totalWrite = Number(usage.cache_creation_input_tokens ?? 0);

  if (usage.input_tokens !== undefined) into.inputTokens = Number(usage.input_tokens) || 0;
  if (usage.output_tokens !== undefined) into.outputTokens = Number(usage.output_tokens) || 0;
  if (usage.cache_read_input_tokens !== undefined) {
    into.cacheReadTokens = Number(usage.cache_read_input_tokens) || 0;
  }
  if (write1h || write5mReported || totalWrite) {
    into.cacheWrite1hTokens = write1h;
    into.cacheWrite5mTokens = write5mReported || Math.max(0, totalWrite - write1h);
  }
}

/**
 * Reads OpenAI's usage shape.
 *
 * `prompt_tokens` there is inclusive of cached tokens, so the cached part is
 * subtracted out to leave the tokens that were actually processed fresh —
 * matching what `inputTokens` means everywhere else here.
 */
export function readOpenAiUsage(usage: any, into: TokenBuckets): void {
  if (!usage) return;
  const cached = Number(usage.prompt_tokens_details?.cached_tokens ?? 0);
  const prompt = Number(usage.prompt_tokens ?? 0);
  into.cacheReadTokens = cached;
  into.inputTokens = Math.max(0, prompt - cached);
  into.outputTokens = Number(usage.completion_tokens ?? 0);
}

/** Pulls usage out of a whole (non-streamed) response body. */
export function usageFromBody(
  provider: string,
  body: string,
): { buckets: TokenBuckets; model: string } | null {
  let parsed: any;
  try {
    parsed = JSON.parse(body);
  } catch {
    return null;
  }
  const buckets = emptyBuckets();
  if (provider === 'anthropic') readAnthropicUsage(parsed?.usage, buckets);
  else readOpenAiUsage(parsed?.usage, buckets);
  if (isZero(buckets)) return null;
  return { buckets, model: parsed?.model?.toString() ?? '' };
}

/**
 * Accumulates usage across a server-sent event stream.
 *
 * Anthropic splits it: `message_start` carries the input and cache figures,
 * `message_delta` the running output count. OpenAI reports it once at the end,
 * and only when the request asked for it — which this proxy makes sure it did.
 */
export class StreamUsageReader {
  private buffer = '';
  readonly buckets = emptyBuckets();
  model = '';

  constructor(private provider: string) {}

  push(chunk: string): void {
    this.buffer += chunk;
    const lines = this.buffer.split('\n');
    this.buffer = lines.pop() ?? '';

    for (const line of lines) {
      const trimmed = line.trim();
      if (!trimmed.startsWith('data:')) continue;
      const payload = trimmed.substring(5).trim();
      if (!payload || payload === '[DONE]') continue;

      let event: any;
      try {
        event = JSON.parse(payload);
      } catch {
        continue;
      }

      if (this.provider === 'anthropic') {
        if (event.type === 'message_start') {
          this.model = event.message?.model?.toString() ?? this.model;
          readAnthropicUsage(event.message?.usage, this.buckets);
        } else if (event.type === 'message_delta' && event.usage) {
          // Output is reported as a running total, so it replaces rather than adds.
          if (event.usage.output_tokens !== undefined) {
            this.buckets.outputTokens = Number(event.usage.output_tokens) || 0;
          }
        }
      } else {
        this.model = event.model?.toString() ?? this.model;
        if (event.usage) readOpenAiUsage(event.usage, this.buckets);
      }
    }
  }

  get hasUsage(): boolean {
    return !isZero(this.buckets);
  }
}

/**
 * Makes an OpenAI streaming request report its usage.
 *
 * OpenAI omits usage from a stream unless the caller opts in, and an agent that
 * never expected to be measured will not have. Adding the flag changes what the
 * provider reports about the call, not the content it returns.
 */
export function ensureOpenAiUsageReporting(body: Buffer): Buffer {
  try {
    const parsed = JSON.parse(body.toString('utf8'));
    if (parsed?.stream !== true) return body;
    if (parsed.stream_options?.include_usage === true) return body;
    parsed.stream_options = { ...(parsed.stream_options ?? {}), include_usage: true };
    return Buffer.from(JSON.stringify(parsed), 'utf8');
  } catch {
    return body;
  }
}

export interface MeterProxyOptions {
  usage: MeteredUsageService;
  /** Overrides the provider endpoints. Tests point these at a stub. */
  upstreams?: Record<string, string>;
}

export function createTokenMeterProxy(options: MeterProxyOptions): Router {
  const router = Router();
  const upstreams = { ...UPSTREAMS, ...(options.upstreams ?? {}) };

  router.all('/meter/:projectKey/:agent/:provider/*', async (req: Request, res: Response) => {
    const { projectKey, agent, provider } = req.params as Record<string, string>;
    const upstream = upstreams[provider];
    if (!upstream) {
      res.status(404).json({ error: `unknown provider "${provider}"` });
      return;
    }

    const suffix = ((req.params as any)[0] ?? '').toString();
    const query = req.url.includes('?') ? req.url.substring(req.url.indexOf('?')) : '';
    const target = `${upstream}/${suffix}${query}`;

    const headers: Record<string, string> = {};
    for (const [key, value] of Object.entries(req.headers)) {
      if (HOP_BY_HOP.has(key.toLowerCase()) || value === undefined) continue;
      headers[key] = Array.isArray(value) ? value.join(', ') : String(value);
    }

    let body: Buffer | undefined;
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      body = Buffer.isBuffer(req.body) ? req.body : Buffer.from('');
      if (provider === 'openai') body = ensureOpenAiUsageReporting(body);
      headers['content-length'] = String(body.length);
    }

    let upstreamResponse: globalThis.Response;
    try {
      upstreamResponse = await fetch(target, {
        method: req.method,
        headers,
        // A Buffer is a Uint8Array view; fetch takes the bytes, not the Buffer.
        body: body ? new Uint8Array(body) : undefined,
      });
    } catch (e) {
      console.error('[TOKEN METER] Upstream request failed:', e);
      res.status(502).json({ error: 'upstream request failed' });
      return;
    }

    res.status(upstreamResponse.status);
    upstreamResponse.headers.forEach((value, key) => {
      if (!HOP_BY_HOP.has(key.toLowerCase())) res.setHeader(key, value);
    });

    const record = (buckets: TokenBuckets, model: string) => {
      if (isZero(buckets)) return;
      options.usage.record({ ...buckets, projectKey, agent, model, atMs: Date.now() });
    };

    // The response is relayed as it arrives so streaming stays streaming; the
    // usage is read from the same bytes on the way past.
    if (!upstreamResponse.body) {
      res.end();
      return;
    }

    const isStream = (upstreamResponse.headers.get('content-type') ?? '')
      .includes('text/event-stream');

    if (isStream) {
      const reader = new StreamUsageReader(provider);
      const decoder = new TextDecoder();
      for await (const chunk of upstreamResponse.body as any) {
        const bytes = chunk as Uint8Array;
        reader.push(decoder.decode(bytes, { stream: true }));
        res.write(Buffer.from(bytes));
      }
      if (reader.hasUsage) record(reader.buckets, reader.model);
      res.end();
      return;
    }

    const chunks: Buffer[] = [];
    for await (const chunk of upstreamResponse.body as any) {
      const buf = Buffer.from(chunk as Uint8Array);
      chunks.push(buf);
      res.write(buf);
    }
    res.end();

    const measured = usageFromBody(provider, Buffer.concat(chunks).toString('utf8'));
    if (measured) record(measured.buckets, measured.model);
  });

  return router;
}
