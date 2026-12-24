#!/usr/bin/env node
/**
 * Synchronize `bootstrap-sources.json` `libraries` entries with the current
 * HEAD commit SHAs of sibling `htdocs/pypurs/pypurs-*` repositories.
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
const SOURCES_PATH = path.join(ROOT, 'bootstrap-sources.json');

const sources = JSON.parse(fs.readFileSync(SOURCES_PATH, 'utf8'));
const libraries = {};
let found = 0;

for (const pkg of [...MANIFEST.packages].sort((a, b) => a.name.localeCompare(b.name))) {
  const dirName = `pypurs-${pkg.name}`;
  const dir = path.join(LIB_ROOT, dirName);
  if (!fs.existsSync(path.join(dir, '.git'))) continue;
  const rev = execFileSync('git', ['-C', dir, 'rev-parse', 'HEAD'], {
    encoding: 'utf8',
  }).trim();
  libraries[pkg.name] = {
    url: `https://github.com/${MANIFEST.originOwner}/${dirName}.git`,
    rev,
  };
  found++;
}

sources.libraries = libraries;
fs.writeFileSync(SOURCES_PATH, JSON.stringify(sources, null, 2) + '\n', 'utf8');
console.log(`Updated bootstrap-sources.json with ${found} library revisions.`);
