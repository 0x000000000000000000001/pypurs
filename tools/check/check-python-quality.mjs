#!/usr/bin/env node
/**
 * Validate Python code quality across `pypurs` examples and test fixtures:
 * runs `ruff check` and `python3 -m py_compile` on all `.py` files under
 * `examples/` and `tests/passing/`.
 */
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { detectPythons } from '../test/spago-helper.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');

function collectPy(dir, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.') || entry.name === 'output' || entry.name === '__pycache__') {
      continue;
    }
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) collectPy(full, out);
    else if (entry.isFile() && entry.name.endsWith('.py')) out.push(full);
  }
  return out;
}

const files = [
  ...collectPy(path.join(ROOT, 'examples')),
  ...collectPy(path.join(ROOT, 'tests/passing')),
];

if (files.length === 0) {
  console.log('No Python files found to check.');
  process.exit(0);
}

const py = detectPythons()[0].bin;
execFileSync('ruff', ['check', ...files], { stdio: 'inherit' });
execFileSync(py, ['-m', 'py_compile', ...files], { stdio: 'inherit' });
console.log(`Python quality check passed for ${files.length} files (${py} + ruff).`);
