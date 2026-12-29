// Persistent Unix-socket daemon lifecycle, invalidation, LRU cap, idle
// auto-shutdown, JS host fallback, and byte-exact parity vs cold CLI builds.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  utimesSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(fileURLToPath(new URL('../..', import.meta.url)));
const PYPURS_BIN = process.env.PYPURS_DAEMON_TEST_BIN || join(ROOT, 'bin', 'pypurs-native');
const PYPURS_JS = join(ROOT, 'bin', 'pypurs.js');
const LIB_ROOT = resolve(ROOT, '..');

function detectPython() {
  for (const exe of [process.env.PYPURS_PYTHON, 'python3.13', 'python3.12', 'python3']) {
    if (!exe) continue;
    const r = spawnSync(exe, ['-c', 'import sys; assert sys.version_info >= (3, 12)'], {
      stdio: 'ignore',
    });
    if (r.status === 0) return exe;
  }
  throw new Error('Python 3.12+ is required for daemon tests');
}

const PYTHON = detectPython();

function runBin(args, cwd, extraEnv = {}) {
  return spawnSync(PYPURS_BIN, args, {
    cwd,
    encoding: 'utf8',
    timeout: 60_000,
    env: { ...process.env, ...extraEnv },
  });
}

function collectEmittedFiles(dir, prefix = '') {
  const out = new Map();
  if (!existsSync(dir)) return out;
  for (const ent of readdirSync(dir, { withFileTypes: true })) {
    if (ent.name.startsWith('.') || ent.name === '__pycache__') continue;
    const rel = prefix ? `${prefix}/${ent.name}` : ent.name;
    const full = join(dir, ent.name);
    if (ent.isDirectory()) {
      for (const [k, v] of collectEmittedFiles(full, rel)) out.set(k, v);
    } else if (ent.isFile()) {
      out.set(rel, readFileSync(full));
    }
  }
  return out;
}

function assertOutputParity(dirA, dirB, label) {
  const mapA = collectEmittedFiles(dirA);
  const mapB = collectEmittedFiles(dirB);
  const keysA = [...mapA.keys()].sort();
  const keysB = [...mapB.keys()].sort();
  assert.deepEqual(keysA, keysB, `${label}: emitted file list mismatch`);
  for (const k of keysA) {
    assert.ok(mapA.get(k).equals(mapB.get(k)), `${label}: byte mismatch in ${k}`);
  }
}

function writeSource(filePath, content, bumpSec = 0) {
  writeFileSync(filePath, content, 'utf8');
  if (bumpSec > 0) {
    const t = Date.now() / 1000 + bumpSec;
    utimesSync(filePath, t, t);
  }
}

function createFixtureProject(baseDir) {
  mkdirSync(join(baseDir, 'src'), { recursive: true });
  const preludeDir = join(LIB_ROOT, 'pypurs-prelude', 'src');
  const effectDir = join(LIB_ROOT, 'pypurs-effect', 'src');
  const consoleDir = join(LIB_ROOT, 'pypurs-console', 'src');
  const hasSiblingLibs = existsSync(preludeDir) && existsSync(effectDir) && existsSync(consoleDir);
  assert.ok(hasSiblingLibs, 'expected pypurs-prelude, pypurs-effect, pypurs-console beside pypurs');

  const sources = [
    join(preludeDir, '**/*.purs'),
    join(effectDir, '**/*.purs'),
    join(consoleDir, '**/*.purs'),
    'src/**/*.purs',
  ];

  writeSource(
    join(baseDir, 'src', 'NativeFfi.py'),
    'def tagValue(s: str) -> str:\n    return f"[ffi:{s}]"\n',
  );
  writeSource(
    join(baseDir, 'src', 'NativeFfi.purs'),
    ['module NativeFfi (tagValue) where', 'foreign import tagValue :: String -> String', ''].join(
      '\n',
    ),
  );
  writeSource(
    join(baseDir, 'src', 'Util.purs'),
    [
      'module Util (Payload(..), Wrap(..), renderPayload) where',
      'import Prelude',
      'import NativeFfi (tagValue)',
      'newtype Wrap = Wrap Int',
      'data Payload = PNum Number | PRec { label :: String, ok :: Boolean, count :: Wrap }',
      'renderPayload :: Payload -> String',
      'renderPayload (PNum x) = tagValue (show x)',
      'renderPayload (PRec r) = case r.count of',
      '  Wrap n -> tagValue (r.label <> ":" <> show r.ok <> ":" <> show n)',
      '',
    ].join('\n'),
  );
  writeSource(
    join(baseDir, 'src', 'Main.purs'),
    [
      'module Main (main) where',
      'import Prelude',
      'import Effect (Effect)',
      'import Effect.Console (log)',
      'import Util (Payload(..), Wrap(..), renderPayload)',
      'negZero :: Number',
      'negZero = -0.0',
      'posInf :: Number',
      'posInf = 1.0 / 0.0',
      'nanVal :: Number',
      'nanVal = 0.0 / 0.0',
      'main :: Effect Unit',
      'main = do',
      '  log (renderPayload (PRec { label: "v1", ok: true, count: Wrap 42 }))',
      '  log (renderPayload (PNum negZero) <> "|" <> show (posInf > 100.0) <> "|" <> show (nanVal == nanVal))',
      '',
    ].join('\n'),
  );
  return sources;
}

