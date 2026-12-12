import * as fs from 'fs/promises';
import * as path from 'path';

/**
 * The one path by which file contents may leave the editor.
 *
 * The phone sees metadata — names, counts, history — never code. Lessons are
 * the exception, and an opt-in one: to explain the code the agents wrote,
 * the model has to read it. The user turns that on here, in the editor, on
 * the machine the files live on; it is off until they do.
 *
 * Even on, what leaves is bounded: only source files, only up to a size, a
 * bounded number per request, and every one scrubbed of anything credential
 * shaped. A lesson may ask for the recently changed files or walk the whole
 * workspace a batch at a time, skipping what earlier lessons covered; the
 * same limits hold either way and nothing else in the workspace is sent.
 */

export const RECENT_DAYS = 7;
export const MAX_FILE_BYTES = 40 * 1024;
export const MAX_TOTAL_BYTES = 300 * 1024;
export const MAX_FILES = 25;

const SOURCE_EXTENSIONS = new Set([
  'dart', 'ts', 'tsx', 'js', 'jsx', 'mjs', 'py', 'rs', 'go', 'java', 'kt',
  'swift', 'rb', 'php', 'cs', 'c', 'h', 'cpp', 'hpp', 'css', 'scss', 'html',
  'sql', 'sh',
]);

const IGNORED = new Set([
  'node_modules', '.git', 'build', '.dart_tool', 'dist', '.next', 'out',
  'vendor', '__pycache__', '.venv', 'venv', 'target', '.gradle', 'pods',
  'coverage', '.idea', '.vscode', 'ephemeral', '.kravinn',
]);

/** Names that hold credentials by convention, whatever their extension. */
const NEVER_SHARED = new Set([
  '.env', '.env.local', '.env.production', 'secrets.json', 'credentials.json',
  'service-account.json', 'firebase_options.dart', 'google-services.json',
  'googleservice-info.plist', 'id_rsa', 'id_ed25519',
]);

/** Strips anything that looks like a key or token out of source text. */
export function scrubSecrets(text: string): string {
  return text
    .replace(/(['"]?\b(?:api[_-]?key|secret|token|password|passwd|pwd|credential|private[_-]?key|access[_-]?key|auth)\b['"]?\s*[:=]\s*)(['"]?)([^\s'",;]{6,})/gi, '$1$2[redacted]')
    .replace(/\bsk-ant-[A-Za-z0-9_-]{10,}/g, '[redacted]')
    .replace(/\bsk-[A-Za-z0-9_-]{20,}/g, '[redacted]')
    .replace(/\bgsk_[A-Za-z0-9_-]{20,}/g, '[redacted]')
    .replace(/\bxai-[A-Za-z0-9_-]{20,}/g, '[redacted]')
    .replace(/\b(sk|pk|rk)_(live|test)_[A-Za-z0-9]{8,}\b/g, '[redacted]')
    .replace(/\bgh[pousr]_[A-Za-z0-9]{20,}\b/g, '[redacted]')
    .replace(/\bAKIA[0-9A-Z]{16}\b/g, '[redacted]')
    .replace(/\bAIza[0-9A-Za-z_-]{30,}\b/g, '[redacted]')
    .replace(/\bxox[baprs]-[A-Za-z0-9-]{10,}\b/g, '[redacted]')
    .replace(/\bey[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b/g, '[redacted]')
    .replace(/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----/g, '[redacted]');
}

export interface LessonSource {
  path: string;
  modified: string;
  size: number;
  content: string;
}

export interface LessonSources {
  status: 'ok' | 'source_export_off' | 'no_project';
  scope?: 'recent' | 'all';
  window?: number | null;
  truncated?: boolean;
  /** Eligible files left after this batch, so the phone can show progress. */
  remaining?: number;
  files: LessonSource[];
}

export interface LessonRequest {
  /** `recent`: changed in the last week, newest first. `all`: the whole codebase in path order. */
  scope?: 'recent' | 'all';
  /** Paths earlier lessons already covered; left out so the walk moves on. */
  exclude?: string[];
}

/**
 * Source files under [root], bounded and scrubbed. Empty, and says so, when
 * [enabled] is false.
 */
export async function collectLessonSources(
  root: string,
  enabled: boolean,
  request: LessonRequest = {},
): Promise<LessonSources> {
  const recentOnly = request.scope !== 'all';
  const exclude = new Set(request.exclude ?? []);
  if (!enabled) {
    return { status: 'source_export_off', files: [] };
  }
  try {
    await fs.access(root);
  } catch {
    return { status: 'no_project', files: [] };
  }

  const cutoff = Date.now() - RECENT_DAYS * 24 * 60 * 60 * 1000;
  const candidates: Array<{ rel: string; full: string; modified: Date; size: number }> = [];

  async function walk(dir: string, depth: number): Promise<void> {
    if (depth > 24) {
      return;
    }
    let entries;
    try {
      entries = await fs.readdir(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) {
        if (!IGNORED.has(entry.name.toLowerCase())) {
          await walk(full, depth + 1);
        }
        continue;
      }
      if (!entry.isFile()) {
        continue;
      }
      const name = entry.name.toLowerCase();
      if (NEVER_SHARED.has(name)) {
        continue;
      }
      const ext = name.includes('.') ? name.split('.').pop()! : '';
      if (!SOURCE_EXTENSIONS.has(ext)) {
        continue;
      }
      let stat;
      try {
        stat = await fs.stat(full);
      } catch {
        continue;
      }
      if ((recentOnly && stat.mtimeMs < cutoff) || stat.size === 0 || stat.size > MAX_FILE_BYTES) {
        continue;
      }
      const rel = path.relative(root, full).replace(/\\/g, '/');
      if (exclude.has(rel)) {
        continue;
      }
      candidates.push({
        rel,
        full,
        modified: stat.mtime,
        size: stat.size,
      });
    }
  }

  await walk(root, 0);
  if (recentOnly) {
    candidates.sort((a, b) => b.modified.getTime() - a.modified.getTime());
  } else {
    candidates.sort((a, b) => (a.rel < b.rel ? -1 : a.rel > b.rel ? 1 : 0));
  }

  const files: LessonSource[] = [];
  let total = 0;
  let truncated = false;
  for (const c of candidates) {
    if (files.length >= MAX_FILES || total + c.size > MAX_TOTAL_BYTES) {
      truncated = true;
      break;
    }
    let content: string;
    try {
      content = await fs.readFile(c.full, 'utf8');
    } catch {
      continue;
    }
    total += c.size;
    files.push({
      path: c.rel,
      modified: c.modified.toISOString(),
      size: c.size,
      content: scrubSecrets(content),
    });
  }

  return {
    status: 'ok',
    scope: recentOnly ? 'recent' : 'all',
    window: recentOnly ? RECENT_DAYS : null,
    truncated,
    remaining: candidates.length - files.length,
    files,
  };
}
