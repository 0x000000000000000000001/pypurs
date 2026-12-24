#!/usr/bin/env node
/**
 * Compile and run `pypurs-*` library test suites (`test/ffi.py` + `Test.Main`
 * in modular and `--bundle-only` modes across Python 3.12+ runtimes).
 *
 * Usage:
 *   node tools/test/run-library-tests.mjs --all
 *   node tools/test/run-library-tests.mjs --tier 1
 *   node tools/test/run-library-tests.mjs prelude effect arrays
 */
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
  LIB_ROOT,
  PYPURS_BIN,
  ROOT,
  buildWorkspaceExtraPackagesYaml,
  detectPythons,
} from './spago-helper.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const MANIFEST = JSON.parse(
  fs.readFileSync(path.join(ROOT, 'tools/libs/libraries-manifest.json'), 'utf8'),
);

function parseArgs(argv) {
  const opts = {
    all: false,
    tier: null,
    pkgs: [],
    dev: false,
    jsHost: false,
    keepTmp: false,
    bin: PYPURS_BIN,
    shard: null,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--all') opts.all = true;
    else if (a === '--dev') opts.dev = true;
    else if (a === '--js') opts.jsHost = true;
    else if (a === '--keep-tmp') opts.keepTmp = true;
    else if (a === '--tier' && i + 1 < argv.length) opts.tier = Number(argv[++i]);
    else if (a === '--bin' && i + 1 < argv.length) opts.bin = path.resolve(argv[++i]);
    else if (a === '--shard' && i + 1 < argv.length) {
      const m = /^(\d+)\/(\d+)$/.exec(argv[++i]);
      if (!m) throw new Error('--shard must be K/N (1-indexed, e.g. 1/4)');
      const index = Number(m[1]);
      const total = Number(m[2]);
      if (index < 1 || index > total) throw new Error(`Invalid shard ${index}/${total}`);
      opts.shard = { index, total };
    } else if (!a.startsWith('-')) opts.pkgs.push(a);
    else throw new Error(`Unknown option: ${a}`);
  }
  return opts;
}

function stripPursPrefix(name) {
  return name.startsWith('purescript-') ? name.slice('purescript-'.length) : name;
}

function readPackageDeps(pkgDir, pkgName) {
  const yamlPath = path.join(pkgDir, 'spago.yaml');
  if (fs.existsSync(yamlPath)) {
    const text = fs.readFileSync(yamlPath, 'utf8');
    const lines = text.split('\n');
    const out = [];
    let skippingWorkspace = false;
    for (const line of lines) {
      if (/^workspace:/.test(line)) {
        skippingWorkspace = true;
        continue;
      }
      if (skippingWorkspace && /^[a-zA-Z0-9_-]+:/.test(line)) {
        skippingWorkspace = false;
      }
      if (!skippingWorkspace) out.push(line);
    }
    return {
      kind: 'yaml',
      pkgSection: out.join('\n').trim(),
    };
  }
  const pursJsonPath = path.join(pkgDir, 'purs.json');
  if (fs.existsSync(pursJsonPath)) {
    const pj = JSON.parse(fs.readFileSync(pursJsonPath, 'utf8'));
    const deps = Object.keys(pj.dependencies || {}).filter((d) => d !== pkgName);
    const testDeps = extractTestDepsFromDhall(pkgDir).filter((d) => d !== pkgName);
    return { kind: 'generated', name: pj.name || pkgName, deps, testDeps };
  }
  const bowerPath = path.join(pkgDir, 'bower.json');
  if (fs.existsSync(bowerPath)) {
    const bw = JSON.parse(fs.readFileSync(bowerPath, 'utf8'));
    const deps = Object.keys(bw.dependencies || {})
      .map(stripPursPrefix)
      .filter((d) => d !== pkgName);
    const devDeps = Object.keys(bw.devDependencies || {})
      .map(stripPursPrefix)
      .filter((d) => d !== pkgName && !deps.includes(d));
    const dhallTestDeps = extractTestDepsFromDhall(pkgDir).filter(
      (d) => d !== pkgName && !deps.includes(d),
    );
    return {
      kind: 'generated',
      name: pkgName,
      deps,
      testDeps: [...new Set([...devDeps, ...dhallTestDeps])],
    };
  }
  return {
    kind: 'generated',
    name: pkgName,
    deps: pkgName === 'prelude' ? [] : ['prelude'],
    testDeps: extractTestDepsFromDhall(pkgDir).filter((d) => d !== pkgName),
  };
}

function extractTestDepsFromDhall(pkgDir) {
  const testDhall = path.join(pkgDir, 'test.dhall');
  if (!fs.existsSync(testDhall)) return [];
  const text = fs.readFileSync(testDhall, 'utf8');
  const matches = [...text.matchAll(/"([a-z0-9-]+)"/g)].map((m) => m[1]);
  return [...new Set(matches.filter((m) => !m.includes('/') && !m.includes('*')))];
}

