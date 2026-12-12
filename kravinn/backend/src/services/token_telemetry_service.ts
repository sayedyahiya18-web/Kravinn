import fs from 'fs';
import path from 'path';
import os from 'os';
import crypto from 'crypto';

// ─── Model Pricing (USD per 1M tokens, Anthropic list rates) ─────────────────
//
// Cache multipliers apply to the input rate: a 5-minute cache write costs 1.25x
// input, a 1-hour cache write 2x, and a cache read 0.1x. A model with no entry
// here is reported with pricingKnown = false and a zero cost rather than an
// invented fallback rate.

export interface ModelPricing {
  inputPer1M: number;
  outputPer1M: number;
}

export const CACHE_WRITE_5M_MULTIPLIER = 1.25;
export const CACHE_WRITE_1H_MULTIPLIER = 2.0;
export const CACHE_READ_MULTIPLIER = 0.1;

/// A run counts as still going while the agent has written something this
/// recently. Long tool calls (builds, test suites) can sit quiet for a while,
/// so this is generous enough not to flicker mid-task.
export const RUN_ACTIVE_WINDOW_MS = 3 * 60 * 1000;

export const MODEL_PRICING: Record<string, ModelPricing> = {
  'claude-fable-5':     { inputPer1M: 10.00, outputPer1M: 50.00 },
  'claude-mythos-5':    { inputPer1M: 10.00, outputPer1M: 50.00 },
  'claude-opus-5':      { inputPer1M: 5.00,  outputPer1M: 25.00 },
  'claude-opus-4-8':    { inputPer1M: 5.00,  outputPer1M: 25.00 },
  'claude-opus-4-7':    { inputPer1M: 5.00,  outputPer1M: 25.00 },
  'claude-opus-4-6':    { inputPer1M: 5.00,  outputPer1M: 25.00 },
  'claude-opus-4-5':    { inputPer1M: 5.00,  outputPer1M: 25.00 },
  'claude-opus-4-1':    { inputPer1M: 15.00, outputPer1M: 75.00 },
  'claude-opus-4-0':    { inputPer1M: 15.00, outputPer1M: 75.00 },
  'claude-sonnet-5':    { inputPer1M: 3.00,  outputPer1M: 15.00 },
  'claude-sonnet-4-6':  { inputPer1M: 3.00,  outputPer1M: 15.00 },
  'claude-sonnet-4-5':  { inputPer1M: 3.00,  outputPer1M: 15.00 },
  'claude-sonnet-4-0':  { inputPer1M: 3.00,  outputPer1M: 15.00 },
  'claude-haiku-4-5':   { inputPer1M: 1.00,  outputPer1M: 5.00 },
};

function lookupPricing(model: string): ModelPricing | null {
  if (MODEL_PRICING[model]) return MODEL_PRICING[model];
  // Dated snapshots such as claude-haiku-4-5-20251001 resolve to their alias.
  for (const [key, pricing] of Object.entries(MODEL_PRICING)) {
    if (model.startsWith(`${key}-`)) return pricing;
  }
  return null;
}

// ─── Token buckets ───────────────────────────────────────────────────────────

export interface TokenBuckets {
  inputTokens: number;        // fresh, uncached input
  outputTokens: number;       // generated output
  cacheWrite5mTokens: number; // written to the 5-minute cache
  cacheWrite1hTokens: number; // written to the 1-hour cache
  cacheReadTokens: number;    // served from cache
}

function emptyBuckets(): TokenBuckets {
  return {
    inputTokens: 0,
    outputTokens: 0,
    cacheWrite5mTokens: 0,
    cacheWrite1hTokens: 0,
    cacheReadTokens: 0,
  };
}

function addBuckets(target: TokenBuckets, source: TokenBuckets): void {
  target.inputTokens += source.inputTokens;
  target.outputTokens += source.outputTokens;
  target.cacheWrite5mTokens += source.cacheWrite5mTokens;
  target.cacheWrite1hTokens += source.cacheWrite1hTokens;
  target.cacheReadTokens += source.cacheReadTokens;
}

function bucketCost(model: string, b: TokenBuckets): { cost: number; pricingKnown: boolean } {
  const pricing = lookupPricing(model);
  if (!pricing) return { cost: 0, pricingKnown: false };
  const cost =
    (b.inputTokens / 1_000_000) * pricing.inputPer1M +
    (b.outputTokens / 1_000_000) * pricing.outputPer1M +
    (b.cacheWrite5mTokens / 1_000_000) * pricing.inputPer1M * CACHE_WRITE_5M_MULTIPLIER +
    (b.cacheWrite1hTokens / 1_000_000) * pricing.inputPer1M * CACHE_WRITE_1H_MULTIPLIER +
    (b.cacheReadTokens / 1_000_000) * pricing.inputPer1M * CACHE_READ_MULTIPLIER;
  return { cost, pricingKnown: true };
}

// ─── Public shapes ───────────────────────────────────────────────────────────

export interface TelemetryTotals extends TokenBuckets {
  promptTokens: number;      // inputTokens + cache writes (uncached input processed)
  completionTokens: number;  // outputTokens
  cachedTokens: number;      // cacheReadTokens
  totalTokens: number;       // promptTokens + completionTokens
  estimatedCostUsd: number;
  pricingKnown: boolean;
}

