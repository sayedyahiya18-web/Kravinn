import fs from 'fs';
import path from 'path';

import { TokenBuckets } from './token_telemetry_service.js';

/**
 * One model call measured on the wire, as reported by the provider itself.
 *
 * These come from agents that keep no usage log of their own — the numbers are
 * read out of the provider's own response, so they are the same counts the
 * provider bills, not an estimate.
 */
export interface MeteredCall extends TokenBuckets {
  /** Which project the agent was routed for, from the proxy URL. */
  projectKey: string;
  /** The agent that made the call, as declared when it was routed. */
  agent: string;
  model: string;
  atMs: number;
}

/** Records are trimmed to this many so the file cannot grow without bound. */
const MAX_CALLS = 20000;

export class MeteredUsageService {
  private filePath: string;
  private calls: MeteredCall[] = [];
  private dirty = false;
  private flushTimer: NodeJS.Timeout | null = null;

  constructor(workspaceDir: string) {
    const dir = path.join(workspaceDir, '.kravinn');
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
    this.filePath = path.join(dir, 'metered_usage.json');
    this.load();
  }

  private load(): void {
    try {
      if (!fs.existsSync(this.filePath)) return;
      const raw = JSON.parse(fs.readFileSync(this.filePath, 'utf-8'));
      if (Array.isArray(raw)) this.calls = raw.filter(c => typeof c?.projectKey === 'string');
    } catch (e) {
      console.error('[METERED USAGE] Could not read stored usage:', e);
    }
  }

  /**
   * Writes are batched: a busy agent produces a call every few seconds, and
   * each one on its own would mean a synchronous disk write in the response
   * path.
   */
  private scheduleFlush(): void {
    this.dirty = true;
    if (this.flushTimer) return;
    this.flushTimer = setTimeout(() => {
      this.flushTimer = null;
      this.flush();
    }, 1000);
  }

  public flush(): void {
    if (!this.dirty) return;
    this.dirty = false;
    try {
      fs.writeFileSync(this.filePath, JSON.stringify(this.calls));
    } catch (e) {
      console.error('[METERED USAGE] Could not write usage:', e);
    }
  }

  public record(call: MeteredCall): void {
    this.calls.push(call);
    if (this.calls.length > MAX_CALLS) {
      this.calls = this.calls.slice(this.calls.length - MAX_CALLS);
    }
    this.scheduleFlush();
  }

  public all(): MeteredCall[] {
    return this.calls;
  }
}
