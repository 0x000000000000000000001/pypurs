// Modular binary cache v2 tests: hits, 1-file edit, early cutoff, FFI invalidation,
// deleted output restoration, and Release/--dev/--bundle isolation.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));
const nativeBin = path.join(root, 'bin', 'pypurs-native');
const jsBin = path.join(root, 'bin', 'pypurs.js');

const runCompiler = (dir, args, useJs = false) => {
  const res =
    useJs || !fs.existsSync(nativeBin)
      ? spawnSync('node', [jsBin, ...args], { cwd: dir, encoding: 'utf8' })
      : spawnSync(nativeBin, args, { cwd: dir, encoding: 'utf8' });
  assert.equal(res.status, 0, `compiler failed:\n${res.stdout}\n${res.stderr}`);
  return res.stderr;
};

const parseCacheStats = (stderr) => {
  const m = stderr.match(/\[pypurs\] cache: (\d+) hits, (\d+) misses, (\d+) stores/);
  assert.ok(m, `Expected cache summary in stderr, got:\n${stderr}`);
  return { hits: Number(m[1]), misses: Number(m[2]), stores: Number(m[3]) };
};

test('Cache v2: cold, warm hit, early cutoff, FFI edit, and deleted output restore', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-cache-v2-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: cache-v2-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    const depSrc = `module Dep where
foreign import greet :: String -> String
value :: String
value = greet "world"
`;
    const depPy = `def greet(s: str) -> str:\n    return f"hi {s}"\n`;
    const mainSrc = `module Main where
import Dep as Dep
foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import printLine :: String -> Effect Unit
main :: Effect Unit
main = printLine Dep.value
`;
    const mainPy = `def printLine(s: str) -> None:\n    print(s)\n`;

    fs.writeFileSync(path.join(dir, 'src', 'Dep.purs'), depSrc);
    fs.writeFileSync(path.join(dir, 'src', 'Dep.py'), depPy);
    fs.writeFileSync(path.join(dir, 'src', 'Main.purs'), mainSrc);
    fs.writeFileSync(path.join(dir, 'src', 'Main.py'), mainPy);

    // 1. Cold build
    const cold = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--verbose']));
    assert.equal(cold.hits, 0);
    assert.equal(cold.misses, 2);
    assert.equal(cold.stores, 2);
    assert.equal(
      execFileSync('python3.12', ['output/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'hi world',
    );

    // 2. Warm no-op build -> 100% cache hits
    const warm = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--verbose']));
    assert.equal(warm.hits, 2);
    assert.equal(warm.misses, 0);
    assert.equal(warm.stores, 0);

    // 3. Comment-only edit in Dep.purs -> early cutoff keeps Main cached!
    fs.writeFileSync(path.join(dir, 'src', 'Dep.purs'), depSrc + '\n-- harmless comment\n');
    const cutoff = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--verbose']));
    assert.equal(cutoff.hits, 1);
    assert.equal(cutoff.misses, 1);

    // 4. Edit Dep.py FFI -> invalidates Dep, updates emitted f_Dep.py
    fs.writeFileSync(
      path.join(dir, 'src', 'Dep.py'),
      'def greet(s: str) -> str:\n    return f"yo {s}"\n',
    );
    const ffiEdit = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--verbose']));
    assert.equal(ffiEdit.misses, 1);
    assert.equal(
      execFileSync('python3.12', ['output/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'yo world',
    );

    // 5. Delete output/_ps/m_Main.py -> restored from cache on next run without recompiling
    fs.rmSync(path.join(dir, 'output', '_ps', 'm_Main.py'));
    const restored = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--verbose']));
    assert.equal(restored.hits, 2);
    assert.equal(restored.misses, 0);
    assert.equal(fs.existsSync(path.join(dir, 'output', '_ps', 'm_Main.py')), true);
    assert.equal(
      execFileSync('python3.12', ['output/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'yo world',
    );

    // 6. --dev and --bundle-only use separate cache entries cleanly
    const devCold = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--dev', '--verbose']));
    assert.equal(devCold.misses, 2);
    const devWarm = parseCacheStats(runCompiler(dir, ['--main', 'Main', '--dev', '--verbose']));
    assert.equal(devWarm.hits, 2);
    assert.equal(devWarm.misses, 0);

    runCompiler(dir, ['--main', 'Main', '--bundle-only', '--verbose']);
    assert.equal(
      execFileSync('python3.12', ['output/Main/main.bundle.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim(),
      'yo world',
    );
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
