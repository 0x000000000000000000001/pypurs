#!/usr/bin/env node
/**
 * Push sibling `pypurs-*` repositories to their `origin` remote once the GitHub
 * repositories exist. Defaults to `--dry-run`; pass `--execute` to actually push.
 */
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');
const LIB_ROOT = path.resolve(ROOT, '..');
const MANIFEST = JSON.parse(
  fs.readFileSync(path.join(__dirname, 'libraries-manifest.json'), 'utf8'),
);

const execute = process.argv.includes('--execute');
for (const pkg of MANIFEST.packages) {
  const dirName = `pypurs-${pkg.name}`;
  const dir = path.join(LIB_ROOT, dirName);
  if (!fs.existsSync(path.join(dir, '.git'))) {
    console.error(`SKIP (missing): ${dirName}`);
    continue;
  }
  const branch = execFileSync('git', ['-C', dir, 'rev-parse', '--abbrev-ref', 'HEAD'], {
    encoding: 'utf8',
  }).trim();
  if (execute) {
    console.log(`Pushing ${dirName} (${branch}) -> origin...`);
    execFileSync('git', ['-C', dir, 'push', '-u', 'origin', branch], { stdio: 'inherit' });
  } else {
    console.log(`[dry-run] git -C ${dir} push -u origin ${branch}`);
  }
}
if (!execute) {
  console.log('Dry-run complete. Re-run with --execute once GitHub repos are created.');
}
