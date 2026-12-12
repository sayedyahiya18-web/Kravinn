// Renders the privacy notice into a hosted page.
//
// The Microsoft Store and Google Play both require a privacy policy at a public
// URL. The source of truth is kravinn/PRIVACY.md, and this generates the page
// from it so the hosted document cannot drift from the one in the repository —
// the same reason download-manifest.json is generated rather than hand-typed.
//
// Run: node scripts/build-legal.mjs   (also runs as part of `npm run build`)

import {
  readFileSync,
  writeFileSync,
  mkdirSync,
  statSync,
  existsSync,
} from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const source = resolve(here, '..', '..', 'PRIVACY.md');
const target = resolve(here, '..', 'public', 'privacy.html');

const escapeHtml = (text) =>
  text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');

// Only the constructs PRIVACY.md actually uses: headings, bullets, tables,
// bold and inline code. Anything else is left as plain text rather than
// half-rendered.
const inline = (text) =>
  escapeHtml(text)
    .replace(/`([^`]+)`/g, '<code>$1</code>')
    .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');

const splitRow = (line) =>
  line
    .trim()
    .replace(/^\|/, '')
    .replace(/\|$/, '')
    .split('|')
    .map((cell) => cell.trim());

const isDivider = (line) => /^\|[\s:|-]+\|$/.test(line.trim());

function render(markdown) {
  const lines = markdown.split(/\r?\n/);
  const out = [];
  let list = null;
  let paragraph = [];

  const closeList = () => {
    if (list) {
      out.push('<ul>' + list.join('') + '</ul>');
      list = null;
    }
  };

  const closeParagraph = () => {
    if (paragraph.length) {
      out.push('<p>' + inline(paragraph.join(' ')) + '</p>');
      paragraph = [];
    }
  };

  const closeAll = () => {
    closeParagraph();
    closeList();
  };

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const trimmed = line.trim();

    if (!trimmed) {
      closeAll();
      continue;
    }

    const heading = /^(#{1,4})\s+(.*)$/.exec(trimmed);
    if (heading) {
      closeAll();
      const level = heading[1].length;
      out.push(`<h${level}>${inline(heading[2])}</h${level}>`);
      continue;
    }

    if (trimmed.startsWith('|')) {
      closeAll();
      const rows = [];
      while (i < lines.length && lines[i].trim().startsWith('|')) {
        if (!isDivider(lines[i])) rows.push(splitRow(lines[i]));
        i++;
      }
      i--;
      if (rows.length) {
        const [head, ...body] = rows;
        out.push(
          '<div class="scroll"><table><thead><tr>' +
            head.map((c) => `<th>${inline(c)}</th>`).join('') +
            '</tr></thead><tbody>' +
            body
              .map(
                (row) =>
                  '<tr>' + row.map((c) => `<td>${inline(c)}</td>`).join('') + '</tr>',
              )
              .join('') +
            '</tbody></table></div>',
        );
      }
      continue;
    }

    if (trimmed.startsWith('- ')) {
      closeParagraph();
      // A wrapped bullet continues the one above it.
      const item = [trimmed.slice(2)];
      while (
        i + 1 < lines.length &&
        /^\s{2,}\S/.test(lines[i + 1]) &&
        !lines[i + 1].trim().startsWith('- ')
      ) {
        item.push(lines[i + 1].trim());
        i++;
      }
      list = list || [];
      list.push('<li>' + inline(item.join(' ')) + '</li>');
      continue;
    }

    closeList();
    paragraph.push(trimmed);
  }

  closeAll();
  return out.join('\n');
}

// The source lives outside this directory, in the repository root. A local
// build regenerates the page from it; a hosted build (Vercel uploads only this
// folder) will not find it and must use the page generated on the last local
// build, which ships in public/. Failing the whole deploy over a file that is
// deliberately out of scope was worse than either.
if (!existsSync(source)) {
  if (existsSync(target)) {
    console.warn(
      `privacy source not reachable from here (${source}).\n` +
        '  Using the page already in public/, generated on the last local build.\n' +
        '  Run this locally after editing PRIVACY.md so the hosted page keeps up.',
    );
    process.exit(0);
  }

  // No source and no previously generated page: there would be nothing to
  // host, and a privacy policy is a submission requirement. Fail loudly.
  console.error(
    `privacy source not found (${source}) and no generated page in public/.`,
  );
  process.exit(1);
}

const markdown = readFileSync(source, 'utf8');
const body = render(markdown);
const updated = statSync(source).mtime.toISOString().slice(0, 10);

const page = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Kravinn privacy notice</title>
<meta name="description" content="What Kravinn reads, what it stores, and what never leaves your machine.">
<style>
  :root {
    color-scheme: dark;
    --bg: #08090b;
    --panel: #0e1013;
    --ink: #e8eaed;
    --ink-soft: #9aa0a6;
    --line: #1f2226;
    --code: #12151a;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    background: var(--bg);
    color: var(--ink);
    font: 16px/1.65 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
    -webkit-font-smoothing: antialiased;
  }
  main { max-width: 46rem; margin: 0 auto; padding: 4rem 1.5rem 6rem; }
  a { color: var(--ink); text-decoration: underline; text-underline-offset: 2px; }
  h1 { font-size: 1.9rem; line-height: 1.2; letter-spacing: -0.02em; margin: 0 0 0.5rem; }
  h2 {
    font-size: 1.15rem; letter-spacing: -0.01em; margin: 2.75rem 0 0.75rem;
    padding-top: 1.5rem; border-top: 1px solid var(--line);
  }
  h3 { font-size: 1rem; margin: 1.75rem 0 0.5rem; }
  p, li { color: var(--ink); }
  p { margin: 0 0 1rem; }
  ul { margin: 0 0 1rem; padding-left: 1.25rem; }
  li { margin-bottom: 0.4rem; }
  strong { font-weight: 600; }
  code {
    background: var(--code); border: 1px solid var(--line); border-radius: 4px;
    padding: 0.1em 0.35em; font-size: 0.87em;
    font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  }
  .scroll { overflow-x: auto; margin: 0 0 1.25rem; }
  table { border-collapse: collapse; width: 100%; font-size: 0.9rem; }
  th, td { text-align: left; padding: 0.6rem 0.75rem; border-bottom: 1px solid var(--line); vertical-align: top; }
  th { color: var(--ink-soft); font-weight: 600; white-space: nowrap; }
  .meta { color: var(--ink-soft); font-size: 0.85rem; margin: 0 0 3rem; }
  .home { display: inline-block; margin-bottom: 2.5rem; color: var(--ink-soft); font-size: 0.85rem; }
  footer { margin-top: 4rem; padding-top: 1.5rem; border-top: 1px solid var(--line); color: var(--ink-soft); font-size: 0.85rem; }
</style>
</head>
<body>
<main>
  <a class="home" href="/">&larr; Kravinn</a>
${body}
  <footer>
    <p>Last updated ${updated}. This page is generated from PRIVACY.md in the
    Kravinn repository, so it says the same thing the shipped app says.</p>
  </footer>
</main>
</body>
</html>
`;

mkdirSync(dirname(target), { recursive: true });
writeFileSync(target, page, 'utf8');

console.log(`privacy page written: ${join('public', 'privacy.html')}`);
console.log(`  source   ${source}`);
console.log(`  updated  ${updated}`);
console.log(`  size     ${(Buffer.byteLength(page) / 1024).toFixed(1)} KB`);