export interface ModelTelemetrySummary extends TelemetryTotals {
  model: string;
  displayName: string;
}

export interface ProjectBreakdown extends TelemetryTotals {
  project: string;
  projectKey: string;
  sessionCount: number;
  lastActivity: string | null;
}

export interface AgentTelemetrySummary extends TelemetryTotals {
  agent: string;
  displayName: string;
  sessionCount: number;
  models: string[];
  logSource: string;
  tokenReportingSupported: boolean;
  projects: Record<string, ProjectBreakdown>;
}

/**
 * Everything an agent has spent since the user's most recent prompt.
 *
 * Claude Code marks a real user prompt with `origin.kind: "human"`, which is
 * distinct from the tool results that also arrive as user-role records. That
 * marker is the run boundary, so this counts exactly the work the current
 * instruction set off — and keeps climbing while the agent is still working.
 */
export interface RunSummary extends TelemetryTotals {
  startedAt: string;         // the prompt that began the run
  lastActivity: string | null;
  isActive: boolean;         // the agent is still working on it
  elapsedMs: number;
  models: string[];
  turnCount: number;
}

/**
 * How much of a project's spend went into each part of its codebase.
 *
 * A turn is attributed to the files it actually touched; when it touched none,
 * to the directory the agent's shell was working in. Every turn lands in
 * exactly one section, so the sections always add up to the project total.
 */
export interface SectionBreakdown extends TelemetryTotals {
  section: string;
  turnCount: number;
  lastActivity: string | null;
}

/** Section labels are cut this deep into the path before they stop splitting. */
const MAX_SECTION_DEPTH = 3;

/** Label for work at the project root rather than inside any subdirectory. */
export const ROOT_SECTION = 'Project root';

/**
 * Section for spend measured on the wire rather than read from a session log.
 *
 * A provider's response says what a call cost but not which files it touched,
 * so these cannot be placed in the codebase — and are shown as their own line
 * instead of being spread across the real sections.
 */
export const UNLOCATED_SECTION = 'Measured calls (no file information)';

export interface ProjectIndexEntry {
  projectKey: string;
  projectName: string;
  sessionCount: number;
  totalTokens: number;
  estimatedCostUsd: number;
  lastActivity: string | null;
  agents: string[];
}

export interface TelemetrySummary extends TelemetryTotals {
  scope: { projectKey: string | null; projectName: string | null };
  currentRun: RunSummary | null;
  bySection: Record<string, SectionBreakdown>;
  byModel: Record<string, ModelTelemetrySummary>;
  byAgent: Record<string, AgentTelemetrySummary>;
  byProject: Record<string, ProjectBreakdown>;
  projects: ProjectIndexEntry[];
  sessionCount: number;
  activeAgents: string[];
  lastActivity: string | null;
  lastUpdated: string;
}

/** A call measured by the metering proxy, ready to fold into a project. */
export interface MeteredCallInput extends TokenBuckets {
  projectKey: string;
  projectName?: string;
  agent: string;
  model: string;
  atMs: number;
}

export interface TelemetryFilter {
  projectKey?: string;
  projectName?: string;
}

// ─── Internal record shapes ──────────────────────────────────────────────────

/** One assistant turn, kept individually so a time window can be re-derived. */
interface TurnRecord {
  tsMs: number;
  agent: string;
  sessionId: string;
  projectKey: string;
  projectName: string;
  model: string;
  buckets: TokenBuckets;
  /** False for an agent that logs sessions but no token usage. */
  reportsTokens: boolean;
  /**
   * Where in the project this turn worked, relative to the project root.
   * Empty means the root itself; null means the source could not say — a call
   * measured on the wire reports what it cost but not what it touched.
   */
  sectionSegments: string[] | null;
}

/** The moment a person asked for something — the start of a run. */
interface PromptMarker {
  tsMs: number;
  projectKey: string;
}

interface FileState {
  offset: number;            // bytes already consumed
  mtimeMs: number;
  leftover: string;          // trailing partial line
  ownedIds: Set<string>;
  /**
   * The directory the session was started in — the first `cwd` the transcript
   * records, which is also what the containing folder name encodes.
   *
   * Every record carries a `cwd`, but it follows the agent's *shell*, which
   * walks into subfolders as it works. Reading it per record splits one project
   * into a fake project per subdirectory it happened to visit, so the session's
   * own root is what a turn is attributed to.
   */
  projectPath: string | null;
  turns: TurnRecord[];
  prompts: PromptMarker[];
}

// ─── Helpers ─────────────────────────────────────────────────────────────────

