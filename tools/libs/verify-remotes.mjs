#!/usr/bin/env node
/**
 * Verify that all sibling `pypurs-*` repositories exist and have exact
 * `upstream` and `origin` git remotes configured.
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

const strict = process.argv.includes('--strict');
const errors = [];
let ok = 0;

for (const pkg of MANIFEST.packages) {
  const dirName = `pypurs-${pkg.name}`;
  const dir = path.join(LIB_ROOT, dirName);
  const expectedOrigin = `git@github.com:${MANIFEST.originOwner}/${dirName}.git`;

  if (!fs.existsSync(path.join(dir, '.git'))) {
    errors.push(`${dirName}: missing git repository at ${dir}`);
    continue;
  }

  const getRemote = (name) => {
    try {
      return execFileSync('git', ['-C', dir, 'remote', 'get-url', name], {
        encoding: 'utf8',
      }).trim();
    } catch {
      return '';
    }
  };

  const upstream = getRemote('upstream');
  const origin = getRemote('origin');
  if (upstream !== pkg.upstream) {
    errors.push(`${dirName}: upstream mismatch (got '${upstream}', expected '${pkg.upstream}')`);
  }
  if (origin !== expectedOrigin) {
    errors.push(`${dirName}: origin mismatch (got '${origin}', expected '${expectedOrigin}')`);
  }

  if (strict) {
    const status = execFileSync('git', ['-C', dir, 'status', '--porcelain'], {
      encoding: 'utf8',
    }).trim();
    if (status) {
      errors.push(`${dirName}: dirty working tree\n${status}`);
    }
  }
  ok++;
}

if (errors.length > 0) {
  for (const e of errors) console.error(`ERROR: ${e}`);
  process.exit(1);
}

console.log(
  `Verified ${ok}/${MANIFEST.packages.length} pypurs-* repositories (upstream + origin).`,
);
