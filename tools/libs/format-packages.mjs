#!/usr/bin/env node
/**
 * Lint, format, and syntax-check (`py_compile`) all Python FFI files across
 * sibling `pypurs-*` repositories.
 *
 * Usage:
 *   node tools/libs/format-packages.mjs [--check] [--pkg name]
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

const checkOnly = !process.argv.includes('--write');
const pkgIdx = process.argv.indexOf('--pkg');
const onlyPkg = pkgIdx >= 0 ? process.argv[pkgIdx + 1] : null;

function findPython() {
  for (const bin of ['python3.12', 'python3.13', 'python3']) {
    try {
      const out = execFileSync(bin, ['-c', 'import sys; print(sys.version_info[:2])'], {
        encoding: 'utf8',
      }).trim();
      const m = out.match(/\((\d+),\s*(\d+)\)/);
      if (m && (Number(m[1]) > 3 || (Number(m[1]) === 3 && Number(m[2]) >= 12))) {
        return bin;
      }
    } catch {
      // try next
    }
  }
  throw new Error('Python 3.12+ not found in PATH');
}

function collectPyFiles(dir, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.') || entry.name === 'output' || entry.name === '__pycache__') {
      continue;
    }
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) collectPyFiles(full, out);
    else if (entry.isFile() && entry.name.endsWith('.py')) out.push(full);
  }
  return out;
}

const pyFiles = [];
for (const pkg of MANIFEST.packages) {
  if (onlyPkg && pkg.name !== onlyPkg) continue;
  const dir = path.join(LIB_ROOT, `pypurs-${pkg.name}`);
  collectPyFiles(path.join(dir, 'src'), pyFiles);
  collectPyFiles(path.join(dir, 'test'), pyFiles);
}

if (pyFiles.length === 0) {
  console.log('No Python FFI files found yet across pypurs-* packages.');
  process.exit(0);
}

const pyBin = findPython();
if (checkOnly) {
  execFileSync('ruff', ['format', '--check', ...pyFiles], { stdio: 'inherit' });
} else {
  execFileSync('ruff', ['format', ...pyFiles], { stdio: 'inherit' });
}
execFileSync('ruff', ['check', ...pyFiles], { stdio: 'inherit' });
execFileSync(pyBin, ['-m', 'py_compile', ...pyFiles], { stdio: 'inherit' });
console.log(`Checked ${pyFiles.length} Python FFI files with ruff and ${pyBin} py_compile.`);
