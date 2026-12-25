/**
 * Helpers for discovering local Python 3.12+ runtimes, resolving local sibling
 * `pypurs-*` checkouts into a temporary Spago workspace, and invoking pypurs.
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const ROOT = path.resolve(__dirname, '../..');

export function resolveLibRoot(rootDir = ROOT) {
  const candidates = [
    process.env.PYPURS_LIB_ROOT,
    path.resolve(rootDir, '..'),
    path.resolve(rootDir, '../../pypurs'),
  ].filter(Boolean);
  for (const dir of candidates) {
    if (fs.existsSync(path.join(dir, 'pypurs-prelude', 'spago.yaml'))) {
      return dir;
    }
  }
  return path.resolve(rootDir, '..');
}

export const LIB_ROOT = resolveLibRoot(ROOT);
export const PYPURS_BIN = path.join(ROOT, 'bin', 'pypurs');

export function resolvePypursBin(argv = process.argv.slice(2)) {
  let binPath = PYPURS_BIN;
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--bin' && i + 1 < argv.length) {
      binPath = path.resolve(argv[++i]);
    } else if (argv[i].startsWith('--bin=')) {
      binPath = path.resolve(argv[i].slice('--bin='.length));
    }
  }
  const isJs = binPath.endsWith('.js');
  return {
    binPath,
    isJs,
    cmd: isJs ? process.execPath : binPath,
    baseArgs: isJs ? ['--stack-size=4096', binPath] : [],
  };
}

export function runPypurs(binSpec, args, options = {}) {
  return execFileSync(binSpec.cmd, [...binSpec.baseArgs, ...args], options);
}

export function ensureSpagoEnv(rootDir = ROOT) {
  const nodeBin = path.join(rootDir, 'node_modules/.bin');
  const basePath = `${nodeBin}:${process.env.PATH || ''}`;
  const probe = spawnSync('purs', ['--version'], {
    env: { ...process.env, PATH: basePath },
    stdio: 'ignore',
  });
  if (probe.status === 0) {
    return { ...process.env, PATH: basePath };
  }
  const shimDir = path.join(os.tmpdir(), 'pypurs-purs-shim');
  const shimBin = path.join(shimDir, 'purs');
  fs.mkdirSync(shimDir, { recursive: true });
  if (!fs.existsSync(shimBin)) {
    fs.writeFileSync(shimBin, '#!/bin/sh\necho 0.15.16\n', { mode: 0o755 });
  } else {
    fs.chmodSync(shimBin, 0o755);
  }
  return { ...process.env, PATH: `${shimDir}:${nodeBin}:${process.env.PATH || ''}` };
}

export function runSpagoFetch(cwd, rootDir = ROOT, timeout = 180000) {
  const localSpago = path.join(rootDir, 'node_modules/.bin/spago');
  const spagoBin = fs.existsSync(localSpago) ? localSpago : 'spago';
  const res = spawnSync(spagoBin, ['fetch'], {
    cwd,
    encoding: 'utf8',
    timeout,
    env: ensureSpagoEnv(rootDir),
  });
  if (res.status !== 0) {
    throw new Error(
      `spago fetch failed in ${cwd}:\n${res.stderr || res.stdout || res.error?.message || ''}`,
    );
  }
}

export function detectPythons() {
  const found = [];
  for (const bin of ['python3.12', 'python3.13']) {
    try {
      const out = execFileSync(
        bin,
        ['-c', "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')"],
        {
          encoding: 'utf8',
        },
      ).trim();
      found.push({ bin, version: out });
    } catch {
      // ignore missing
    }
  }
  if (found.length === 0) {
    const out = execFileSync(
      'python3',
      ['-c', "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')"],
      {
        encoding: 'utf8',
      },
    ).trim();
    const [maj, min] = out.split('.').map(Number);
    if (maj < 3 || (maj === 3 && min < 12)) {
      throw new Error(`Python 3.12+ required, found ${out}`);
    }
    found.push({ bin: 'python3', version: out });
  }
  return found;
}

export function listLocalPypursLibs() {
  const libs = {};
  if (!fs.existsSync(LIB_ROOT)) return libs;
  for (const entry of fs.readdirSync(LIB_ROOT, { withFileTypes: true })) {
    if (!entry.isDirectory() || !entry.name.startsWith('pypurs-')) continue;
    const pkgName = entry.name.slice('pypurs-'.length);
    const full = path.join(LIB_ROOT, entry.name);
    if (fs.existsSync(path.join(full, 'src'))) {
      libs[pkgName] = full;
    }
  }
  return libs;
}

export function buildWorkspaceExtraPackagesYaml(extraOverrides = {}, excludeNames = []) {
  const exclude = new Set(excludeNames);
  const libs = { ...listLocalPypursLibs(), ...extraOverrides };
  const lines = [];
  for (const name of Object.keys(libs).sort()) {
    if (exclude.has(name)) continue;
    lines.push(`    ${name}:`);
    lines.push(`      path: ${JSON.stringify(libs[name])}`);
  }
  return lines.join('\n');
}

export function linkSpagoCache(workDir) {
  const rootCache = path.join(ROOT, '.spago');
  const target = path.join(workDir, '.spago');
  if (fs.existsSync(rootCache) && !fs.existsSync(target)) {
    fs.symlinkSync(rootCache, target);
  }
}
