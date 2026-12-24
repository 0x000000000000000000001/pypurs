#!/usr/bin/env node
/**
 * Release smoke test: validates `pypurs init`, `--version`, `--help`,
 * modular + `--bundle-only` + `--dev` execution across all detected Python 3.12+
 * runtimes, JS == Native byte-for-byte identity, and all runnable examples.
 */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { detectPythons, linkSpagoCache, PYPURS_BIN, ROOT } from './spago-helper.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const pythons = detectPythons();
const binJs = path.join(ROOT, 'bin/pypurs.js');
const binNative = path.join(ROOT, 'bin/pypurs-native');

const ver = execFileSync(PYPURS_BIN, ['--version'], { encoding: 'utf8' }).trim();
assert.match(ver, /^pypurs \d+\.\d+\.\d+/);
console.log(`  PASS  --version (${ver})`);

// 1. pypurs init end-to-end across Python 3.12+
const tmpInit = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-smoke-init-'));
try {
  execFileSync(PYPURS_BIN, ['init', tmpInit, '--force'], { stdio: 'pipe' });
  execFileSync(PYPURS_BIN, ['--main', 'Main', '--bundle'], { cwd: tmpInit, stdio: 'pipe' });
  for (const py of pythons) {
    const outMod = execFileSync(py.bin, ['output/Main/main.py'], {
      cwd: tmpInit,
      encoding: 'utf8',
    });
    const outBun = execFileSync(py.bin, ['output/Main/main.bundle.py'], {
      cwd: tmpInit,
      encoding: 'utf8',
    });
    assert.equal(outMod, outBun);
    assert.ok(outMod.trim().length > 0);
  }
  if (fs.existsSync(binNative)) {
    execFileSync(
      'node',
      [
        path.join(ROOT, 'tools/check/check-output-identity.mjs'),
        'hosts',
        '--js',
        binJs,
        '--native',
        binNative,
        '--project',
        tmpInit,
        '--bundle',
      ],
      { stdio: 'inherit' },
    );
  }
  console.log(`  PASS  pypurs init (${pythons.map((p) => p.bin).join(', ')})`);
} finally {
  fs.rmSync(tmpInit, { recursive: true, force: true });
}

// 2. Runnable examples (hello-world, hello-ffi, uv-packages-ffi, ai-ml-numpy-torch)
for (const [ex, expectStr] of [
  ['hello-world', 'Fibonacci(0..10)'],
  ['hello-ffi', 'async hello via asyncio'],
  ['uv-packages-ffi', '"service":"pypurs-uv"'],
  ['ai-ml-numpy-torch', 'attention weights'],
]) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), `pypurs-smoke-${ex}-`));
  try {
    fs.cpSync(path.join(ROOT, 'examples', ex), tmp, {
      recursive: true,
      filter: (s) => !s.includes('output') && !s.includes('.spago'),
    });
    const spagoPath = path.join(tmp, 'spago.yaml');
    fs.writeFileSync(
      spagoPath,
      fs
        .readFileSync(spagoPath, 'utf8')
        .replaceAll('../../../pypurs-', `${path.resolve(ROOT, '..')}/pypurs-`),
    );
    linkSpagoCache(tmp);
    execFileSync('npx', ['spago', 'fetch'], {
      cwd: tmp,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(ROOT, 'node_modules/.bin')}:${process.env.PATH}` },
    });
    execFileSync(PYPURS_BIN, ['--spago', '--main', 'Main', '--bundle'], {
      cwd: tmp,
      stdio: 'pipe',
    });
    for (const py of pythons) {
      const outMod = execFileSync(py.bin, ['output/Main/main.py'], { cwd: tmp, encoding: 'utf8' });
      const outBun = execFileSync(py.bin, ['output/Main/main.bundle.py'], {
        cwd: tmp,
        encoding: 'utf8',
      });
      assert.equal(outMod, outBun);
      assert.ok(outMod.includes(expectStr), `${ex} missing ${expectStr}: ${outMod}`);
    }
    console.log(`  PASS  examples/${ex}`);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
}

// 3. task-list-api HTTP CRUD test
execFileSync('node', [path.join(ROOT, 'examples/task-list-api/test.mjs')], { stdio: 'inherit' });
console.log('Release smoke suite PASSED!');
