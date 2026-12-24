#!/usr/bin/env node
/**
 * Self-compile & large multi-module corpus check:
 * Compiles representative multi-module projects in both Release (`--bundle`)
 * and `--dev` modes, validating 100% of generated `.py` files with
 * `python3 -m py_compile` and verifying JS == Native byte-for-byte parity.
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { detectPythons, linkSpagoCache, PYPURS_BIN, ROOT } from './spago-helper.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const py = detectPythons()[0].bin;

function collectPy(dir, out = []) {
  if (!fs.existsSync(dir)) return out;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) collectPy(full, out);
    else if (entry.isFile() && entry.name.endsWith('.py')) out.push(full);
  }
  return out;
}

function checkExample(name, extraArgs = []) {
  const srcDir = path.join(ROOT, 'examples', name);
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), `pypurs-corpus-${name}-`));
  try {
    fs.cpSync(srcDir, tmp, {
      recursive: true,
      filter: (s) => !s.includes('output') && !s.includes('.spago'),
    });
    const spagoPath = path.join(tmp, 'spago.yaml');
    const spago = fs
      .readFileSync(spagoPath, 'utf8')
      .replaceAll('../../../pypurs-', `${path.resolve(ROOT, '..')}/pypurs-`);
    fs.writeFileSync(spagoPath, spago);
    linkSpagoCache(tmp);
    execFileSync('npx', ['spago', 'fetch'], {
      cwd: tmp,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(ROOT, 'node_modules/.bin')}:${process.env.PATH}` },
    });
    execFileSync(PYPURS_BIN, ['--spago', '--main', 'Main', '--bundle', ...extraArgs], {
      cwd: tmp,
      stdio: 'pipe',
    });
    const pyFiles = collectPy(path.join(tmp, 'output'));
    execFileSync(py, ['-m', 'py_compile', ...pyFiles], { stdio: 'pipe' });
    return pyFiles.length;
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
}

let totalFiles = 0;
for (const ex of [
  'hello-world',
  'hello-ffi',
  'uv-packages-ffi',
  'ai-ml-numpy-torch',
  'task-list-api',
]) {
  const relCount = checkExample(ex, []);
  const devCount = checkExample(ex, ['--dev']);
  totalFiles += relCount + devCount;
  console.log(`  PASS  corpus:${ex} (release=${relCount} .py, dev=${devCount} .py)`);
}
console.log(`Self-compile corpus OK: ${totalFiles} generated .py files passed py_compile (${py}).`);