function testPackage(pkg, pythons, opts) {
  const dir = path.join(LIB_ROOT, `pypurs-${pkg.name}`);
  if (!fs.existsSync(dir)) {
    throw new Error(`Missing library checkout: ${dir}`);
  }

  // 1. Run direct Python FFI unit tests if test/ffi.py exists
  const ffiTest = path.join(dir, 'test', 'ffi.py');
  if (fs.existsSync(ffiTest)) {
    execFileSync('pytest', ['-q', ffiTest], { cwd: dir, stdio: 'inherit' });
  }

  // 2. Build an isolated test workspace referencing all local pypurs-* packages
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), `pypurs-lib-${pkg.name}-`));
  try {
    const info = readPackageDeps(dir, pkg.name);
    let pkgSection;
    if (info.kind === 'yaml') {
      pkgSection = info.pkgSection;
    } else {
      const testDeps = info.testDeps || [];
      const depBlock =
        info.deps.length > 0 ? '\n' + info.deps.map((d) => `    - ${d}`).join('\n') : ' []';
      const testDepBlock =
        testDeps.length > 0 ? '\n' + testDeps.map((d) => `      - ${d}`).join('\n') : ' []';
      pkgSection = `package:\n  name: ${info.name}\n  dependencies:${depBlock}\n  test:\n    main: ${pkg.main}\n    dependencies:${testDepBlock}`;
    }

    fs.symlinkSync(path.join(dir, 'src'), path.join(tmp, 'src'));
    if (fs.existsSync(path.join(dir, 'test'))) {
      fs.cpSync(path.join(dir, 'test'), path.join(tmp, 'test'), { recursive: true });
    }

    const extraYaml = buildWorkspaceExtraPackagesYaml({}, [pkg.name]);
    const spagoYaml = `${pkgSection}\n\nworkspace:\n  packageSet:\n    registry: ${MANIFEST.packageSet}\n  extraPackages:\n${extraYaml}\n`;
    fs.writeFileSync(path.join(tmp, 'spago.yaml'), spagoYaml, 'utf8');

    // Fetch dependencies via spago into temp workspace
    execFileSync('npx', ['spago', 'fetch'], {
      cwd: tmp,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(ROOT, 'node_modules/.bin')}:${process.env.PATH}` },
    });

    const args = ['--spago-test', '--main', pkg.main, '--bundle'];
    if (opts.dev) args.push('--dev');
    const env = { ...process.env };
    if (opts.jsHost) env.PYPURS_JS = '1';

    const isJsBin = opts.bin.endsWith('.js');
    execFileSync(
      isJsBin ? process.execPath : opts.bin,
      isJsBin ? ['--stack-size=4096', opts.bin, ...args] : args,
      { cwd: tmp, env, stdio: 'pipe' },
    );

    const modEntry = path.join(tmp, 'output', pkg.main, 'main.py');
    const bundleEntry = path.join(tmp, 'output', pkg.main, 'main.bundle.py');

    for (const py of pythons) {
      const outMod = execFileSync(py.bin, [modEntry], {
        cwd: tmp,
        encoding: 'utf8',
        stdio: 'pipe',
        timeout: 60_000,
      });
      const outBundle = execFileSync(py.bin, [bundleEntry], {
        cwd: tmp,
        encoding: 'utf8',
        stdio: 'pipe',
        timeout: 60_000,
      });
      if (pkg.expectOutput) {
        if (!outMod.includes(pkg.expectOutput)) {
          throw new Error(`${pkg.name} modular (${py.bin}) missing marker '${pkg.expectOutput}'`);
        }
        if (!outBundle.includes(pkg.expectOutput)) {
          throw new Error(`${pkg.name} bundle (${py.bin}) missing marker '${pkg.expectOutput}'`);
        }
      }
    }
  } finally {
    if (opts.keepTmp) {
      console.log(`  kept tmp: ${tmp}`);
    } else {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  }
}

const opts = parseArgs(process.argv.slice(2));
const pythons = detectPythons();
let targets = MANIFEST.packages;
if (!opts.all) {
  if (opts.tier !== null) targets = targets.filter((p) => p.tier === opts.tier);
  else if (opts.pkgs.length > 0) {
    const wanted = new Set(opts.pkgs);
    targets = targets.filter((p) => wanted.has(p.name));
  } else {
    console.error('Specify --all, --tier N, or package names.');
    process.exit(1);
  }
}

if (opts.shard) {
  targets = targets.filter((_, idx) => idx % opts.shard.total === opts.shard.index - 1);
}

console.log(
  `Testing ${targets.length} pypurs-* libraries${opts.shard ? ` (shard ${opts.shard.index}/${opts.shard.total})` : ''} on ${pythons.map((p) => `${p.bin} (${p.version})`).join(', ')}...`,
);
let passed = 0;
const failed = [];
for (const pkg of targets) {
  const t0 = Date.now();
  try {
    testPackage(pkg, pythons, opts);
    passed++;
    console.log(`  PASS  pypurs-${pkg.name} (${Date.now() - t0} ms)`);
  } catch (err) {
    const out = [err.stdout?.toString(), err.stderr?.toString()].filter(Boolean).join('\n');
    failed.push({ name: pkg.name, error: out || err.message });
    console.error(`  FAIL  pypurs-${pkg.name}: ${err.message}`);
  }
}

console.log(`\nLibrary summary: ${passed}/${targets.length} passed, ${failed.length} failed.`);
if (failed.length > 0) {
  for (const f of failed) {
    console.error(`\n--- pypurs-${f.name} ---\n${f.error}`);
  }
  process.exit(1);
}
