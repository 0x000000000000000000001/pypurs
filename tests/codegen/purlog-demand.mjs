// Purlog.Demand whole-program pruning, Python FFI scanning, kill-switch,
// --dev bypass, incremental cache isolation, and JS == Native parity tests.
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

const detectPython = () => {
  for (const exe of ['python3.12', 'python3.13', 'python3']) {
    try {
      execFileSync(exe, ['--version'], { stdio: 'ignore' });
      return exe;
    } catch {
      // skip
    }
  }
  return 'python3';
};

const pythonExe = detectPython();

const runCli = (args, cwd, extraEnv = {}, useNative = false) => {
  const env = { ...process.env };
  delete env.PYPURS_NO_PURLOG;
  Object.assign(env, extraEnv);
  const res =
    useNative && fs.existsSync(nativeBin)
      ? spawnSync(nativeBin, args, { cwd, encoding: 'utf8', env })
      : spawnSync('node', [jsBin, ...args], { cwd, encoding: 'utf8', env });
  assert.equal(res.status, 0, `pypurs failed:\nstdout:\n${res.stdout}\nstderr:\n${res.stderr}`);
  return res;
};

const writeMultiTypeProject = (dir) => {
  fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
  fs.writeFileSync(
    path.join(dir, 'spago.yaml'),
    'package:\n  name: purlog-demand-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
  );

  // Dead module imported only for a type / unused re-export.
  fs.writeFileSync(
    path.join(dir, 'src', 'DeadLib.purs'),
    `module DeadLib (Phantom(..), deadSentinel) where

data Phantom = Phantom Int

deadSentinel :: Int -> Int
deadSentinel x = x
`,
  );

  // Mixed-type module with live + dead decls across Int, Number, String, Boolean, Record, ADT, newtype.
  fs.writeFileSync(
    path.join(dir, 'src', 'UsedLib.purs'),
    `module UsedLib
  ( Tag(..)
  , Wrap(..)
  , computeLive
  , deadExportedHelper
  ) where

import DeadLib (Phantom(..))

data Tag = Small Int | Named String Boolean

newtype Wrap = Wrap Number

internalOnly :: Int -> Int
internalOnly x = x

computeLive :: { n :: Int, r :: Wrap, ok :: Boolean, tag :: Tag } -> String
computeLive rec =
  case rec.tag of
    Small _ ->
      case rec.r of
        Wrap _ -> if rec.ok then "small" else "nope"
    Named s b ->
      if b then (if rec.ok then s else "off") else "off"

deadExportedHelper :: Phantom -> Int
deadExportedHelper (Phantom x) = internalOnly x
`,
  );

  // Target referenced ONLY via Python FFI mangled import (no PS value ref from Main).
  fs.writeFileSync(
    path.join(dir, 'src', 'FfiTarget.purs'),
    `module FfiTarget (secretValue) where

secretValue :: String
secretValue = "from-ffi-target"
`,
  );

  // Provider registering a top-level sys.modules key consumed by FfiConsumer.py (no PS value ref).
  fs.writeFileSync(
    path.join(dir, 'src', 'SysProvider.purs'),
    `module SysProvider (ProviderToken, initMarker) where

data ProviderToken = ProviderToken

foreign import initMarker :: String
`,
  );
  fs.writeFileSync(
    path.join(dir, 'src', 'SysProvider.py'),
    `import sys

sys.modules["_pypurs_test_provider_tag"] = "sys-ok"

initMarker = "provider-loaded"
`,
  );

  // FFI consumer using both mangled `_ps` import and `sys.modules` protocol,
  // plus re-exporting a pruned module (DeadLib) alongside a live one (UsedLib).
  fs.writeFileSync(
    path.join(dir, 'src', 'FfiConsumer.purs'),
    `module FfiConsumer (readCombined, module DeadLib, module UsedLib) where

import DeadLib (deadSentinel)
import SysProvider (ProviderToken)
import UsedLib (computeLive)

foreign import readCombined :: String -> String
`,
  );
  fs.writeFileSync(
    path.join(dir, 'src', 'FfiConsumer.py'),
    `import sys


def readCombined(prefix: str) -> str:
    main_mod = sys.modules.get("__main__")
    ft = getattr(main_mod, "m_FfiTarget", None)
    if ft is None:
        from _ps import m_FfiTarget as ft
    tag = sys.modules.get("_pypurs_test_provider_tag", "mod-only")
    return f"{prefix}:{ft.secretValue}:{tag}"
`,
  );

  fs.writeFileSync(
    path.join(dir, 'src', 'Main.purs'),
    `module Main (main) where

import FfiConsumer (readCombined)
import FfiTarget as FT
import SysProvider as SP
import UsedLib (Tag(..), Wrap(..), computeLive)

foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import printLine :: String -> Effect Unit

unusedMainHelper :: Int -> Int
unusedMainHelper x = x

main :: Effect Unit
main =
  let
    lbl = computeLive { n: 7, r: Wrap 0.5, ok: true, tag: Named "live" true }
  in
    printLine (readCombined lbl)
`,
  );
  fs.writeFileSync(
    path.join(dir, 'src', 'Main.py'),
    `def printLine(msg: str) -> None:
    print(msg)
`,
  );
};

