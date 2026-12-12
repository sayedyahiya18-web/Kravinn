import { execFile } from 'child_process';
import * as crypto from 'crypto';
import { Dirent } from 'fs';
import * as fs from 'fs/promises';
import * as path from 'path';
import { promisify } from 'util';

const run = promisify(execFile);

/**
 * Reads the open workspace and reports what is in it.
 *
 * Every number here is measured from the folder. A check the workspace cannot
 * answer produces nothing rather than a placeholder: a figure invented to fill
 * a panel looks exactly like a real one on the phone, and the desktop app
 * shipped three features that way before they were taken out.
 */

/** Directories no scan walks into. */
const IGNORED = new Set([
  'node_modules', '.git', 'build', '.dart_tool', 'dist', '.next', 'out',
  'vendor', '__pycache__', '.venv', 'venv', 'target', '.gradle', 'pods',
  'coverage', '.idea', '.vscode', 'ephemeral', '.kravinn',
]);

const TEXT_EXTENSIONS = new Set([
  'ts', 'tsx', 'js', 'jsx', 'mjs', 'cjs', 'dart', 'py', 'rs', 'go', 'java',
  'kt', 'swift', 'rb', 'php', 'cs', 'c', 'h', 'cpp', 'hpp', 'css', 'scss',
  'html', 'json', 'yaml', 'yml', 'md', 'sh', 'sql', 'toml', 'xml',
]);

/** Ceilings, so a folder that is not a project cannot stall or exhaust us. */
const MAX_FILES = 20000;
const MAX_DEPTH = 24;
const MAX_FILE_BYTES = 2 * 1024 * 1024;
const MAX_DURATION_MS = 20000;

export interface FileChange {
  path: string;
  size: number;
  modified: string;
}

export interface ProjectDetails {
  projectKey: string;
  projectPath: string;
  projectName: string;
  techStack: string;
  totalFiles: number;
  totalLinesOfCode: number;
  totalSizeInBytes: number;
  keyFiles: string[];
  filesByExtension: Record<string, number>;
  recentModifications: FileChange[];
  gitInfo: Record<string, unknown>;
  gitCommits: Array<Record<string, string>>;
  scannedAt: string;
}

/** The handle the phone uses for a folder: stable, and not the path itself. */
export function projectKey(projectPath: string): string {
  const normalised = projectPath.replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase();
  return crypto.createHash('sha256').update(normalised, 'utf8').digest('hex').slice(0, 16);
}

export async function scan(projectPath: string): Promise<ProjectDetails> {
  const deadline = Date.now() + MAX_DURATION_MS;

  const files: Array<{ rel: string; size: number; modified: Date }> = [];
  await walk(projectPath, projectPath, 0, files, deadline);

  let totalSizeInBytes = 0;
  let totalLinesOfCode = 0;
  const filesByExtension: Record<string, number> = {};

  for (const file of files) {
    totalSizeInBytes += file.size;
    const ext = path.extname(file.rel).replace('.', '').toLowerCase();
    if (ext) {
      filesByExtension[ext] = (filesByExtension[ext] ?? 0) + 1;
    }
    if (file.size < MAX_FILE_BYTES && TEXT_EXTENSIONS.has(ext)) {
      totalLinesOfCode += await countLines(path.join(projectPath, file.rel));
    }
  }

  const recentModifications = [...files]
    .sort((a, b) => b.modified.getTime() - a.modified.getTime())
    .slice(0, 100)
    .map((f) => ({
      path: f.rel,
      size: f.size,
      modified: f.modified.toISOString(),
    }));

  const keyFiles = files
    .filter((f) => !f.rel.includes('/') && isManifest(path.basename(f.rel)))
    .map((f) => f.rel);

  const { gitInfo, gitCommits } = await gitTelemetry(projectPath);

  return {
    projectKey: projectKey(projectPath),
    projectPath,
    projectName: path.basename(projectPath) || projectPath,
    techStack: await detectStack(projectPath, keyFiles),
    totalFiles: files.length,
    totalLinesOfCode,
    totalSizeInBytes,
    keyFiles,
    filesByExtension,
    recentModifications,
    gitInfo,
    gitCommits,
    scannedAt: new Date().toISOString(),
  };
}

/**
 * Pruned as it descends, so the cost tracks the user's code, not their deps.
 *
 * Every filesystem call here is asynchronous and awaited, which is what keeps
 * a large folder from freezing the extension host: the scan gets slower, the
 * editor does not stop. The desktop build ran the same walk synchronously on
 * its UI thread, and Store certification recorded the result as a crash.
 */
async function walk(
  root: string,
  dir: string,
  depth: number,
  out: Array<{ rel: string; size: number; modified: Date }>,
  deadline: number,
): Promise<void> {
  if (depth > MAX_DEPTH || out.length >= MAX_FILES || Date.now() > deadline) {
    return;
  }

  let entries: Dirent[];
  try {
    entries = await fs.readdir(dir, { withFileTypes: true });
  } catch {
    // One unreadable directory is not a reason to abandon the scan.
    return;
  }

  for (const entry of entries) {
    if (out.length >= MAX_FILES || Date.now() > deadline) {
      return;
    }
    const full = path.join(dir, entry.name);

    if (entry.isDirectory()) {
      if (IGNORED.has(entry.name.toLowerCase())) {
        continue;
      }
      await walk(root, full, depth + 1, out, deadline);
      continue;
    }
    if (!entry.isFile()) {
      // Symlinks are not followed: a link out of the workspace is not part of
      // the workspace.
      continue;
    }

    try {
      const stat = await fs.stat(full);
      out.push({
        rel: path.relative(root, full).replace(/\\/g, '/'),
        size: stat.size,
        modified: stat.mtime,
      });
    } catch {
      // A file that cannot be stat'd cannot be reported on.
    }
  }
}

