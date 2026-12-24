#!/usr/bin/env node
/**
 * Initialize local sibling `pypurs-*` repositories from canonical PureScript
 * Registry upstream repositories, preserving all `.purs` and `.js` sources,
 * configuring dual git remotes (`upstream` + `origin`), and scaffolding CI.
 *
 * Usage:
 *   node tools/libs/init-pypurs-libs.mjs [--tier 1|2|3|4] [--pkg name ...] [--jobs N]
 */
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { fileURLToPath } from 'node:url';

const execFileAsync = promisify(execFile);
const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '../..');
const LIB_ROOT = path.resolve(ROOT, '..');
const MANIFEST_PATH = path.join(__dirname, 'libraries-manifest.json');

function parseArgs(argv) {
  const opts = { tier: null, pkgs: [], jobs: 6 };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--tier' && i + 1 < argv.length) {
      opts.tier = Number(argv[++i]);
    } else if (a === '--pkg' && i + 1 < argv.length) {
      opts.pkgs.push(argv[++i]);
    } else if (a === '--jobs' && i + 1 < argv.length) {
      opts.jobs = Math.max(1, Number(argv[++i]));
    } else if (a === '-h' || a === '--help') {
      console.log('Usage: node tools/libs/init-pypurs-libs.mjs [--tier N] [--pkg name] [--jobs N]');
      process.exit(0);
    } else {
      throw new Error(`Unknown option: ${a}`);
    }
  }
  return opts;
}

function ciWorkflow(pkg) {
  const runBlock = pkg.expectOutput
    ? `      - name: Run test suite (modular and bundle)
        run: |
          for entry in output/${pkg.main}/main.py output/${pkg.main}/main.bundle.py; do
            echo "::group::python3 $entry"
            out=$(python3 "$entry")
            printf '%s\\n' "$out"
            echo "::endgroup::"
            grep -qF ${JSON.stringify(pkg.expectOutput)} <<< "$out"
          done`
    : `      - name: Run test suite (modular and bundle)
        run: |
          python3 output/${pkg.main}/main.py
          python3 output/${pkg.main}/main.bundle.py`;

  return `name: CI

on:
  push:
    branches: [main, master]
  pull_request:
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: ci-\${{ github.workflow }}-\${{ github.ref }}
  cancel-in-progress: true

jobs:
  test:
    runs-on: ubuntu-24.04
    timeout-minutes: 15
    strategy:
      fail-fast: false
      matrix:
        python: ['3.12', '3.13']
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Set up Python \${{ matrix.python }}
        uses: actions/setup-python@v5
        with:
          python-version: \${{ matrix.python }}

      - name: Install ruff and pytest
        run: python3 -m pip install --quiet ruff pytest

      - name: Lint and syntax-check Python FFI files
        run: |
          py_files=$(find src test -type f -name '*.py' 2>/dev/null || true)
          if [ -n "$py_files" ]; then
            ruff check --select E4,E7,E9,F $py_files
            python3 -m py_compile $py_files
          fi

      - name: Run direct Python FFI unit tests
        run: |
          if [ -f test/ffi.py ]; then
            pytest -q test/ffi.py
          fi

      - name: Set up Node.js
        uses: actions/setup-node@v4
        with:
          node-version: '22'

      - name: Cache Spago packages
        uses: actions/cache@v4
        with:
          path: |
            ~/.cache/spago-nodejs
            ~/.cache/spago
          key: spago-\${{ runner.os }}-\${{ hashFiles('spago.yaml') }}
          restore-keys: |
            spago-\${{ runner.os }}-

      - name: Install Spago and pypurs
        run: |
          npm install -g spago@1.0.4
          curl -fsSL https://raw.githubusercontent.com/0x000000000000000000001/pypurs/main/install.sh | sh
          echo "$HOME/.local/bin" >> "$GITHUB_PATH"

      - name: Fetch PureScript dependencies
        run: |
          mkdir -p "$RUNNER_TEMP/purs-shim"
          printf '#!/bin/sh\\necho 0.15.16\\n' > "$RUNNER_TEMP/purs-shim/purs"
          chmod +x "$RUNNER_TEMP/purs-shim/purs"
          PATH="$RUNNER_TEMP/purs-shim:$PATH" spago fetch

      - name: Compile PureScript test suite
        run: pypurs --spago-test --main ${pkg.main} --output output --bundle

${runBlock}
`;
}

