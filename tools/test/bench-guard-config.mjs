// Thresholds, CLI parsing, baseline loading, compile/sentinel checks,
// and Markdown summary formatting for `tools/test/ci-benchmark-guard.mjs`.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

export const M4_PRO_CAL_MS = 50.1;

export const runCmd = (cmd, args, opts = {}) => {
  const t0 = performance.now();
  const res = spawnSync(cmd, args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, ...opts });
  return { ...res, wallMs: performance.now() - t0 };
};

export const detectPython = (preferred = null) => {
  const candidates = [
    preferred,
    process.env.PYPURS_PYTHON,
    'python3.13',
    'python3.12',
    'python3',
  ].filter(Boolean);
  for (const exe of candidates) {
    const r = spawnSync(exe, ['-c', 'import sys; assert sys.version_info >= (3, 12)'], {
      stdio: 'ignore',
    });
    if (r.status === 0) return exe;
  }
  throw new Error('Python 3.12+ is required for ci-benchmark-guard');
};

export const parseArgs = (argv, rootDir) => {
  const defaultNative = path.join(rootDir, 'bin/pypurs-native');
  const defaultJs = path.join(rootDir, 'bin/pypurs.js');
  const worktreePolypurs = path.resolve(rootDir, '../../polypurs-pypurs');
  const mainPolypurs = path.resolve(rootDir, '../../polypurs');
  const opts = {
    bin: fs.existsSync(defaultNative) ? defaultNative : defaultJs,
    polypurs: fs.existsSync(worktreePolypurs) ? worktreePolypurs : mainPolypurs,
    baseline: null,
    libRoot: path.resolve(rootDir, '..'),
    python: null,
    summaryFile: process.env.GITHUB_STEP_SUMMARY || null,
    jsonOut: null,
    maxCompileReleaseMs: 90000,
    maxCompileDevMs: 60000,
    maxSingleModuleMs: 15000,
    totalMultiplier: 3.5,
    caseMultiplier: 5.0,
    caseMinBaselineUs: 200,
    caseMinDeltaUs: 3000,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (a === '--bin') opts.bin = path.resolve(argv[++i]);
    else if (a === '--polypurs') opts.polypurs = path.resolve(argv[++i]);
    else if (a === '--baseline') opts.baseline = path.resolve(argv[++i]);
    else if (a === '--lib-root') opts.libRoot = path.resolve(argv[++i]);
    else if (a === '--python') opts.python = argv[++i];
    else if (a === '--summary-file') opts.summaryFile = path.resolve(argv[++i]);
    else if (a === '--json') opts.jsonOut = path.resolve(argv[++i]);
    else if (a === '-h' || a === '--help') {
      console.log(
        'Usage: node tools/test/ci-benchmark-guard.mjs [--bin <pypurs>] [--polypurs <dir>] [--baseline <file>] [--lib-root <dir>] [--python <bin>] [--summary-file <md>] [--json <file>]',
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown option: ${a}`);
    }
  }
  return opts;
};

export const canonicalLabel = (label) =>
  String(label)
    .replace(/\s*\([^)]*\)\s*:?\s*$/, '')
    .replace(/:$/, '');

const resolveBaselinePath = (polypursDir, explicitBaseline) => {
  if (explicitBaseline) return explicitBaseline;
  const resultsDir = path.join(polypursDir, 'docs/benchmark-results');
  if (fs.existsSync(resultsDir)) {
    const candidates = fs
      .readdirSync(resultsDir)
      .filter((name) => /^\d{4}-\d{2}-\d{2}-pypurs-(?:.*-)?full\d+\.json$/.test(name))
      .sort();
    if (candidates.length > 0) {
      return path.join(resultsDir, candidates[candidates.length - 1]);
    }
  }
  throw new Error(`No pypurs full baseline JSON found under ${resultsDir}; pass --baseline <file>`);
};

export const loadBaseline = (polypursDir, explicitBaseline = null) => {
  const baselinePath = resolveBaselinePath(polypursDir, explicitBaseline);
  const data = JSON.parse(fs.readFileSync(baselinePath, 'utf8'));
  const pure = data.suite['pypurs-pure'];
  const allLabels = pure.labels.map(canonicalLabel);
  const allTimesUs = pure.times_us;
  const caseMap = new Map(allLabels.map((l, i) => [l, allTimesUs[i]]));
  const totalMs = allTimesUs.reduce((a, b) => a + b, 0) / 1000;
  return {
    baselinePath,
    allLabels,
    caseMap,
    totalMs,
  };
};

export const parseCompileOutput = (raw) => {
  const totalMatch = raw.match(/^\[pypurs\] backend total: (\d+) ms$/m);
  const feMatch = raw.match(/^\[pypurs\] mu frontend: (\d+) ms$/m);
  const optMatch = raw.match(/^\[pypurs\] optimize \+ emit: (\d+) ms$/m);
  const muMatch = raw.match(/^\[pypurs\] mu: (\d+) compiled, \d+ cached \((\d+) total\)/m);
  const profMatch = raw.match(/^\[pypurs\] build-profile: (\{.+\})$/m);
  const rewriteWarnings = (raw.match(/rewrite limit/gi) || []).length;
  return {
    backendTotalMs: totalMatch ? Number(totalMatch[1]) : null,
    frontendMs: feMatch ? Number(feMatch[1]) : null,
    optEmitMs: optMatch ? Number(optMatch[1]) : null,
    modulesTotal: muMatch ? Number(muMatch[2]) : null,
    profile: profMatch ? JSON.parse(profMatch[1]) : null,
    rewriteWarnings,
  };
};

export const checkCompileGuardrails = (
  rel,
  dev,
  opts,
  failures,
  warnings,
  entryModule = 'AppWip',
) => {
  if (!rel.profile || rel.profile.status !== 'completed') {
    failures.push(
      `Layer 1: --profile-build status is ${rel.profile?.status ?? 'missing'} (expected completed)`,
    );
  }
  if (rel.rewriteWarnings > 0) {
    failures.push(
      `Layer 1: ${rel.rewriteWarnings} rewrite-limit warning(s) detected during ${entryModule} compile`,
    );
  }
  const emittedModules = rel.profile?.modules?.length ?? 0;
  if (emittedModules < 200) {
    failures.push(
      `Layer 1: expected >= 200 profiled modules for ${entryModule}, got ${emittedModules}`,
    );
  }
  for (const [label, metric] of Object.entries(rel.profile?.phases || {})) {
    if ((metric.failed || 0) > 0 || (metric.cancelled || 0) > 0) {
      failures.push(
        `Layer 1: build-profile phase ${label} had ${metric.failed} failed / ${metric.cancelled} cancelled`,
      );
    }
  }
  const slowestModules = (rel.profile?.modules || [])
    .map((m) => ({
      name: m.name,
      ms: Object.values(m.phases || {}).reduce((s, p) => s + (p.ms || 0), 0),
    }))
    .sort((a, b) => b.ms - a.ms);
  if (slowestModules[0] && slowestModules[0].ms > opts.maxSingleModuleMs) {
    failures.push(
      `Layer 2 compile: single module ${slowestModules[0].name} took ${slowestModules[0].ms.toFixed(0)} ms (> ${opts.maxSingleModuleMs} ms cap)`,
    );
  }
  if (rel.backendTotalMs > opts.maxCompileReleaseMs) {
    failures.push(
      `Layer 2 compile: Release total ${rel.backendTotalMs} ms > ${opts.maxCompileReleaseMs} ms cap`,
    );
  } else if (rel.backendTotalMs > opts.maxCompileReleaseMs / 2) {
    warnings.push(
      `Compile Release ${rel.backendTotalMs} ms exceeded 50% of cap (${opts.maxCompileReleaseMs} ms)`,
    );
  }
  if (dev.backendTotalMs > opts.maxCompileDevMs) {
    failures.push(
      `Layer 2 compile: --dev total ${dev.backendTotalMs} ms > ${opts.maxCompileDevMs} ms cap`,
    );
  }
  if (dev.backendTotalMs > rel.backendTotalMs * 1.35) {
    failures.push(
      `Layer 1/2 compile: --dev (${dev.backendTotalMs} ms) is > 1.35x slower than Release (${rel.backendTotalMs} ms)`,
    );
  }
  return slowestModules;
};

export const checkCodegenSentinels = (outDir, pyExe, entryModule = 'AppWip') => {
  const checks = [];
  const readMod = (mod) =>
    fs.readFileSync(path.join(outDir, '_ps', `m_${mod.replace(/\./g, '__')}.py`), 'utf8');

  const tco = readMod('Test.TCO');
  checks.push({
    name: 'TCO loop emitted in Test.TCO',
    ok: /\bwhile True:/.test(tco),
    detail: /\bwhile True:/.test(tco) ? 'while True loop present' : 'missing while True loop',
  });

  const lazy = readMod('Test.LazyEvaluation');
  checks.push({
    name: 'ThunkFusion lowers Test.LazyEvaluation loop',
    ok: /\bfor\s+_/.test(lazy) || /\bwhile\s+/.test(lazy),
    detail: /\bfor\s+_|\bwhile\s+/.test(lazy)
      ? 'iterative fused loop emitted'
      : 'missing fused loop',
  });

  const recs = readMod('Test.Records');
  const recsLoopBody = recs.split('while True:')[1] ?? '';
  const recsOk =
    recsLoopBody.length > 0 && !/\{\*\*/.test(recsLoopBody) && /\["f"\]\s*=/.test(recsLoopBody);
  checks.push({
    name: 'TcoRecordOpt lowers Test.Records without per-iteration dict spread',
    ok: recsOk,
    detail: recsOk
      ? 'copy-once before loop + in-place TCO record updates emitted'
      : 'dict spread detected inside while True loop of Test.Records',
  });

  const lintTargets = [
    path.join(outDir, `${entryModule}/main.py`),
    path.join(outDir, '_ps/runtime.py'),
    path.join(outDir, '_ps/m_Test__TCO.py'),
    path.join(outDir, '_ps/m_Test__Records.py'),
    path.join(outDir, '_ps/m_Test__LazyEvaluation.py'),
  ];
  const compileCheck = runCmd(pyExe, ['-m', 'py_compile', ...lintTargets], { timeout: 15000 });
  checks.push({
    name: `py_compile clean on ${lintTargets.length} core/sentinel Python files`,
    ok: compileCheck.status === 0,
    detail:
      compileCheck.status === 0
        ? 'all syntax-clean'
        : (compileCheck.stderr || compileCheck.stdout).trim(),
  });

  return checks;
};

export const formatSummaryMarkdown = (ctx) => {
  const { opts, cal, rel, relWallMs, dev, devWallMs, baseline, runtime, caps } = ctx;
  const { slowestModules, failures, warnings, entryModule = 'AppWip' } = ctx;
  const nTotal = baseline.allLabels.length;
  const pct = (actual, base) => `${(actual / (base * cal.scale)).toFixed(2)}×`;
  return [
    `## pypurs CI Benchmark & Compile Guardrails (\`polypurs\` ${nTotal}/${nTotal})`,
    '',
    `- **Status:** ${failures.length === 0 ? 'PASS' : `FAIL (${failures.length} violation(s))`}`,
    `- **Binary:** \`${path.basename(opts.bin)}\` · **Runner scale:** \`${cal.scale.toFixed(2)}×\` (calibration \`${cal.calMs.toFixed(1)} ms\` vs M4 Pro \`${M4_PRO_CAL_MS} ms\`)`,
    `- **Oracles:** \`${nTotal} / ${nTotal}\` exact values validated`,
    '',
    `### Compile Time (\`${entryModule}\`, ${rel.modulesTotal} modules)`,
    '| Mode | `mu` frontend | Optimize + emit | Backend total | Wall clock | Cap |',
    '|---|---:|---:|---:|---:|---:|',
    `| Release | ${rel.frontendMs} ms | ${rel.optEmitMs} ms | **${rel.backendTotalMs} ms** | ${Math.round(relWallMs)} ms | ${opts.maxCompileReleaseMs} ms |`,
    `| \`--dev\` | ${dev.frontendMs} ms | ${dev.optEmitMs} ms | **${dev.backendTotalMs} ms** | ${Math.round(devWallMs)} ms | ${opts.maxCompileDevMs} ms |`,
    '',
    '### Runtime Summary (CPython 3.13)',
    '| Group | Measured | Calibrated baseline | Ratio | Cap |',
    '|---|---:|---:|---:|---:|',
    `| **All ${nTotal}** | **${runtime.totalMs.toFixed(2)} ms** | ${(baseline.totalMs * cal.scale).toFixed(2)} ms | **${pct(runtime.totalMs, baseline.totalMs)}** | ${caps.totalCapMs.toFixed(0)} ms |`,
    '',
    '### Highest Runtime Ratios (baseline >= 200 μs)',
    '| Benchmark | Measured | Calibrated baseline | Ratio |',
    '|---|---:|---:|---:|',
    ...runtime.topRatios.map(
      (r) =>
        `| \`${r.label}\` | ${r.actualUs.toFixed(1)} μs | ${(r.baseUs * cal.scale).toFixed(1)} μs | ${r.ratio.toFixed(2)}× |`,
    ),
    '',
    '### Slowest Modules to Compile (Release)',
    '| Module | Compile time |',
    '|---|---:|',
    ...slowestModules.slice(0, 5).map((m) => `| \`${m.name}\` | ${m.ms.toFixed(1)} ms |`),
    '',
    ...(failures.length > 0 ? ['### Failures', ...failures.map((f) => `- ${f}`), ''] : []),
    ...(warnings.length > 0 ? ['### Warnings', ...warnings.map((w) => `- ${w}`), ''] : []),
  ].join('\n');
};