const MODEL_DISPLAY_NAMES: Record<string, string> = {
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

function formatModelDisplayName(model: string): string {
  if (MODEL_DISPLAY_NAMES[model]) return MODEL_DISPLAY_NAMES[model];
  for (const [key, label] of Object.entries(MODEL_DISPLAY_NAMES)) {
    if (model.startsWith(`${key}-`)) return label;
  }
  return model;
}

function formatAgentDisplayName(agent: string): string {
  switch (agent) {
    case 'claude_code': return 'Claude Code';
    case 'antigravity': return 'Antigravity';
    default: return agent;
  }
}

function agentLogSource(agent: string): string {
  switch (agent) {
    case 'claude_code': return '~/.claude/projects/*/*.jsonl';
    case 'antigravity': return '~/.gemini/antigravity/brain/*';
    default: return '';
  }
}

/**
 * Stable, path-derived identifier for a project.
 *
 * The desktop app computes the same value from the directory the user picked,
 * so mobile can scope telemetry to that exact project without the absolute path
 * ever crossing the network.
 */
export function projectKeyForPath(projectPath: string): string {
  const normalised = projectPath
    .replace(/\\/g, '/')
    .replace(/\/+$/, '')
    .toLowerCase();
  return crypto.createHash('sha256').update(normalised).digest('hex').substring(0, 16);
}

export function projectNameForPath(projectPath: string): string {
  const parts = projectPath.replace(/\\/g, '/').replace(/\/+$/, '').split('/');
  const base = parts[parts.length - 1] ?? '';
  return base.length > 0 ? base : projectPath;
}

/** Path fields on a tool call that name a file the turn actually worked on. */
const FILE_PATH_KEYS = new Set(['file_path', 'notebook_path', 'path']);

function normalisePath(value: string): string {
  return value.replace(/\\/g, '/').replace(/\/+$/, '');
}

/**
 * The part of [target] that lies inside [root], as path segments.
 *
 * Returns null when the target is outside the project — a temp file, another
 * repo, a system path — so it cannot be charged to any of this project's
 * sections. An empty array means the project root itself.
 */
function segmentsUnderRoot(root: string, target: string): string[] | null {
  const normalisedRoot = normalisePath(root);
  const normalisedTarget = normalisePath(target);
  const rootLower = normalisedRoot.toLowerCase();
  const targetLower = normalisedTarget.toLowerCase();

  if (targetLower === rootLower) return [];
  if (!targetLower.startsWith(`${rootLower}/`)) return null;

  return normalisedTarget.substring(normalisedRoot.length + 1).split('/').filter(Boolean);
}

/**
 * Which part of the project a turn worked on.
 *
 * Preference order is what the turn can actually prove: the files its tool
 * calls named, and failing that the directory its shell was working in — which
 * every record carries, so no turn is left unattributed. When a turn touched
 * several places it is charged whole to the one it touched most, rather than
 * split by a ratio the logs never recorded.
 *
 * Paths inside a `bash` command string are deliberately not mined: pulling
 * them out of shell syntax guesses, and the working directory already follows
 * where those commands went.
 */
function sectionSegmentsFor(
  projectPath: string,
  content: unknown,
  cwd: string,
): string[] {
  const tally = new Map<string, { segments: string[]; count: number }>();

  if (Array.isArray(content)) {
    for (const block of content) {
      if (block?.type !== 'tool_use' || typeof block.input !== 'object' || !block.input) continue;
      for (const [key, value] of Object.entries(block.input as Record<string, unknown>)) {
        if (!FILE_PATH_KEYS.has(key) || typeof value !== 'string' || !value) continue;
        const segments = segmentsUnderRoot(projectPath, value);
        if (segments === null) continue;
        // A file names the directory that holds it, not the file itself.
        const dirSegments = segments.slice(0, -1);
        const label = dirSegments.join('/');
        const seen = tally.get(label);
        if (seen) seen.count += 1;
        else tally.set(label, { segments: dirSegments, count: 1 });
      }
    }
  }

  let best: { segments: string[]; count: number } | null = null;
  for (const entry of tally.values()) {
    if (!best || entry.count > best.count) best = entry;
  }
  if (best) return best.segments;

  return segmentsUnderRoot(projectPath, cwd) ?? [];
}

/**
 * How deep to cut a path before it becomes a section label.
 *
 * A repo laid out as `src/`, `test/`, `docs/` separates at the first segment.
 * One that keeps everything under a single folder — this project's own
 * `kravinn/backend`, `kravinn/mobile`, `kravinn/desktop_app` — would collapse
 * into one meaningless bucket at that depth, so the cut moves deeper until the
 * project's parts actually come apart.
 */
function chooseSectionDepth(turns: TurnRecord[]): number {
  for (let depth = 1; depth < MAX_SECTION_DEPTH; depth++) {
    const labels = new Set<string>();
    for (const turn of turns) {
      if (!turn.sectionSegments || turn.sectionSegments.length === 0) continue;
      labels.add(turn.sectionSegments.slice(0, depth).join('/'));
    }
    if (labels.size >= 2) return depth;
  }
  return MAX_SECTION_DEPTH;
}

function sectionLabel(segments: string[] | null, depth: number): string {
  if (segments === null) return UNLOCATED_SECTION;
  if (segments.length === 0) return ROOT_SECTION;
  return segments.slice(0, depth).join('/');
}

function parseTimestamp(value: unknown): number | null {
  if (typeof value !== 'string') return null;
  const ms = Date.parse(value);
  return Number.isNaN(ms) ? null : ms;
}

function isoOrNull(ms: number | null): string | null {
  return ms === null ? null : new Date(ms).toISOString();
}

function finalise<T extends TelemetryTotals>(target: T): T {
  target.promptTokens =
    target.inputTokens + target.cacheWrite5mTokens + target.cacheWrite1hTokens;
  target.completionTokens = target.outputTokens;
  target.cachedTokens = target.cacheReadTokens;
  target.totalTokens = target.promptTokens + target.completionTokens;
  target.estimatedCostUsd = Number(target.estimatedCostUsd.toFixed(6));
  return target;
}

function blankTotals(): TelemetryTotals {
  return {
    ...emptyBuckets(),
    promptTokens: 0,
    completionTokens: 0,
    cachedTokens: 0,
    totalTokens: 0,
    estimatedCostUsd: 0,
    pricingKnown: true,
  };
}

function isZero(b: TokenBuckets): boolean {
  return b.inputTokens === 0 && b.outputTokens === 0 &&
    b.cacheWrite5mTokens === 0 && b.cacheWrite1hTokens === 0 && b.cacheReadTokens === 0;
}

/** Longest directory path shared by every supplied absolute path. */
function commonDirectoryPrefix(paths: string[]): string {
  if (paths.length === 0) return '';
  const split = paths.map(p => p.replace(/\\/g, '/').split('/').filter(Boolean));
  const first = split[0];
  const shared: string[] = [];

  for (let i = 0; i < first.length; i++) {
    const segment = first[i];
    if (!split.every(parts => parts[i]?.toLowerCase() === segment.toLowerCase())) break;
    shared.push(segment);
  }

  // A single path ends at a file; drop it so the prefix is a directory.
  if (paths.length === 1 && shared.length > 0 && /\.[A-Za-z0-9]+$/.test(shared[shared.length - 1])) {
    shared.pop();
  }
  // A drive letter alone is not a project.
  if (shared.length < 2) return '';

  return shared.join('\\');
}

// ─── Main Service ────────────────────────────────────────────────────────────

export class TokenTelemetryService {
  private homeDir: string;
  private fileStates: Map<string, FileState> = new Map();
  /** record id -> owning file, so a resumed or forked transcript never double-counts. */
  private recordOwner: Map<string, string> = new Map();
  private antigravityCache: Map<string, { mtimeMs: number; turn: TurnRecord | null }> =
    new Map();

  /**
   * Supplies calls measured by the metering proxy, for agents that keep no
   * usage log of their own. Without it only agents that log their own usage
   * are counted.
   */
  private meteredCalls: () => MeteredCallInput[] = () => [];

  /// [homeDir] exists so tests can point the scanners at a fixture tree; in the
  /// running gateway it is always the real home directory.
  constructor(_workspaceDir: string = process.cwd(), homeDir: string = os.homedir()) {
    this.homeDir = homeDir;
  }

  public useMeteredCalls(source: () => MeteredCallInput[]): void {
    this.meteredCalls = source;
  }

  /** Turns measured on the wire, shaped like the ones read from session logs. */
  private meteredTurns(): TurnRecord[] {
    return this.meteredCalls().map((call, index) => ({
      tsMs: call.atMs,
      agent: call.agent,
      // Each measured call stands alone; there is no session to group them by.
      sessionId: `metered:${call.agent}:${index}`,
      projectKey: call.projectKey,
      projectName: call.projectName ?? call.projectKey,
      model: call.model || 'unspecified',
      buckets: {
        inputTokens: call.inputTokens,
        outputTokens: call.outputTokens,
        cacheWrite5mTokens: call.cacheWrite5mTokens,
        cacheWrite1hTokens: call.cacheWrite1hTokens,
        cacheReadTokens: call.cacheReadTokens,
      },
      reportsTokens: true,
      sectionSegments: null,
    }));
  }

  // ─── Claude Code ───────────────────────────────────────────────────────────

  private claudeProjectsDir(): string {
    return path.join(this.homeDir, '.claude', 'projects');
  }

  private scanClaudeCode(): void {
    const root = this.claudeProjectsDir();
    if (!fs.existsSync(root)) return;

    let projectDirs: fs.Dirent[];
    try {
      projectDirs = fs.readdirSync(root, { withFileTypes: true }).filter(d => d.isDirectory());
    } catch (e) {
      console.error('[TOKEN TELEMETRY] Cannot read Claude Code projects directory:', e);
      return;
    }

    const seen = new Set<string>();

    for (const dir of projectDirs) {
      const dirPath = path.join(root, dir.name);
      let files: string[];
      try {
        files = fs.readdirSync(dirPath).filter(f => f.endsWith('.jsonl'));
      } catch { continue; }

      for (const file of files) {
        const filePath = path.join(dirPath, file);
        seen.add(filePath);
        this.ingestClaudeSessionFile(filePath, file.replace(/\.jsonl$/, ''));
      }
    }

    // Forget sessions whose transcript was deleted.
    for (const filePath of [...this.fileStates.keys()]) {
      if (!seen.has(filePath)) {
        this.releaseFileState(filePath, this.fileStates.get(filePath)!);
      }
    }
  }

  /**
   * Reads only the bytes appended since the last pass. Session transcripts grow
   * continuously while an agent works, so re-reading them in full every few
   * seconds does not scale, and would make "real time" mean "seconds behind" on
   * a long session.
   */
  private ingestClaudeSessionFile(filePath: string, sessionId: string): void {
    let stat: fs.Stats;
    try {
      stat = fs.statSync(filePath);
    } catch { return; }

    let state = this.fileStates.get(filePath);

    // A file that shrank was rewritten: drop what we derived from it and re-read.
    if (state && stat.size < state.offset) {
      this.releaseFileState(filePath, state);
      state = undefined;
    }

    if (!state) {
      state = {
        offset: 0,
        mtimeMs: 0,
        leftover: '',
        ownedIds: new Set(),
        projectPath: null,
        turns: [],
        prompts: [],
      };
      this.fileStates.set(filePath, state);
    }

    if (stat.size === state.offset && stat.mtimeMs === state.mtimeMs) return;

    let chunk = '';
    if (stat.size > state.offset) {
      let fd: number | null = null;
      try {
        fd = fs.openSync(filePath, 'r');
        const length = stat.size - state.offset;
        const buffer = Buffer.allocUnsafe(length);
        const read = fs.readSync(fd, buffer, 0, length, state.offset);
        chunk = buffer.subarray(0, read).toString('utf8');
        state.offset += read;
      } catch (e) {
        console.error(`[TOKEN TELEMETRY] Cannot read ${path.basename(filePath)}:`, e);
        return;
      } finally {
        if (fd !== null) { try { fs.closeSync(fd); } catch { /* already closed */ } }
      }
    }

    state.mtimeMs = stat.mtimeMs;

    const text = state.leftover + chunk;
    const lines = text.split('\n');
    // Whatever follows the final newline may be a half-written record, so it
    // waits for the next pass.
    state.leftover = lines.pop() ?? '';

    for (const line of lines) {
      if (!line.trim()) continue;
      this.ingestClaudeLine(line, filePath, state, sessionId);
    }
  }

  /** Claims a record for one file, so a copy of it elsewhere is ignored. */
  private claim(id: string, filePath: string, state: FileState): boolean {
    if (this.recordOwner.has(id)) return false;
    this.recordOwner.set(id, filePath);
    state.ownedIds.add(id);
    return true;
  }

  private ingestClaudeLine(
    line: string,
    filePath: string,
    state: FileState,
    sessionId: string,
  ): void {
    let entry: any;
    try {
      entry = JSON.parse(line);
    } catch {
      return;
    }

    // The session's own root, taken from the first `cwd` the transcript
    // records. Later records report wherever the agent's shell has walked to,
    // which is a subfolder of the same project rather than a different one.
    const cwd: string = entry?.cwd ?? '';
    if (!cwd) return;
    state.projectPath ??= cwd;
    const projectPath = state.projectPath;
    const projectKey = projectKeyForPath(projectPath);

    // A prompt a person typed. Tool results arrive as user-role records too,
    // but carry no human origin — only this marks the start of a run.
    if (entry.type === 'user' && entry.origin?.kind === 'human') {
      const tsMs = parseTimestamp(entry.timestamp);
      const id = `prompt:${entry.uuid ?? entry.promptId ?? ''}`;
      if (tsMs === null || id === 'prompt:') return;
      if (!this.claim(id, filePath, state)) return;
      state.prompts.push({ tsMs, projectKey });
      return;
    }

    const message = entry?.message;
    if (!message || message.role !== 'assistant') return;

    const usage = message.usage;
    if (!usage) return;

    const model: string = message.model ?? '';
    // Locally generated placeholder turns carry a synthetic model and no real spend.
    if (!model || model === '<synthetic>') return;

    const messageId: string = message.id ?? entry.requestId ?? entry.uuid;
    if (!messageId) return;
    if (!this.claim(messageId, filePath, state)) return;

    const cacheCreation = usage.cache_creation ?? {};
    const write1h = Number(cacheCreation.ephemeral_1h_input_tokens ?? 0);
    const write5mReported = Number(cacheCreation.ephemeral_5m_input_tokens ?? 0);
    const totalWrite = Number(usage.cache_creation_input_tokens ?? 0);
    // Fall back to the aggregate only when the per-TTL split is absent.
    const write5m = write5mReported || Math.max(0, totalWrite - write1h);

    const buckets: TokenBuckets = {
      inputTokens: Number(usage.input_tokens ?? 0),
      outputTokens: Number(usage.output_tokens ?? 0),
      cacheWrite5mTokens: write5m,
      cacheWrite1hTokens: write1h,
      cacheReadTokens: Number(usage.cache_read_input_tokens ?? 0),
    };
    if (isZero(buckets)) return;

    state.turns.push({
      tsMs: parseTimestamp(entry.timestamp) ?? 0,
      agent: 'claude_code',
      sessionId,
      projectKey,
      projectName: projectNameForPath(projectPath),
      model,
      buckets,
      reportsTokens: true,
      sectionSegments: sectionSegmentsFor(projectPath, message.content, cwd),
    });
  }

  private releaseFileState(filePath: string, state: FileState): void {
    for (const id of state.ownedIds) {
      if (this.recordOwner.get(id) === filePath) this.recordOwner.delete(id);
    }
    this.fileStates.delete(filePath);
  }

  // ─── Antigravity ───────────────────────────────────────────────────────────
  //
  // Antigravity session logs record steps, tool calls and the selected model,
  // but no token usage. The session is surfaced with its real project and model
  // and reportsTokens = false; estimating token counts from transcript length
  // would report a number the agent never measured.

  private antigravityBrainDirs(): string[] {
    return [
      path.join(this.homeDir, '.gemini', 'antigravity', 'brain'),
      path.join(this.homeDir, '.gemini', 'antigravity-cli', 'brain'),
      path.join(this.homeDir, '.gemini', 'antigravity-ide', 'brain'),
    ];
  }

  private scanAntigravity(): TurnRecord[] {
    const turns: TurnRecord[] = [];

    for (const brainDir of this.antigravityBrainDirs()) {
      if (!fs.existsSync(brainDir)) continue;

      let dirs: fs.Dirent[];
      try {
        dirs = fs.readdirSync(brainDir, { withFileTypes: true }).filter(d => d.isDirectory());
      } catch { continue; }

      for (const dir of dirs) {
        const overview = path.join(
          brainDir, dir.name, '.system_generated', 'logs', 'overview.txt',
        );

        let stat: fs.Stats;
        try {
          stat = fs.statSync(overview);
        } catch { continue; }

        // Antigravity rewrites the whole overview rather than appending, so it
        // is re-parsed on change rather than tailed — but only on change.
        const cached = this.antigravityCache.get(overview);
        if (cached && cached.mtimeMs === stat.mtimeMs) {
          if (cached.turn) turns.push(cached.turn);
          continue;
        }

        const turn = this.parseAntigravitySession(overview, dir.name);
        this.antigravityCache.set(overview, { mtimeMs: stat.mtimeMs, turn });
        if (turn) turns.push(turn);
      }
    }

    return turns;
  }

  private parseAntigravitySession(overviewPath: string, sessionId: string): TurnRecord | null {
    let content: string;
    try {
      content = fs.readFileSync(overviewPath, 'utf8');
    } catch { return null; }

    const paths: string[] = [];
    let model = '';
    let lastActivityMs: number | null = null;

    for (const line of content.split('\n')) {
      if (!line.trim()) continue;
      let step: any;
      try {
        step = JSON.parse(line);
      } catch { continue; }

      const tsMs = parseTimestamp(step.created_at);
      if (tsMs !== null && (lastActivityMs === null || tsMs > lastActivityMs)) {
        lastActivityMs = tsMs;
      }

      if (!model && typeof step.content === 'string') {
        // "...from None to Gemini 3.5 Flash (Medium). No need to comment..." —
        // the name ends at the parenthetical, the sentence, or the line.
        const match = step.content.match(/`Model Selection` from .*? to (.+?)(?:\s*\(|\.\s|\n|$)/);
        if (match) model = match[1].trim();
      }

      for (const call of step.tool_calls ?? []) {
        const args = call?.args ?? {};
        for (const value of Object.values(args)) {
          if (typeof value !== 'string') continue;
          const match = value.match(/[A-Za-z]:(?:\\\\|\\)[^"\n]*/);
          if (match) paths.push(match[0].replace(/\\\\/g, '\\').replace(/"/g, ''));
        }
      }
    }

    const projectPath = commonDirectoryPrefix(paths);
    if (!projectPath) return null;

    return {
      tsMs: lastActivityMs ?? 0,
      agent: 'antigravity',
      sessionId,
      projectKey: projectKeyForPath(projectPath),
      projectName: projectNameForPath(projectPath),
      model: model || 'unspecified',
      buckets: emptyBuckets(),
      reportsTokens: false,
      sectionSegments: [],
    };
  }

  // ─── Aggregation ───────────────────────────────────────────────────────────

  private collect(): { turns: TurnRecord[]; prompts: PromptMarker[] } {
    this.scanClaudeCode();
    const turns: TurnRecord[] = [];
    const prompts: PromptMarker[] = [];
    for (const state of this.fileStates.values()) {
      turns.push(...state.turns);
      prompts.push(...state.prompts);
    }
    turns.push(...this.scanAntigravity());
    turns.push(...this.meteredTurns());
    return { turns, prompts };
  }

  public listProjects(): ProjectIndexEntry[] {
    return this.buildProjectIndex(this.collect().turns);
  }

  public getSummary(filter: TelemetryFilter = {}): TelemetrySummary {
    const { turns: allTurns, prompts: allPrompts } = this.collect();
    const projectIndex = this.buildProjectIndex(allTurns);

    const wantedKey = this.resolveFilterKey(filter, projectIndex);
    const turns = wantedKey ? allTurns.filter(t => t.projectKey === wantedKey) : allTurns;
    const prompts = wantedKey
      ? allPrompts.filter(p => p.projectKey === wantedKey)
      : allPrompts;

    const totals = blankTotals();
    const byModel: Record<string, ModelTelemetrySummary> = {};
    const byAgent: Record<string, AgentTelemetrySummary> = {};
    const byProject: Record<string, ProjectBreakdown> = {};
    const bySection: Record<string, SectionBreakdown> = {};
    const sectionDepth = chooseSectionDepth(turns);
    const sessions = new Set<string>();
    const agentSessions: Record<string, Set<string>> = {};
    const agentProjectSessions: Record<string, Set<string>> = {};
    const projectSessions: Record<string, Set<string>> = {};
    let lastActivityMs: number | null = null;

    for (const turn of turns) {
      const { cost, pricingKnown } = bucketCost(turn.model, turn.buckets);
      const priced = pricingKnown || isZero(turn.buckets);
      const sessionRef = `${turn.agent}:${turn.sessionId}`;
      sessions.add(sessionRef);
      if (turn.tsMs > 0 && (lastActivityMs === null || turn.tsMs > lastActivityMs)) {
        lastActivityMs = turn.tsMs;
      }

      addBuckets(totals, turn.buckets);
      totals.estimatedCostUsd += cost;
      if (!priced) totals.pricingKnown = false;

      // Per model.
      if (!byModel[turn.model]) {
        byModel[turn.model] = {
          ...blankTotals(),
          model: turn.model,
          displayName: formatModelDisplayName(turn.model),
        };
      }
      const modelEntry = byModel[turn.model];
      addBuckets(modelEntry, turn.buckets);
      modelEntry.estimatedCostUsd += cost;
      if (!priced) modelEntry.pricingKnown = false;

      // Per agent.
      if (!byAgent[turn.agent]) {
        byAgent[turn.agent] = {
          ...blankTotals(),
          agent: turn.agent,
          displayName: formatAgentDisplayName(turn.agent),
          sessionCount: 0,
          models: [],
          logSource: agentLogSource(turn.agent),
          tokenReportingSupported: turn.reportsTokens,
          projects: {},
        };
        agentSessions[turn.agent] = new Set();
      }
      const agent = byAgent[turn.agent];
      addBuckets(agent, turn.buckets);
      agent.estimatedCostUsd += cost;
      if (!priced) agent.pricingKnown = false;
      if (!agent.models.includes(turn.model)) agent.models.push(turn.model);
      agentSessions[turn.agent].add(sessionRef);

      // Per agent, per project.
      const projLabel = turn.projectName;
      if (!agent.projects[projLabel]) {
        agent.projects[projLabel] = {
          ...blankTotals(),
          project: projLabel,
          projectKey: turn.projectKey,
          sessionCount: 0,
          lastActivity: null,
        };
        agentProjectSessions[`${turn.agent}::${projLabel}`] = new Set();
      }
      const agentProject = agent.projects[projLabel];
      addBuckets(agentProject, turn.buckets);
      agentProject.estimatedCostUsd += cost;
      if (!priced) agentProject.pricingKnown = false;
      agentProject.lastActivity =
        this.laterIso(agentProject.lastActivity, turn.tsMs);
      agentProjectSessions[`${turn.agent}::${projLabel}`].add(sessionRef);

      // Per project.
      if (!byProject[projLabel]) {
        byProject[projLabel] = {
          ...blankTotals(),
          project: projLabel,
          projectKey: turn.projectKey,
          sessionCount: 0,
          lastActivity: null,
        };
        projectSessions[projLabel] = new Set();
      }
      const project = byProject[projLabel];
      addBuckets(project, turn.buckets);
      project.estimatedCostUsd += cost;
      if (!priced) project.pricingKnown = false;
      project.lastActivity = this.laterIso(project.lastActivity, turn.tsMs);
      projectSessions[projLabel].add(sessionRef);

      // Per section of the project's own codebase.
      const label = sectionLabel(turn.sectionSegments, sectionDepth);
      if (!bySection[label]) {
        bySection[label] = {
          ...blankTotals(),
          section: label,
          turnCount: 0,
          lastActivity: null,
        };
      }
      const section = bySection[label];
      addBuckets(section, turn.buckets);
      section.estimatedCostUsd += cost;
      if (!priced) section.pricingKnown = false;
      section.turnCount += 1;
      section.lastActivity = this.laterIso(section.lastActivity, turn.tsMs);
    }

    for (const key of Object.keys(byModel)) finalise(byModel[key]);
    for (const key of Object.keys(byAgent)) {
      const agent = byAgent[key];
      agent.sessionCount = agentSessions[key]?.size ?? 0;
      for (const projKey of Object.keys(agent.projects)) {
        agent.projects[projKey].sessionCount =
          agentProjectSessions[`${key}::${projKey}`]?.size ?? 0;
        finalise(agent.projects[projKey]);
      }
      finalise(agent);
    }
    for (const key of Object.keys(byProject)) {
      byProject[key].sessionCount = projectSessions[key]?.size ?? 0;
      finalise(byProject[key]);
    }
    for (const key of Object.keys(bySection)) finalise(bySection[key]);
    finalise(totals);

    const scopeName = wantedKey
      ? (projectIndex.find(p => p.projectKey === wantedKey)?.projectName
        ?? filter.projectName
        ?? null)
      : null;

    return {
      ...totals,
      scope: { projectKey: wantedKey, projectName: scopeName },
      currentRun: this.buildCurrentRun(turns, prompts),
      bySection,
      byModel,
      byAgent,
      byProject,
      projects: projectIndex,
      sessionCount: sessions.size,
      activeAgents: Object.values(byAgent).map(a => a.displayName),
      lastActivity: isoOrNull(lastActivityMs),
      lastUpdated: new Date().toISOString(),
    };
  }

  /**
   * Everything spent since the newest user prompt in scope.
   *
   * This is the counter that starts at zero when a person asks for something
   * and climbs while the agent works on it, as distinct from the project's
   * all-time totals.
   */
  private buildCurrentRun(turns: TurnRecord[], prompts: PromptMarker[]): RunSummary | null {
    if (prompts.length === 0) return null;

    let startedAtMs = prompts[0].tsMs;
    for (const prompt of prompts) {
      if (prompt.tsMs > startedAtMs) startedAtMs = prompt.tsMs;
    }

    const runTotals = blankTotals();
    const models: string[] = [];
    let lastActivityMs: number | null = null;
    let turnCount = 0;

    for (const turn of turns) {
      if (turn.tsMs < startedAtMs) continue;
      const { cost, pricingKnown } = bucketCost(turn.model, turn.buckets);
      addBuckets(runTotals, turn.buckets);
      runTotals.estimatedCostUsd += cost;
      if (!pricingKnown && !isZero(turn.buckets)) runTotals.pricingKnown = false;
      if (!models.includes(turn.model)) models.push(turn.model);
      if (lastActivityMs === null || turn.tsMs > lastActivityMs) lastActivityMs = turn.tsMs;
      turnCount += 1;
    }

    finalise(runTotals);
    // A record stamped in the future (a clock that ran ahead) must not read as
    // "working right now" forever, so the gap has to be non-negative too.
    const sinceLastMs = lastActivityMs === null ? null : Date.now() - lastActivityMs;

    return {
      ...runTotals,
      startedAt: new Date(startedAtMs).toISOString(),
      lastActivity: isoOrNull(lastActivityMs),
      isActive: sinceLastMs !== null && sinceLastMs >= 0 && sinceLastMs <= RUN_ACTIVE_WINDOW_MS,
      elapsedMs: Math.max(0, (lastActivityMs ?? startedAtMs) - startedAtMs),
      models,
      turnCount,
    };
  }

  private laterIso(current: string | null, tsMs: number): string | null {
    if (tsMs <= 0) return current;
    if (current === null) return new Date(tsMs).toISOString();
    return Date.parse(current) >= tsMs ? current : new Date(tsMs).toISOString();
  }

  /**
   * Resolves the requested scope to a project key. An explicit key wins; a name
   * is matched exactly, then case-insensitively. A request that matches nothing
   * still scopes, so the caller sees an empty project rather than every
   * project's totals added together.
   */
  private resolveFilterKey(
    filter: TelemetryFilter,
    projects: ProjectIndexEntry[],
  ): string | null {
    if (filter.projectKey) return filter.projectKey;

    const name = filter.projectName?.trim();
    if (!name || name.toUpperCase() === 'ALL') return null;

    const exact = projects.find(p => p.projectName === name);
    if (exact) return exact.projectKey;

    const lower = name.toLowerCase();
    const insensitive = projects.find(p => p.projectName.toLowerCase() === lower);
    if (insensitive) return insensitive.projectKey;

    return `unmatched:${name}`;
  }

  private buildProjectIndex(turns: TurnRecord[]): ProjectIndexEntry[] {
    const index: Record<string, ProjectIndexEntry> = {};
    const sessionsByProject: Record<string, Set<string>> = {};

    for (const turn of turns) {
      if (!index[turn.projectKey]) {
        index[turn.projectKey] = {
          projectKey: turn.projectKey,
          projectName: turn.projectName,
          sessionCount: 0,
          totalTokens: 0,
          estimatedCostUsd: 0,
          lastActivity: null,
          agents: [],
        };
        sessionsByProject[turn.projectKey] = new Set();
      }
      const entry = index[turn.projectKey];
      const { cost } = bucketCost(turn.model, turn.buckets);
      entry.totalTokens +=
        turn.buckets.inputTokens + turn.buckets.outputTokens +
        turn.buckets.cacheWrite5mTokens + turn.buckets.cacheWrite1hTokens;
      entry.estimatedCostUsd += cost;
      entry.lastActivity = this.laterIso(entry.lastActivity, turn.tsMs);
      if (!entry.agents.includes(turn.agent)) entry.agents.push(turn.agent);
      sessionsByProject[turn.projectKey].add(`${turn.agent}:${turn.sessionId}`);
    }

    return Object.values(index)
      .map(entry => {
        entry.sessionCount = sessionsByProject[entry.projectKey].size;
        entry.estimatedCostUsd = Number(entry.estimatedCostUsd.toFixed(6));
        return entry;
      })
      .sort((a, b) => b.totalTokens - a.totalTokens);
  }

  /** Directories whose contents should trigger a re-scan. */
  public watchRoots(): string[] {
    return [this.claudeProjectsDir(), ...this.antigravityBrainDirs()]
      .filter(dir => fs.existsSync(dir));
  }
}
