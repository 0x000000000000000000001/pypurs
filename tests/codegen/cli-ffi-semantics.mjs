// CLI flags, FFI diagnostics, multi-line idiomatic Python FFI, --dev, --from-corefn, and identity tests.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));
const jsBin = path.join(root, 'bin', 'pypurs.js');
const nativeBin = path.join(root, 'bin', 'pypurs-native');

const detectPythons = () => {
  const found = [];
  for (const exe of ['python3.12', 'python3.13']) {
    try {
      execFileSync(exe, ['--version'], { stdio: 'ignore' });
      found.push(exe);
    } catch {
      // skip
    }
  }
  if (found.length === 0) found.push('python3');
  return found;
};

const pythons = detectPythons();

test('FFI diagnostics warn on missing exports, fail under --strict, and respect --censor-codes', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-ffi-diag-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: diag-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where
foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import missingFn :: String -> Effect Unit
main :: Effect Unit
main = missingFn "hi"
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `def otherFn(msg: str) -> None:\n    print(msg)\n`,
    );

    const warnRun = spawnSync('node', [jsBin, '--main', 'Main'], { cwd: dir, encoding: 'utf8' });
    assert.equal(warnRun.status, 0);
    assert.match(warnRun.stderr, /MissingPyFfiExport/);

    const strictRun = spawnSync('node', [jsBin, '--main', 'Main', '--strict'], {
      cwd: dir,
      encoding: 'utf8',
    });
    assert.notEqual(strictRun.status, 0);
    assert.match(strictRun.stderr, /--strict/);

    const censoredRun = spawnSync(
      'node',
      [jsBin, '--main', 'Main', '--strict', '--censor-codes', 'MissingPyFfiExport'],
      { cwd: dir, encoding: 'utf8' },
    );
    assert.equal(censoredRun.status, 0);
    assert.doesNotMatch(censoredRun.stderr, /MissingPyFfiExport/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('multi-line idiomatic Python FFI, --dev, --bundle-only, and --from-corefn roundtrip', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-modes-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: modes-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where
foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import formatPair :: String -> Int -> String
foreign import printLine :: String -> Effect Unit
main :: Effect Unit
main = printLine (formatPair "answer" 42)
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `def formatPair(
    label: str,
    value: int,
) -> str:
    return f"{label}={value}"


def printLine(msg: str) -> None:
    print(msg)
`,
    );

    // 1. --dev mode + JS == Native identity
    execFileSync('node', [jsBin, '--main', 'Main', '--dev', '--output', 'out-dev', '--quiet'], {
      cwd: dir,
    });
    for (const py of pythons) {
      const out = execFileSync(py, ['out-dev/Main/main.py'], { cwd: dir, encoding: 'utf8' });
      assert.equal(out.trim(), 'answer=42');
    }

    // 2. --bundle-only
    execFileSync(
      'node',
      [jsBin, '--main', 'Main', '--bundle-only', '--output', 'out-bun', '--quiet'],
      { cwd: dir },
    );
    assert.equal(fs.existsSync(path.join(dir, 'out-bun', '_ps')), false);
    for (const py of pythons) {
      const out = execFileSync(py, ['out-bun/Main/main.bundle.py'], {
        cwd: dir,
        encoding: 'utf8',
      });
      assert.equal(out.trim(), 'answer=42');
    }

    // 3. --emit-tcorefn -> --from-corefn roundtrip
    execFileSync(
      'node',
      [jsBin, '--main', 'Main', '--emit-tcorefn', '--output', 'out-tcf', '--quiet'],
      { cwd: dir },
    );
    assert.equal(fs.existsSync(path.join(dir, 'out-tcf', 'Main', 'corefn.json')), true);
    execFileSync(
      'node',
      [jsBin, '--from-corefn', '--main', 'Main', '--output', 'out-tcf', '--quiet'],
      { cwd: dir },
    );
    for (const py of pythons) {
      const out = execFileSync(py, ['out-tcf/Main/main.py'], { cwd: dir, encoding: 'utf8' });
      assert.equal(out.trim(), 'answer=42');
    }

    // 4. Native binary parity in --dev mode
    if (fs.existsSync(nativeBin)) {
      execFileSync(
        'node',
        [
          path.join(root, 'tools/check/check-output-identity.mjs'),
          'hosts',
          '--js',
          jsBin,
          '--native',
          nativeBin,
          '--project',
          dir,
          '--dev',
        ],
        { stdio: 'inherit' },
      );
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('pypurs init normalizes mixed-case and punctuation directory names into valid Spago package names', () => {
  const parent = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-init-norm-'));
  const target = path.join(parent, 'My_App--Test_42');
  try {
    execFileSync('node', [jsBin, 'init', `${target}/`, '--force'], { stdio: 'pipe' });
    const yaml = fs.readFileSync(path.join(target, 'spago.yaml'), 'utf8');
    assert.match(yaml, /^  name: my-app-test-42$/m);
    execFileSync('node', [jsBin, '--main', 'Main', '--quiet'], { cwd: target, stdio: 'pipe' });
    const out = execFileSync(pythons[0], ['output/Main/main.py'], {
      cwd: target,
      encoding: 'utf8',
    });
    assert.equal(out.trim(), 'Hello from pypurs!');
  } finally {
    fs.rmSync(parent, { recursive: true, force: true });
  }
});
