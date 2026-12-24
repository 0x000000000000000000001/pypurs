#!/usr/bin/env node
// Fetch pinned `pypurs-*` library checkouts listed in `bootstrap-sources.json`
// (for CI or fresh machines once repos are published on GitHub).
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');

function parseArg(name, fallback) {
  const idx = process.argv.indexOf(name);
  return idx >= 0 && idx + 1 < process.argv.length ? process.argv[idx + 1] : fallback;
}

const CORE_LIBS = new Set([
  'prelude',
  'effect',
  'console',
  'arrays',
  'strings',
  'integers',
  'numbers',
  'foldable-traversable',
  'record',
  'lazy',
  'refs',
  'st',
  'exceptions',
  'functions',
  'enums',
  'unsafe-coerce',
  'partial',
  'foreign',
  'foreign-object',
  'assert',
  'aff',
  'datetime',
  'now',
  'random',
]);

const destDir = path.resolve(parseArg('--dest', path.resolve(ROOT, '..')));
const only = parseArg('--only', 'all');
const concurrency = Math.max(1, Number(parseArg('--jobs', '8')) || 8);

const sources = JSON.parse(fs.readFileSync(path.join(ROOT, 'bootstrap-sources.json'), 'utf8'));
const libs = sources.libraries || {};
const entries = Object.entries(libs)
  .filter(([name]) => (only === 'core' ? CORE_LIBS.has(name) : true))
  .sort(([a], [b]) => a.localeCompare(b));

if (entries.length === 0) {
  console.log('No pinned libraries matched in bootstrap-sources.json.');
  process.exit(0);
}

fs.mkdirSync(destDir, { recursive: true });
let nextIdx = 0;

async function fetchOne(name, entry) {
  const targetDir = path.join(destDir, `pypurs-${name}`);
  if (!fs.existsSync(path.join(targetDir, '.git'))) {
    fs.mkdirSync(targetDir, { recursive: true });
    await execFileAsync('git', ['init', '-q'], { cwd: targetDir });
    await execFileAsync('git', ['remote', 'add', 'origin', entry.url], { cwd: targetDir });
  }
  await execFileAsync('git', ['fetch', '--depth', '1', 'origin', entry.rev], { cwd: targetDir });
  await execFileAsync('git', ['checkout', '-q', 'FETCH_HEAD'], { cwd: targetDir });
}

async function worker() {
  while (nextIdx < entries.length) {
    const idx = nextIdx++;
    const [name, entry] = entries[idx];
    await fetchOne(name, entry);
  }
}

await Promise.all(Array.from({ length: Math.min(concurrency, entries.length) }, () => worker()));
console.log(`Fetched ${entries.length} pypurs-* libraries into ${destDir}.`);