async function git(cwd, args) {
  const { stdout } = await execFileAsync('git', args, {
    cwd,
    maxBuffer: 16 * 1024 * 1024,
  });
  return stdout.trim();
}

async function ensureRepo(pkg, originOwner) {
  const dirName = `pypurs-${pkg.name}`;
  const dest = path.join(LIB_ROOT, dirName);
  const originUrl = `git@github.com:${originOwner}/${dirName}.git`;

  if (!fs.existsSync(path.join(dest, '.git'))) {
    fs.rmSync(dest, { recursive: true, force: true });
    await execFileAsync(
      'git',
      ['clone', '--origin', 'upstream', '--branch', pkg.tag, '--depth', '1', pkg.upstream, dest],
      { maxBuffer: 16 * 1024 * 1024 },
    );
    await git(dest, ['checkout', '-B', 'main']);
    await git(dest, ['remote', 'add', 'origin', originUrl]);
  } else {
    // Ensure dual remotes are strictly configured
    const remotes = (await git(dest, ['remote'])).split(/\s+/).filter(Boolean);
    if (remotes.includes('upstream')) {
      await git(dest, ['remote', 'set-url', 'upstream', pkg.upstream]);
    } else {
      await git(dest, ['remote', 'add', 'upstream', pkg.upstream]);
    }
    if (remotes.includes('origin')) {
      await git(dest, ['remote', 'set-url', 'origin', originUrl]);
    } else {
      await git(dest, ['remote', 'add', 'origin', originUrl]);
    }
  }

  // Replace upstream workflows with the Python 3.12/3.13 pypurs CI workflow
  const wfDir = path.join(dest, '.github', 'workflows');
  fs.mkdirSync(wfDir, { recursive: true });
  for (const name of fs.readdirSync(wfDir)) {
    if (/\.ya?ml$/i.test(name) && name !== 'ci.yml') {
      fs.unlinkSync(path.join(wfDir, name));
    }
  }
  fs.writeFileSync(path.join(wfDir, 'ci.yml'), ciWorkflow(pkg), 'utf8');

  // Ensure .gitignore covers Python/pypurs outputs
  const giPath = path.join(dest, '.gitignore');
  const existingGi = fs.existsSync(giPath) ? fs.readFileSync(giPath, 'utf8') : '';
  const needed = ['output/', '.spago/', '__pycache__/', '.pytest_cache/', '.venv/'];
  const missing = needed.filter((line) => !existingGi.includes(line));
  if (missing.length > 0) {
    const sep = existingGi && !existingGi.endsWith('\n') ? '\n' : '';
    fs.writeFileSync(giPath, existingGi + sep + missing.join('\n') + '\n', 'utf8');
  }

  return dirName;
}

async function runPool(items, limit, fn) {
  const results = [];
  let next = 0;
  async function worker() {
    while (next < items.length) {
      const idx = next++;
      results[idx] = await fn(items[idx], idx);
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return results;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, 'utf8'));
  let targets = manifest.packages;
  if (opts.tier !== null) {
    targets = targets.filter((p) => p.tier === opts.tier);
  }
  if (opts.pkgs.length > 0) {
    const wanted = new Set(opts.pkgs);
    targets = targets.filter((p) => wanted.has(p.name));
  }

  console.log(`Initializing ${targets.length} pypurs-* repositories in ${LIB_ROOT}...`);
  let done = 0;
  await runPool(targets, opts.jobs, async (pkg) => {
    const dirName = await ensureRepo(pkg, manifest.originOwner);
    done++;
    console.log(
      `  [${done}/${targets.length}] ${dirName} (upstream ${pkg.tag} + origin configured)`,
    );
  });
  console.log(`Done: ${targets.length} repositories ready.`);
}

main().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