/**
 * Lines in a file, counted the way the desktop app counts them.
 *
 * Dart's `readAsLines` does not report a trailing empty line after the final
 * newline, so "a\nb\n" is two lines, not three. Counting differently here
 * would make the same folder report different totals depending on which
 * Kravinn was watching it.
 */
async function countLines(file: string): Promise<number> {
  try {
    const text = await fs.readFile(file, 'utf8');
    if (!text) {
      return 0;
    }
    let newlines = 0;
    for (let i = 0; i < text.length; i++) {
      if (text.charCodeAt(i) === 10) {
        newlines++;
      }
    }
    return text.endsWith('\n') ? newlines : newlines + 1;
  } catch {
    return 0;
  }
}

function isManifest(name: string): boolean {
  return [
    'package.json', 'pubspec.yaml', 'cargo.toml', 'go.mod', 'pyproject.toml',
    'requirements.txt', 'gemfile', 'pom.xml', 'build.gradle', 'composer.json',
    'tsconfig.json', 'dockerfile', 'readme.md',
  ].includes(name.toLowerCase());
}

async function detectStack(projectPath: string, keyFiles: string[]): Promise<string> {
  const has = (name: string) => keyFiles.some((f) => f.toLowerCase() === name);
  const pkg = await readJson(path.join(projectPath, 'package.json'));
  const deps: Record<string, unknown> = {
    ...(pkg?.dependencies as object ?? {}),
    ...(pkg?.devDependencies as object ?? {}),
  };

  const flutter = has('pubspec.yaml');
  const node = has('package.json');

  if (flutter && node) {
    return 'Flutter Cross-Platform / Node.js & Web Backend';
  }
  if (flutter) {
    return 'Flutter / Dart Architecture';
  }
  if ('next' in deps) {
    return 'Next.js Full-Stack App';
  }
  if ('react' in deps && 'express' in deps) {
    return 'React Frontend / Express.js Backend';
  }
  if ('react' in deps) {
    return 'React / Web Frontend';
  }
  if ('vue' in deps) {
    return 'Vue.js / Web Frontend';
  }
  if ('express' in deps || node) {
    return 'Node.js / Express Backend';
  }
  if (has('cargo.toml')) {
    return 'Rust Native Application';
  }
  if (has('go.mod')) {
    return 'Go Service Engine';
  }
  if (has('pyproject.toml') || has('requirements.txt')) {
    return 'Python Engine & API Service';
  }
  return 'Generic';
}

async function readJson(file: string): Promise<Record<string, unknown> | null> {
  try {
    return JSON.parse(await fs.readFile(file, 'utf8')) as Record<string, unknown>;
  } catch {
    return null;
  }
}

async function git(projectPath: string, args: string[]): Promise<string | null> {
  try {
    const { stdout } = await run('git', args, {
      cwd: projectPath,
      timeout: 5000,
      windowsHide: true,
    });
    return stdout.trim();
  } catch {
    // No git on the machine, or not a repository. Either way there is nothing
    // to report, and nothing to invent.
    return null;
  }
}

async function gitTelemetry(projectPath: string): Promise<{
  gitInfo: Record<string, unknown>;
  gitCommits: Array<Record<string, string>>;
}> {
  const inside = await git(projectPath, ['rev-parse', '--is-inside-work-tree']);
  if (inside !== 'true') {
    return { gitInfo: { hasGit: false }, gitCommits: [] };
  }

  const gitInfo: Record<string, unknown> = { hasGit: true };

  const branch = await git(projectPath, ['rev-parse', '--abbrev-ref', 'HEAD']);
  if (branch) {
    gitInfo.branch = branch;
  }

  const status = await git(projectPath, ['status', '--porcelain']);
  if (status !== null) {
    const lines = status ? status.split('\n') : [];
    gitInfo.uncommittedCount = lines.length;
    gitInfo.isClean = lines.length === 0;
  }

  const commits: Array<Record<string, string>> = [];
  // `-- .` keeps the log to commits that touched this folder, so a project
  // inside a shared repository never reports a sibling project's work.
  const log = await git(projectPath, [
    'log', '-20', '--pretty=format:%h|%an|%s|%ad', '--date=short', '--', '.',
  ]);
  if (log) {
    for (const line of log.split('\n')) {
      const parts = line.split('|');
      if (parts.length >= 4) {
        commits.push({
          hash: parts[0],
          author: parts[1],
          message: parts[2],
          date: parts[3],
        });
      }
    }
  }
  if (commits.length > 0) {
    gitInfo.latestCommit = commits[0];
  }

  return { gitInfo, gitCommits: commits };
}