test('Purlog.Demand prunes dead modules/decls, keeps FFI targets, and honors kill-switch & --dev', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'purlog-pypurs-demand-'));
  try {
    writeMultiTypeProject(dir);

    // 1. Release with --main Main: Purlog active
    const relRes = runCli(['--main', 'Main', '--bundle', '--output', 'out-rel', '--verbose'], dir);
    assert.match(relRes.stderr, /\[pypurs\] purlog demand: live=\d+\/\d+ dead=[1-9]\d*/);
    assert.equal(
      fs.existsSync(path.join(dir, 'out-rel', '_ps', 'm_DeadLib.py')),
      false,
      'DeadLib should be pruned in Release --main Main',
    );
    assert.equal(
      fs.existsSync(path.join(dir, 'out-rel', '_ps', 'm_FfiTarget.py')),
      true,
      'FfiTarget must be kept via mangled FFI token scan',
    );
    assert.equal(
      fs.existsSync(path.join(dir, 'out-rel', '_ps', 'm_SysProvider.py')),
      true,
      'SysProvider must be kept via top-level sys.modules key scan',
    );
    const usedPy = fs.readFileSync(path.join(dir, 'out-rel', '_ps', 'm_UsedLib.py'), 'utf8');
    assert.doesNotMatch(
      usedPy,
      /\bdeadExportedHelper\b/,
      'deadExportedHelper should be pruned from UsedLib',
    );
    const consumerPy = fs.readFileSync(
      path.join(dir, 'out-rel', '_ps', 'm_FfiConsumer.py'),
      'utf8',
    );
    assert.doesNotMatch(
      consumerPy,
      /m_DeadLib/,
      'Pruned re-export target DeadLib must not be imported by FfiConsumer',
    );

    assert.equal(
      execFileSync(pythonExe, ['out-rel/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'live:from-ffi-target:mod-only',
    );
    assert.equal(
      execFileSync(pythonExe, ['out-rel/Main/main.bundle.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim(),
      'live:from-ffi-target:sys-ok',
    );

    // 2. Kill-switch PYPURS_NO_PURLOG=1 and =true
    for (const val of ['1', 'true']) {
      const outDir = `out-npl-${val}`;
      const noPlRes = runCli(['--main', 'Main', '--bundle', '--output', outDir, '--verbose'], dir, {
        PYPURS_NO_PURLOG: val,
      });
      assert.doesNotMatch(noPlRes.stderr, /\[pypurs\] purlog demand:/);
      assert.equal(
        fs.existsSync(path.join(dir, outDir, '_ps', 'm_DeadLib.py')),
        true,
        `DeadLib should be emitted when PYPURS_NO_PURLOG=${val}`,
      );
      const usedNoPl = fs.readFileSync(path.join(dir, outDir, '_ps', 'm_UsedLib.py'), 'utf8');
      assert.match(usedNoPl, /\bdeadExportedHelper\b/);
      assert.equal(
        execFileSync(pythonExe, [`${outDir}/Main/main.bundle.py`], {
          cwd: dir,
          encoding: 'utf8',
        }).trim(),
        'live:from-ffi-target:sys-ok',
      );
    }

    // 3. --dev mode must never activate Purlog
    const devRes = runCli(
      ['--main', 'Main', '--dev', '--bundle', '--output', 'out-dev', '--verbose'],
      dir,
    );
    assert.doesNotMatch(devRes.stderr, /\[pypurs\] purlog demand:/);
    assert.equal(fs.existsSync(path.join(dir, 'out-dev', '_ps', 'm_DeadLib.py')), true);
    assert.equal(
      execFileSync(pythonExe, ['out-dev/Main/main.bundle.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim(),
      'live:from-ffi-target:sys-ok',
    );

    // 4. JS == Native identity when pypurs-native is built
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
          '--bundle',
        ],
        { stdio: 'inherit' },
      );
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Purlog.Demand cache digests stay isolated across --main switches and kill-switch', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'purlog-pypurs-cache-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: purlog-cache-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Shared.purs'),
      `module Shared (alpha, beta) where

alpha :: String
alpha = "ALPHA"

beta :: String
beta = "BETA"
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Io.purs'),
      `module Io (Effect, Unit, say) where
foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import say :: String -> Effect Unit
`,
    );
    fs.writeFileSync(path.join(dir, 'src', 'Io.py'), 'def say(s: str) -> None:\n    print(s)\n');
    fs.writeFileSync(
      path.join(dir, 'src', 'MainA.purs'),
      `module MainA (main) where
import Io (Effect, Unit, say)
import Shared (alpha)
main :: Effect Unit
main = say alpha
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'MainB.purs'),
      `module MainB (main) where
import Io (Effect, Unit, say)
import Shared (beta)
main :: Effect Unit
main = say beta
`,
    );

    // Build MainA -> Shared only keeps alpha
    runCli(['--main', 'MainA', '--output', 'out', '--quiet'], dir);
    assert.equal(
      execFileSync(pythonExe, ['out/MainA/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'ALPHA',
    );
    const sharedA = fs.readFileSync(path.join(dir, 'out', '_ps', 'm_Shared.py'), 'utf8');
    assert.doesNotMatch(sharedA, /\bbeta\b/);

    // Build MainB in the SAME output dir -> cache must NOT serve stale Shared without beta
    runCli(['--main', 'MainB', '--output', 'out', '--quiet'], dir);
    assert.equal(
      execFileSync(pythonExe, ['out/MainB/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'BETA',
    );
    const sharedB = fs.readFileSync(path.join(dir, 'out', '_ps', 'm_Shared.py'), 'utf8');
    assert.doesNotMatch(sharedB, /\balpha\b/);

    // Build MainA with PYPURS_NO_PURLOG=1 in SAME output dir -> Shared keeps both alpha and beta
    runCli(['--main', 'MainA', '--output', 'out', '--quiet'], dir, { PYPURS_NO_PURLOG: '1' });
    const sharedAll = fs.readFileSync(path.join(dir, 'out', '_ps', 'm_Shared.py'), 'utf8');
    assert.match(sharedAll, /\balpha\b/);
    assert.match(sharedAll, /\bbeta\b/);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('StubCache v2: warm 1-file Release edit avoids materializing unchanged modules and preserves FFI/re-export soundness', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'purlog-pypurs-stubcache-'));
  try {
    writeMultiTypeProject(dir);
    // Make FfiTarget (a wholeReachable module via FfiConsumer.py) re-export DeadLib so
    // StubCache v2's persisted `reExports` and `:re:<hash>` cache digest are exercised end-to-end.
    fs.writeFileSync(
      path.join(dir, 'src', 'FfiTarget.purs'),
      `module FfiTarget (secretValue, module DeadLib) where

import DeadLib (deadSentinel)

secretValue :: String
secretValue = "from-ffi-target"
`,
    );
    const stubsV2 = path.join(dir, 'out', '.mu-cache', 'pypurs-stubs-v2.bin');

    // 1. Cold Release build writes StubCache v2, prunes DeadLib, and omits DeadLib re-export from FfiTarget.
    const cold = runCli(['--main', 'Main', '--output', 'out', '--verbose'], dir);
    assert.equal(
      fs.existsSync(stubsV2),
      true,
      'Cold Release build must persist pypurs-stubs-v2.bin',
    );
    assert.ok(fs.statSync(stubsV2).size > 0, 'pypurs-stubs-v2.bin must be non-empty');
    assert.match(cold.stderr, /\[pypurs\] purlog demand: live=\d+\/\d+ dead=[1-9]\d*/);
    assert.equal(fs.existsSync(path.join(dir, 'out', '_ps', 'm_DeadLib.py')), false);
    assert.doesNotMatch(
      fs.readFileSync(path.join(dir, 'out', '_ps', 'm_FfiTarget.py'), 'utf8'),
      /m_DeadLib/,
      'FfiTarget must omit DeadLib re-export while DeadLib is dead',
    );
    assert.equal(
      execFileSync(pythonExe, ['out/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'live:from-ffi-target:mod-only',
    );

    // 2. Warm 1-file literal edit in Main.purs: all 5 unchanged modules served from StubCache v2
    //    with 0 eager mu materializations and 100 % backend cache hits on unchanged reachable modules.
    const mainPath = path.join(dir, 'src', 'Main.purs');
    const origMain = fs.readFileSync(mainPath, 'utf8');
    fs.writeFileSync(mainPath, origMain.replace('"live"', '"live-v2"'));

    const warm = runCli(['--main', 'Main', '--output', 'out', '--verbose'], dir);
    assert.match(warm.stderr, /\[pypurs\] mu: 1 compiled, 5 cached \(6 total\)/);
    assert.match(warm.stderr, /\[pypurs\] stubs: 5 cached, 0 materialized/);
    assert.match(warm.stderr, /\[pypurs\] purlog demand: live=\d+\/\d+ dead=[1-9]\d*/);
    assert.match(warm.stderr, /\[pypurs\] cache: 4 hits, 1 misses, 1 stores/);
    assert.equal(fs.existsSync(path.join(dir, 'out', '_ps', 'm_DeadLib.py')), false);
    assert.equal(
      execFileSync(pythonExe, ['out/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'live-v2:from-ffi-target:mod-only',
    );

    // 3. FFI edit makes DeadLib reachable and changes FfiTarget's surviving reExports (:re:<hash>):
    //    even with all 6 .purs modules cached in StubCache v2, prepareFresh materializes & updates
    //    DeadLib, FfiConsumer, and FfiTarget cleanly (without touching FfiTarget.purs!).
    const ffiPath = path.join(dir, 'src', 'FfiConsumer.py');
    const origFfi = fs.readFileSync(ffiPath, 'utf8');
    fs.writeFileSync(
      ffiPath,
      origFfi.replace(
        'return f"{prefix}:{ft.secretValue}:{tag}"',
        'from _ps import m_DeadLib as dl\n    return f"{prefix}:{ft.secretValue}:{tag}:{ft.deadSentinel(42)}:{dl.deadSentinel(7)}"',
      ),
    );
    const ffiRes = runCli(['--main', 'Main', '--output', 'out', '--verbose'], dir);
    assert.match(ffiRes.stderr, /\[pypurs\] mu: 0 compiled, 6 cached \(6 total\)/);
    assert.match(ffiRes.stderr, /\[pypurs\] stubs: 6 cached, 0 materialized/);
    assert.equal(
      fs.existsSync(path.join(dir, 'out', '_ps', 'm_DeadLib.py')),
      true,
      'DeadLib must be materialized and emitted once referenced by FFI',
    );
    assert.match(
      fs.readFileSync(path.join(dir, 'out', '_ps', 'm_FfiTarget.py'), 'utf8'),
      /m_DeadLib/,
      'FfiTarget must re-export DeadLib once DeadLib becomes whole-reachable (:re: digest invalidation)',
    );
    assert.equal(
      execFileSync(pythonExe, ['out/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'live-v2:from-ffi-target:mod-only:42:7',
    );

    // 4. Subsequent warm 1-file edit in Main.purs MUST hit cache for FfiTarget (proving StubCache v2
    //    reproduces the exact `:re:<hash>` digest for whole-reachable modules with surviving re-exports).
    fs.writeFileSync(mainPath, origMain.replace('"live"', '"live-v3"'));
    const warmRe = runCli(['--main', 'Main', '--output', 'out', '--verbose'], dir);
    assert.match(warmRe.stderr, /\[pypurs\] mu: 1 compiled, 5 cached \(6 total\)/);
    assert.match(warmRe.stderr, /\[pypurs\] stubs: 5 cached, 0 materialized/);
    assert.match(warmRe.stderr, /\[pypurs\] cache: 5 hits, 1 misses, 1 stores/);
    assert.equal(
      execFileSync(pythonExe, ['out/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
      'live-v3:from-ffi-target:mod-only:42:7',
    );

    // 5. Corrupt StubCache v2 gracefully misses & rebuilds without failing.
    fs.writeFileSync(stubsV2, Buffer.from([0xde, 0xad, 0xbe, 0xef]));
    const recovered = runCli(['--main', 'Main', '--output', 'out', '--verbose'], dir);
    assert.match(recovered.stderr, /\[pypurs\] stubs: 0 cached, 6 materialized/);
    assert.match(recovered.stderr, /\[pypurs\] cache: 6 hits, 0 misses, 0 stores/);

    // 6. Repeat warm 1-file edit on pypurs-native when built at the same version.
    if (
      fs.existsSync(nativeBin) &&
      execFileSync(nativeBin, ['--version'], { encoding: 'utf8' }).trim() ===
        execFileSync('node', [jsBin, '--version'], { encoding: 'utf8' }).trim()
    ) {
      fs.writeFileSync(mainPath, origMain.replace('"live"', '"live-native"'));
      const warmNative = runCli(['--main', 'Main', '--output', 'out', '--verbose'], dir, {}, true);
      assert.match(warmNative.stderr, /\[pypurs\] mu: 1 compiled, 5 cached \(6 total\)/);
      assert.match(warmNative.stderr, /\[pypurs\] stubs: 5 cached, 0 materialized/);
      assert.match(warmNative.stderr, /\[pypurs\] cache: 5 hits, 1 misses, 1 stores/);
      assert.equal(
        execFileSync(pythonExe, ['out/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim(),
        'live-native:from-ffi-target:mod-only:42:7',
      );
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('FFI-only cross-module imports and transitive deps are preserved in --release and --dev', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-ffi-reachability-'));
  try {
    fs.mkdirSync(path.join(dir, 'src', 'Nested'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: ffi-reachability-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );

    // Unrelated module: must still be pruned in both --release and --dev.
    fs.writeFileSync(
      path.join(dir, 'src', 'CompletelyUnused.purs'),
      `module CompletelyUnused (unusedValue) where

unusedValue :: Int
unusedValue = 999
`,
    );

    // 2nd-hop FFI target (no PureScript import anywhere).
    fs.writeFileSync(
      path.join(dir, 'src', 'FfiDeepTarget.purs'),
      `module FfiDeepTarget (deepTag) where

deepTag :: String
deepTag = "deep-ok"
`,
    );

    // Unimported sys.modules provider (no PureScript import anywhere).
    fs.writeFileSync(
      path.join(dir, 'src', 'UnimportedSysProvider.purs'),
      `module UnimportedSysProvider (providerInit) where

foreign import providerInit :: String
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'UnimportedSysProvider.py'),
      `import sys

sys.modules["_pypurs_unimported_provider_key"] = "sys-found"
providerInit = "ready"
`,
    );

    // Transitive PureScript dep of Nested.FfiOnlyTarget with mixed types + 2nd FFI hop.
    fs.writeFileSync(
      path.join(dir, 'src', 'Nested', 'FfiOnlyDep.purs'),
      `module Nested.FfiOnlyDep (Kind(..), Scale(..), formatPayload) where

data Kind = Alpha Int | Beta Boolean
newtype Scale = Scale Number

foreign import readDeepAndSys :: String -> String

formatPayload :: { label :: String, kind :: Kind, scale :: Scale } -> String
formatPayload rec =
  case rec.kind of
    Alpha _ -> readDeepAndSys rec.label
    Beta flag ->
      case rec.scale of
        Scale _ -> if flag then readDeepAndSys rec.label else "off"
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Nested', 'FfiOnlyDep.py'),
      `import sys
from . import m_FfiDeepTarget as _Deep


def readDeepAndSys(label: str) -> str:
    sys_tag = sys.modules.get("_pypurs_unimported_provider_key", "not-loaded")
    return f"{label}:{_Deep.deepTag}:{sys_tag}"
`,
    );

    // 1st-hop FFI target referenced ONLY via Bridge.py (never imported in PureScript).
    fs.writeFileSync(
      path.join(dir, 'src', 'Nested', 'FfiOnlyTarget.purs'),
      `module Nested.FfiOnlyTarget (runTarget) where

import Nested.FfiOnlyDep (Kind(..), Scale(..), formatPayload)

runTarget :: String -> String
runTarget label = formatPayload { label, kind: Beta true, scale: Scale 1.5 }
`,
    );

    // Bridge imported by Main; its .py file directly imports m_Nested__FfiOnlyTarget.
    fs.writeFileSync(
      path.join(dir, 'src', 'Bridge.purs'),
      `module Bridge (callBridge) where

foreign import callBridge :: String -> String
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Bridge.py'),
      `from . import m_Nested__FfiOnlyTarget as _Target


def callBridge(s: str) -> str:
    return _Target.runTarget(s)
`,
    );

    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main (main) where

import Bridge (callBridge)

foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import printLine :: String -> Effect Unit

main :: Effect Unit
main = printLine (callBridge "ok")
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `def printLine(s: str) -> None:
    print(s)
`,
    );

    const cases = [
      { label: 'release-cached', args: ['--main', 'Main', '--release', '--output', 'out-rel'] },
      { label: 'dev-cached', args: ['--main', 'Main', '--dev', '--output', 'out-dev'] },
      {
        label: 'release-sources-nocache',
        args: [
          '--force',
          '--no-cache',
          '--release',
          '--main',
          'Main',
          '--sources',
          'src/**/*.purs',
          '--output',
          'out-rel-src',
        ],
      },
      {
        label: 'dev-sources-nocache',
        args: [
          '--force',
          '--no-cache',
          '--dev',
          '--main',
          'Main',
          '--sources',
          'src/**/*.purs',
          '--output',
          'out-dev-src',
        ],
      },
    ];

    for (const { label, args } of cases) {
      const outDir = args[args.indexOf('--output') + 1];
      runCli(args, dir);
      assert.equal(
        fs.existsSync(path.join(dir, outDir, '_ps', 'm_Nested__FfiOnlyTarget.py')),
        true,
        `${label}: FfiOnlyTarget must be emitted`,
      );
      assert.equal(
        fs.existsSync(path.join(dir, outDir, '_ps', 'm_Nested__FfiOnlyDep.py')),
        true,
        `${label}: transitive dep FfiOnlyDep must be emitted`,
      );
      assert.equal(
        fs.existsSync(path.join(dir, outDir, '_ps', 'm_FfiDeepTarget.py')),
        true,
        `${label}: 2nd-hop FFI target FfiDeepTarget must be emitted`,
      );
      assert.equal(
        fs.existsSync(path.join(dir, outDir, '_ps', 'm_UnimportedSysProvider.py')),
        true,
        `${label}: unimported sys.modules provider must be emitted`,
      );
      assert.equal(
        fs.existsSync(path.join(dir, outDir, '_ps', 'm_CompletelyUnused.py')),
        false,
        `${label}: unrelated unused module must remain pruned`,
      );
      const out = execFileSync(pythonExe, [`${outDir}/Main/main.py`], {
        cwd: dir,
        encoding: 'utf8',
      }).trim();
      assert.equal(out, 'ok:deep-ok:not-loaded', `${label}: runtime output mismatch`);
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
