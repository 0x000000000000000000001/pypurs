#!/usr/bin/env node
/**
 * Push sibling `pypurs-*` repositories to their `origin` remote once the GitHub
 * repositories exist. Automatically unshallows clones from `upstream` (preserving
 * exact commit SHAs) so pushes to fresh remotes never fail index-pack checks.
 * Defaults to `--dry-run`; pass `--execute` to actually push.
 */
import { execFile } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');
const LIB_ROOT = path.resolve(ROOT, '..');
const MANIFEST = JSON.parse(
  fs.readFileSync(path.join(__dirname, 'libraries-manifest.json'), 'utf8'),
);

const execute = process.argv.includes('--execute');
const jobsArgIdx = process.argv.indexOf('--jobs');
const concurrency = Math.max(1, Number(jobsArgIdx >= 0 ? process.argv[jobsArgIdx + 1] : '6') || 6);

async function git(dir, args) {
  const { stdout } = await execFileAsync('git', ['-C', dir, ...args], {
    maxBuffer: 16 * 1024 * 1024,
  });
  return stdout.trim();
}

async function processRepo(pkg) {
  const dirName = `pypurs-${pkg.name}`;
  const dir = path.join(LIB_ROOT, dirName);
  if (!fs.existsSync(path.join(dir, '.git'))) {
    throw new Error(`Missing local checkout: ${dirName}`);
  }
  const branch = await git(dir, ['rev-parse', '--abbrev-ref', 'HEAD']);
  const isShallow = (await git(dir, ['rev-parse', '--is-shallow-repository'])) === 'true';
  if (!execute) {
    console.log(
      `[dry-run] ${dirName} (${branch})${isShallow ? ' [unshallow upstream]' : ''} -> origin`,
    );
    return;
  }
  const beforeSha = await git(dir, ['rev-parse', 'HEAD']);
  if (isShallow) {
    await git(dir, ['fetch', '--unshallow', 'upstream']);
    const afterSha = await git(dir, ['rev-parse', 'HEAD']);
    if (beforeSha !== afterSha) {
      throw new Error(`SHA changed after unshallow in ${dirName}: ${beforeSha} -> ${afterSha}`);
    }
  }
  await git(dir, ['push', '-u', 'origin', branch]);
  console.log(`  PUSHED  ${dirName} (${branch} @ ${beforeSha.slice(0, 12)})`);
}

let nextIdx = 0;
const failures = [];
const pkgs = MANIFEST.packages;

async function worker() {
  while (nextIdx < pkgs.length) {
    const pkg = pkgs[nextIdx++];
    try {
      await processRepo(pkg);
    } catch (err) {
      const msg = err.stderr || err.message;
      failures.push({ name: `pypurs-${pkg.name}`, error: msg });
      console.error(`  FAIL    pypurs-${pkg.name}: ${msg}`);
    }
  }
}

await Promise.all(Array.from({ length: Math.min(concurrency, pkgs.length) }, () => worker()));

if (!execute) {
  console.log(`Dry-run complete (${pkgs.length} repos). Re-run with --execute to push.`);
} else if (failures.length > 0) {
  console.error(`\n${failures.length}/${pkgs.length} repositories failed to push.`);
  process.exit(1);
} else {
  console.log(
    `\nSuccessfully pushed ${pkgs.length}/${pkgs.length} pypurs-* repositories to origin.`,
  );
}
