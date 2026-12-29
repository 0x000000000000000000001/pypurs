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
