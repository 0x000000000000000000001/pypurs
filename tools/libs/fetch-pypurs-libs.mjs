#!/usr/bin/env node
/**
 * Fetch pinned `pypurs-*` library checkouts listed in `bootstrap-sources.json`
 * (for CI or fresh machines once repos are pushed to GitHub).
 */
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');
const LIB_ROOT = path.resolve(ROOT, '..');
const SOURCES = JSON.parse(fs.readFileSync(path.join(ROOT, 'bootstrap-sources.json'), 'utf8'));

const libs = SOURCES.libraries || {};
const names = Object.keys(libs).sort();
if (names.length === 0) {
  console.log('No pinned libraries in bootstrap-sources.json yet.');
  process.exit(0);
}

for (const name of names) {
  const { url, rev } = libs[name];
  const dest = path.join(LIB_ROOT, `pypurs-${name}`);
  if (!fs.existsSync(path.join(dest, '.git'))) {
    execFileSync('git', ['clone', url, dest], { stdio: 'inherit' });
  }
  execFileSync('git', ['-C', dest, 'fetch', '--all', '--tags'], { stdio: 'inherit' });
  if (rev) {
    execFileSync('git', ['-C', dest, 'checkout', rev], { stdio: 'inherit' });
  }
}
console.log(`Fetched ${names.length} pypurs-* libraries into ${LIB_ROOT}.`);