test('JS host falls back transparently on --daemon and rejects daemon subcommands cleanly', () => {
  const work = mkdtempSync(join(tmpdir(), 'pypurs-daemon-js-fallback-'));
  try {
    mkdirSync(join(work, 'src'), { recursive: true });
    writeSource(
      join(work, 'spago.yaml'),
      'package:\n  name: daemon-js-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    writeSource(
      join(work, 'src', 'Main.purs'),
      [
        'module Main where',
        'foreign import data Effect :: Type -> Type',
        'foreign import data Unit :: Type',
        'foreign import say :: String -> Effect Unit',
        'main :: Effect Unit',
        'main = say "js-fallback-ok"',
        '',
      ].join('\n'),
    );
    writeSource(join(work, 'src', 'Main.py'), 'def say(s: str) -> None:\n    print(s)\n');

    const sock = join(work, 'js.sock');
    const buildRes = spawnSync(
      process.execPath,
      [PYPURS_JS, '--daemon', '--socket', sock, '--main', 'Main', '-q'],
      { cwd: work, encoding: 'utf8', timeout: 45_000 },
    );
    assert.equal(buildRes.status, 0, buildRes.stderr);
    assert.ok(!existsSync(sock), 'JS host must fall back locally without creating a Unix socket');
    const out = execFileSync(PYTHON, ['-B', join(work, 'output', 'Main', 'main.py')], {
      encoding: 'utf8',
    });
    assert.equal(out.trim(), 'js-fallback-ok');

    const stRes = spawnSync(process.execPath, [PYPURS_JS, 'daemon', 'status', '--socket', sock], {
      cwd: work,
      encoding: 'utf8',
    });
    assert.notEqual(stRes.status, 0, 'JS host daemon status must exit non-zero');
    assert.match(stRes.stderr, /pypurs-native/);

    const noDaemonConflict = spawnSync(
      process.execPath,
      [PYPURS_JS, '--daemon', '--no-daemon', '--main', 'Main'],
      { cwd: work, encoding: 'utf8' },
    );
    assert.notEqual(noDaemonConflict.status, 0);
    assert.match(noDaemonConflict.stderr, /--daemon and --no-daemon are mutually exclusive/);

    const watchConflict = spawnSync(
      process.execPath,
      [PYPURS_JS, '--daemon', '--watch', '--main', 'Main'],
      { cwd: work, encoding: 'utf8' },
    );
    assert.notEqual(watchConflict.status, 0);
    assert.match(watchConflict.stderr, /--daemon and --watch are mutually exclusive/);

    if (existsSync(PYPURS_BIN)) {
      const nativeWatchConflict = runBin(['--daemon', '--watch', '--main', 'Main'], work);
      assert.notEqual(nativeWatchConflict.status, 0);
      assert.match(nativeWatchConflict.stderr, /--daemon and --watch are mutually exclusive/);
    }
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
});

test(
  'pypurs persistent daemon lifecycle, invalidation, and byte-exact parity',
  { skip: !existsSync(PYPURS_BIN) },
  () => {
    const work = mkdtempSync(join(tmpdir(), 'pypurs-daemon-test-'));
    const sock = join(work, 'd.sock');
    const autoSock = join(work, 'auto.sock');
    try {
      const sources = createFixtureProject(work);
      const srcFlags = sources.flatMap((g) => ['--sources', g]);

      // 1. Lifecycle: status (stopped) -> start -> start (idempotent) -> status (running)
      const st0 = runBin(['daemon', 'status', '--socket', sock], work);
      assert.notEqual(st0.status, 0, 'status before start must exit non-zero');

      const start1 = runBin(['daemon', 'start', '--socket', sock], work);
      assert.equal(start1.status, 0, start1.stderr);
      assert.match(start1.stdout, /started/);

      const start2 = runBin(['daemon', 'start', '--socket', sock], work);
      assert.equal(start2.status, 0, start2.stderr);
      assert.match(start2.stdout, /already running/);

      const st1 = runBin(['daemon', 'status', '--socket', sock], work);
      assert.equal(st1.status, 0, st1.stderr);
      assert.match(st1.stdout, /running/);

      // 2. Cold dev build via daemon vs cold CLI byte-exact parity
      const dOut = join(work, 'out-daemon');
      const cOut = join(work, 'out-cold');
      const b1 = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(b1.status, 0, b1.stderr);
      const c1 = runBin(
        ['--dev', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(c1.status, 0, c1.stderr);
      assertOutputParity(dOut, cOut, 'initial dev build');

      const run1 = execFileSync(PYTHON, ['-B', join(dOut, 'Main', 'main.py')], {
        encoding: 'utf8',
      });
      assert.equal(run1, '[ffi:v1:true:42]\n[ffi:0.0]|true|false\n');

      // 3. No-op build via daemon (must stay byte-identical)
      const bNoop = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bNoop.status, 0, bNoop.stderr);
      assertOutputParity(dOut, cOut, 'dev no-op');

      // 4. Literal 1-file edit in Main.purs
      const mainPath = join(work, 'src', 'Main.purs');
      writeSource(mainPath, readFileSync(mainPath, 'utf8').replace('"v1"', '"v2"'), 2);
      const bEdit = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bEdit.status, 0, bEdit.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cEdit = runBin(
        ['--dev', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(cEdit.status, 0, cEdit.stderr);
      assertOutputParity(dOut, cOut, '1-file literal edit');
      const run2 = execFileSync(PYTHON, ['-B', join(dOut, 'Main', 'main.py')], {
        encoding: 'utf8',
      });
      assert.equal(run2, '[ffi:v2:true:42]\n[ffi:0.0]|true|false\n');

      // 5. FFI .py edit invalidation
      writeSource(
        join(work, 'src', 'NativeFfi.py'),
        'def tagValue(s: str) -> str:\n    return f"<ffi:{s}>"\n',
        4,
      );
      const bFfi = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bFfi.status, 0, bFfi.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cFfi = runBin(
        ['--dev', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(cFfi.status, 0, cFfi.stderr);
      assertOutputParity(dOut, cOut, 'FFI .py edit');
      const run3 = execFileSync(PYTHON, ['-B', join(dOut, 'Main', 'main.py')], {
        encoding: 'utf8',
      });
      assert.equal(run3, '<ffi:v2:true:42>\n<ffi:0.0>|true|false\n');

      // 6. Structural interface change in Util.purs (must propagate to Main.purs)
      const origUtil = readFileSync(join(work, 'src', 'Util.purs'), 'utf8');
      writeSource(
        join(work, 'src', 'Util.purs'),
        origUtil
          .replace(
            'module Util (Payload(..), Wrap(..), renderPayload)',
            'module Util (Payload(..), Wrap(..), renderPayload, extraTag)',
          )
          .replace(
            'renderPayload (PNum x) = tagValue (show x)',
            'extraTag :: String\nextraTag = "E"\nrenderPayload (PNum x) = tagValue (show x <> extraTag)',
          ),
        5,
      );
      const bStruct = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bStruct.status, 0, bStruct.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cStruct = runBin(
        ['--dev', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(cStruct.status, 0, cStruct.stderr);
      assertOutputParity(dOut, cOut, 'structural interface change in Util.purs');
      const runStruct = execFileSync(PYTHON, ['-B', join(dOut, 'Main', 'main.py')], {
        encoding: 'utf8',
      });
      assert.equal(runStruct, '<ffi:v2:true:42>\n<ffi:0.0E>|true|false\n');

      // 6b. Adding and removing a brand-new module in src/
      const extraPath = join(work, 'src', 'Extra.purs');
      writeSource(extraPath, 'module Extra (suffix) where\nsuffix :: String\nsuffix = "!"\n', 6);
      const mainBeforeExtra = readFileSync(mainPath, 'utf8');
      writeSource(
        mainPath,
        mainBeforeExtra
          .replace('import Util', 'import Extra (suffix)\nimport Util')
          .replace('"v2"', '"v2" <> suffix'),
        6,
      );
      const bNewMod = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bNewMod.status, 0, bNewMod.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cNewMod = runBin(
        ['--dev', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(cNewMod.status, 0, cNewMod.stderr);
      assertOutputParity(dOut, cOut, 'adding new module Extra.purs');
      const runNewMod = execFileSync(PYTHON, ['-B', join(dOut, 'Main', 'main.py')], {
        encoding: 'utf8',
      });
      assert.equal(runNewMod, '<ffi:v2!:true:42>\n<ffi:0.0E>|true|false\n');

      // Remove Extra.purs and revert Main.purs
      rmSync(extraPath, { force: true });
      writeSource(mainPath, mainBeforeExtra, 7);
      const bRemMod = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bRemMod.status, 0, bRemMod.stderr);
      const runRemMod = execFileSync(PYTHON, ['-B', join(dOut, 'Main', 'main.py')], {
        encoding: 'utf8',
      });
      assert.equal(runRemMod, '<ffi:v2:true:42>\n<ffi:0.0E>|true|false\n');

      // 6c. Type error propagation + recovery
      const curUtil = readFileSync(join(work, 'src', 'Util.purs'), 'utf8');
      writeSource(
        join(work, 'src', 'Util.purs'),
        curUtil + '\nbad :: Int\nbad = "not-an-int"\n',
        8,
      );
      const bErr = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.notEqual(bErr.status, 0, 'type error must fail via daemon');
      assert.ok(bErr.stderr.length > 0, 'type error must emit diagnostics on stderr');
      writeSource(join(work, 'src', 'Util.purs'), curUtil, 10);
      const bRec = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bRec.status, 0, bRec.stderr);

      // 7. Mode switch --dev -> --release -> --dev and --bundle-only in same output dir
      const bRel = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--release',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bRel.status, 0, bRel.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cRel = runBin(
        ['--release', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(cRel.status, 0, cRel.stderr);
      // Compare newly emitted modules & entrypoint (dOut may still hold Extra.py from earlier modular run)
      rmSync(dOut, { recursive: true, force: true });
      const bRelClean = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--release',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bRelClean.status, 0, bRelClean.stderr);
      assertOutputParity(dOut, cOut, 'switch to --release');

      const bRelNoop = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--release',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bRelNoop.status, 0, bRelNoop.stderr);
      assertOutputParity(dOut, cOut, '--release no-op');

      const bBackDev = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bBackDev.status, 0, bBackDev.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cBackDev = runBin(
        ['--dev', '--no-cache', '--main', 'Main', '--output', cOut, '-q', ...srcFlags],
        work,
      );
      assert.equal(cBackDev.status, 0, cBackDev.stderr);
      assertOutputParity(dOut, cOut, 'switch back to --dev');

      // 8. External rm -rf output recovery (no stale PACK_CACHE or CREATED_DIRS)
      rmSync(dOut, { recursive: true, force: true });
      const bClean = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--dev',
          '--main',
          'Main',
          '--output',
          dOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bClean.status, 0, bClean.stderr);
      assertOutputParity(dOut, cOut, 'recovery after external rm -rf output');

      // 8b. --bundle-only parity via daemon
      const dBun = join(work, 'out-bundle-daemon');
      const cBun = join(work, 'out-bundle-cold');
      const bBun = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--bundle-only',
          '--main',
          'Main',
          '--output',
          dBun,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bBun.status, 0, bBun.stderr);
      const cBunRes = runBin(
        ['--bundle-only', '--no-cache', '--main', 'Main', '--output', cBun, '-q', ...srcFlags],
        work,
      );
      assert.equal(cBunRes.status, 0, cBunRes.stderr);
      assertOutputParity(dBun, cBun, '--bundle-only build');
      const bBunNoop = runBin(
        [
          '--daemon',
          '--socket',
          sock,
          '--bundle-only',
          '--main',
          'Main',
          '--output',
          dBun,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bBunNoop.status, 0, bBunNoop.stderr);
      assertOutputParity(dBun, cBun, '--bundle-only no-op');

      // 9. Stop explicit daemon
      const stop1 = runBin(['daemon', 'stop', '--socket', sock], work);
      assert.equal(stop1.status, 0, stop1.stderr);
      assert.ok(!existsSync(sock), 'socket must be unlinked after stop');

      // 10. Auto-start on --daemon without prior daemon start
      const autoOut = join(work, 'out-auto');
      const bAuto = runBin(
        [
          '--daemon',
          '--socket',
          autoSock,
          '--dev',
          '--main',
          'Main',
          '--output',
          autoOut,
          '-q',
          ...srcFlags,
        ],
        work,
      );
      assert.equal(bAuto.status, 0, bAuto.stderr);
      assertOutputParity(autoOut, cOut, 'auto-started daemon build');
      const stAuto = runBin(['daemon', 'status', '--socket', autoSock], work);
      assert.equal(stAuto.status, 0, stAuto.stderr);
      const stopAuto = runBin(['daemon', 'stop', '--socket', autoSock], work);
      assert.equal(stopAuto.status, 0, stopAuto.stderr);
      assert.ok(!existsSync(autoSock), 'auto-started socket must be unlinked after stop');

      // 11. PYPURS_DAEMON=1 opt-in env var (and --no-daemon / CI=true override)
      const envSock = join(work, 'env.sock');
      try {
        const envOut = join(work, 'out-env');
        const bEnv = runBin(
          ['--socket', envSock, '--dev', '--main', 'Main', '--output', envOut, '-q', ...srcFlags],
          work,
          { PYPURS_DAEMON: '1', CI: '' },
        );
        assert.equal(bEnv.status, 0, bEnv.stderr);
        assertOutputParity(envOut, cOut, 'PYPURS_DAEMON=1 auto-start');
        const stEnv = runBin(['daemon', 'status', '--socket', envSock], work);
        assert.equal(stEnv.status, 0, stEnv.stderr);
        const stopEnv = runBin(['daemon', 'stop', '--socket', envSock], work);
        assert.equal(stopEnv.status, 0, stopEnv.stderr);

        // --no-daemon must NOT start a daemon even with PYPURS_DAEMON=1
        const noDaemonOut = join(work, 'out-nodaemon');
        const bNoDaemon = runBin(
          [
            '--no-daemon',
            '--socket',
            envSock,
            '--dev',
            '--main',
            'Main',
            '--output',
            noDaemonOut,
            '-q',
            ...srcFlags,
          ],
          work,
          { PYPURS_DAEMON: '1', CI: '' },
        );
        assert.equal(bNoDaemon.status, 0, bNoDaemon.stderr);
        assert.ok(!existsSync(envSock), '--no-daemon must not start daemon');

        // CI=true must suppress PYPURS_DAEMON=1 auto-activation
        const ciOut = join(work, 'out-ci');
        const bCi = runBin(
          ['--socket', envSock, '--dev', '--main', 'Main', '--output', ciOut, '-q', ...srcFlags],
          work,
          { PYPURS_DAEMON: '1', CI: 'true' },
        );
        assert.equal(bCi.status, 0, bCi.stderr);
        assert.ok(!existsSync(envSock), 'CI=true must not auto-start daemon via PYPURS_DAEMON=1');
      } finally {
        runBin(['daemon', 'stop', '--socket', envSock], work);
      }

      // 12. LRU workspace cap (max 4 workspaces in memory)
      const lruSock = join(work, 'lru.sock');
      try {
        const sLru = runBin(['daemon', 'start', '--socket', lruSock], work);
        assert.equal(sLru.status, 0, sLru.stderr);
        for (let i = 1; i <= 5; i++) {
          const outDir = join(work, `out-lru-${i}`);
          const r = runBin(
            [
              '--daemon',
              '--socket',
              lruSock,
              '--dev',
              '--main',
              'Main',
              '--output',
              outDir,
              '-q',
              ...srcFlags,
            ],
            work,
          );
          assert.equal(r.status, 0, r.stderr);
        }
        const stLru = runBin(['daemon', 'status', '--socket', lruSock], work);
        assert.equal(stLru.status, 0, stLru.stderr);
        const wsMatch = stLru.stdout.match(/workspaces=(\d+)/);
        assert.ok(wsMatch, `expected workspaces=N in status: ${stLru.stdout}`);
        assert.ok(Number(wsMatch[1]) <= 4, `expected LRU cap <= 4 workspaces, got ${wsMatch[1]}`);
      } finally {
        runBin(['daemon', 'stop', '--socket', lruSock], work);
      }

      // 13. Auto-shutdown after inactivity (PYPURS_DAEMON_IDLE_SECS=1)
      const idleSock = join(work, 'idle.sock');
      try {
        const sIdle = runBin(['daemon', 'start', '--socket', idleSock], work, {
          PYPURS_DAEMON_IDLE_SECS: '1',
        });
        assert.equal(sIdle.status, 0, sIdle.stderr);
        const stRunning = runBin(['daemon', 'status', '--socket', idleSock], work);
        assert.equal(stRunning.status, 0, stRunning.stderr);
        const deadline = Date.now() + 5_000;
        while (existsSync(idleSock) && Date.now() < deadline) {
          Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 100);
        }
        assert.ok(
          !existsSync(idleSock),
          'idle daemon must auto-exit and unlink socket after PYPURS_DAEMON_IDLE_SECS',
        );
        const stGone = runBin(['daemon', 'status', '--socket', idleSock], work);
        assert.notEqual(stGone.status, 0, 'status after idle auto-shutdown must exit non-zero');
      } finally {
        runBin(['daemon', 'stop', '--socket', idleSock], work);
      }

      // 14. Interactive TTY discoverability tip (>= 250 ms) and suppression flags
      const tipDir = join(work, 'tip-proj');
      mkdirSync(join(tipDir, 'src'), { recursive: true });
      const fns = Array.from(
        { length: 24 },
        (_, k) => `fn${k} :: Int -> Int\nfn${k} x = (x + ${k + 1}) * ${k + 2} - x`,
      ).join('\n');
      for (let i = 0; i < 100; i++) {
        writeSource(
          join(tipDir, 'src', `M${i}.purs`),
          `module M${i} where\nimport Prelude\n${fns}\nsumAll${i} :: Int -> Int\nsumAll${i} x = fn0 x + fn1 x + fn2 x + fn3 x + fn4 x + fn5 x\n`,
        );
      }
      const tipOut = join(work, 'out-tip');
      const tipBaseArgs = [
        '--release',
        '--no-cache',
        '--jobs',
        '1',
        '--output',
        tipOut,
        ...sources.slice(0, 3).flatMap((g) => ['--sources', g]),
        '--sources',
        'src/**/*.purs',
      ];
      const pyPtyScript = [
        'import os, pty, select, subprocess, sys',
        'master, slave = pty.openpty()',
        'proc = subprocess.Popen(sys.argv[1:], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=slave)',
        'os.close(slave)',
        'chunks = []',
        'while True:',
        '    r, _, _ = select.select([master], [], [], 0.2)',
        '    if r:',
        '        try:',
        '            data = os.read(master, 4096)',
        '        except OSError:',
        '            break',
        '        if not data:',
        '            break',
        '        chunks.append(data)',
        '    elif proc.poll() is not None:',
        '        break',
        'os.close(master)',
        'rc = proc.wait()',
        'sys.stdout.buffer.write(b"".join(chunks))',
        'sys.exit(rc)',
      ].join('\n');
      const runTip = (extraFlags, extraEnv = {}) =>
        spawnSync(PYTHON, ['-c', pyPtyScript, PYPURS_BIN, ...tipBaseArgs, ...extraFlags], {
          cwd: tipDir,
          encoding: 'utf8',
          timeout: 60_000,
          env: { ...process.env, CI: '', PYPURS_DAEMON: '', ...extraEnv },
        });

      const ptyNormal = runTip([]);
      assert.equal(ptyNormal.status, 0, ptyNormal.stdout);
      assert.match(
        ptyNormal.stdout,
        /tip: pass --daemon \(or set PYPURS_DAEMON=1\) for faster incremental rebuilds/,
        `expected daemon tip on interactive TTY build >= 250 ms, got:\n${ptyNormal.stdout}`,
      );

      const pipeNormal = runBin(tipBaseArgs, tipDir, { CI: '', PYPURS_DAEMON: '' });
      assert.equal(pipeNormal.status, 0, pipeNormal.stderr);
      assert.doesNotMatch(pipeNormal.stderr, /tip: pass --daemon/, 'pipe stderr must hide tip');

      const ptyCi = runTip([], { CI: 'true' });
      assert.equal(ptyCi.status, 0, ptyCi.stdout);
      assert.doesNotMatch(ptyCi.stdout, /tip: pass --daemon/, 'CI=true must hide tip');

      const ptyQuiet = runTip(['-q']);
      assert.equal(ptyQuiet.status, 0, ptyQuiet.stdout);
      assert.doesNotMatch(ptyQuiet.stdout, /tip: pass --daemon/, '-q must hide tip');

      const ptyJson = runTip(['--json-errors']);
      assert.equal(ptyJson.status, 0, ptyJson.stdout);
      assert.doesNotMatch(ptyJson.stdout, /tip: pass --daemon/, '--json-errors must hide tip');

      const ptyNoDaemon = runTip(['--no-daemon']);
      assert.equal(ptyNoDaemon.status, 0, ptyNoDaemon.stdout);
      assert.doesNotMatch(ptyNoDaemon.stdout, /tip: pass --daemon/, '--no-daemon must hide tip');
    } finally {
      runBin(['daemon', 'stop', '--socket', sock], work);
      runBin(['daemon', 'stop', '--socket', autoSock], work);
      rmSync(work, { recursive: true, force: true });
    }
  },
);

test(
  'pypurs daemon invalidates nested new dirs, newly imported pruned modules, and wiped output',
  { skip: !existsSync(PYPURS_BIN) },
  () => {
    const work = mkdtempSync(join(tmpdir(), 'pypurs-daemon-inval-'));
    const sock = join(work, 'inval.sock');
    try {
      const preludeDir = join(LIB_ROOT, 'pypurs-prelude', 'src');
      const effectDir = join(LIB_ROOT, 'pypurs-effect', 'src');
      const consoleDir = join(LIB_ROOT, 'pypurs-console', 'src');
      assert.ok(existsSync(preludeDir) && existsSync(effectDir) && existsSync(consoleDir));
      const srcFlags = [
        join(preludeDir, '**/*.purs'),
        join(effectDir, '**/*.purs'),
        join(consoleDir, '**/*.purs'),
        'src/**/*.purs',
      ].flatMap((g) => ['--sources', g]);

      mkdirSync(join(work, 'src', 'App'), { recursive: true });
      writeSource(
        join(work, 'src', 'App', 'Main.purs'),
        [
          'module App.Main (main) where',
          'import Prelude',
          'import Effect (Effect)',
          'import Effect.Console (log)',
          'main :: Effect Unit',
          'main = log "base"',
          '',
        ].join('\n'),
      );
      writeSource(
        join(work, 'src', 'App', 'Dormant.purs'),
        ['module App.Dormant (label) where', 'label :: String', 'label = "dormant-v1"', ''].join(
          '\n',
        ),
      );

      const dOut = join(work, 'out-daemon');
      const cOut = join(work, 'out-cold');
      const baseFlags = [
        '--daemon',
        '--socket',
        sock,
        '--dev',
        '--main',
        'App.Main',
        '--output',
        dOut,
        '-q',
        ...srcFlags,
      ];
      const coldFlags = [
        '--dev',
        '--no-cache',
        '--main',
        'App.Main',
        '--output',
        cOut,
        '-q',
        ...srcFlags,
      ];

      const b0 = runBin(baseFlags, work);
      assert.equal(b0.status, 0, b0.stderr);
      assert.equal(
        execFileSync(PYTHON, ['-B', join(dOut, 'App.Main', 'main.py')], { encoding: 'utf8' }),
        'base\n',
      );

      // 1. Import an already-existing pruned dormant module, then edit it.
      writeSource(
        join(work, 'src', 'App', 'Main.purs'),
        [
          'module App.Main (main) where',
          'import Prelude',
          'import Effect (Effect)',
          'import Effect.Console (log)',
          'import App.Dormant (label)',
          'main :: Effect Unit',
          'main = log label',
          '',
        ].join('\n'),
        2,
      );
      const b1 = runBin(baseFlags, work);
      assert.equal(b1.status, 0, b1.stderr);
      assert.equal(
        execFileSync(PYTHON, ['-B', join(dOut, 'App.Main', 'main.py')], { encoding: 'utf8' }),
        'dormant-v1\n',
      );

      writeSource(
        join(work, 'src', 'App', 'Dormant.purs'),
        ['module App.Dormant (label) where', 'label :: String', 'label = "dormant-v2"', ''].join(
          '\n',
        ),
        4,
      );
      const b2 = runBin(baseFlags, work);
      assert.equal(b2.status, 0, b2.stderr);
      assert.equal(
        execFileSync(PYTHON, ['-B', join(dOut, 'App.Main', 'main.py')], { encoding: 'utf8' }),
        'dormant-v2\n',
      );

      // 2. Create a brand-new sibling nested directory under src/ (no direct .purs in src/).
      mkdirSync(join(work, 'src', 'Feature', 'Deep'), { recursive: true });
      writeSource(
        join(work, 'src', 'Feature', 'Deep', 'Helper.purs'),
        ['module Feature.Deep.Helper (msg) where', 'msg :: String', 'msg = "nested-v1"', ''].join(
          '\n',
        ),
        6,
      );
      writeSource(
        join(work, 'src', 'App', 'Main.purs'),
        [
          'module App.Main (main) where',
          'import Prelude',
          'import Effect (Effect)',
          'import Effect.Console (log)',
          'import App.Dormant (label)',
          'import Feature.Deep.Helper (msg)',
          'main :: Effect Unit',
          'main = log (label <> ":" <> msg)',
          '',
        ].join('\n'),
        8,
      );
      const b3 = runBin(baseFlags, work);
      assert.equal(b3.status, 0, b3.stderr);
      assert.equal(
        execFileSync(PYTHON, ['-B', join(dOut, 'App.Main', 'main.py')], { encoding: 'utf8' }),
        'dormant-v2:nested-v1\n',
      );

      writeSource(
        join(work, 'src', 'Feature', 'Deep', 'Helper.purs'),
        ['module Feature.Deep.Helper (msg) where', 'msg :: String', 'msg = "nested-v2"', ''].join(
          '\n',
        ),
        10,
      );
      const b4 = runBin(baseFlags, work);
      assert.equal(b4.status, 0, b4.stderr);
      assert.equal(
        execFileSync(PYTHON, ['-B', join(dOut, 'App.Main', 'main.py')], { encoding: 'utf8' }),
        'dormant-v2:nested-v2\n',
      );

      // 3. Wipe output/ and --force rebuild while daemon stays warm.
      rmSync(dOut, { recursive: true, force: true });
      const bWiped = runBin(baseFlags, work);
      assert.equal(bWiped.status, 0, bWiped.stderr);
      rmSync(cOut, { recursive: true, force: true });
      const cWiped = runBin(coldFlags, work);
      assert.equal(cWiped.status, 0, cWiped.stderr);
      assertOutputParity(dOut, cOut, 'wiped output rebuild');

      const bForce = runBin(['--force', ...baseFlags], work);
      assert.equal(bForce.status, 0, bForce.stderr);
      assertOutputParity(dOut, cOut, 'forced warm daemon rebuild');
    } finally {
      runBin(['daemon', 'stop', '--socket', sock], work);
      rmSync(work, { recursive: true, force: true });
    }
  },
);
