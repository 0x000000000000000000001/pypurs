/**
 * Helpers for discovering local Python 3.12+ runtimes, resolving local sibling
 * `pypurs-*` checkouts into a temporary Spago workspace, and invoking pypurs.
 */
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
export const ROOT = path.resolve(__dirname, '../..');
export const LIB_ROOT = path.resolve(ROOT, '..');
export const PYPURS_BIN = path.join(ROOT, 'bin', 'pypurs');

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
