// Thresholds, CLI parsing, baseline loading, compile/sentinel checks,
// code-size accounting, and Markdown summary formatting for `tools/test/ci-benchmark-guard.mjs`.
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

export const dirSizeBytes = (rootPath, suffix = '.py') => {
  if (!fs.existsSync(rootPath)) return 0;
  let total = 0;
  const walk = (dir) => {
    for (const ent of fs.readdirSync(dir, { withFileTypes: true })) {
      if (ent.name === '__pycache__' || ent.name.startsWith('.')) continue;
      const full = path.join(dir, ent.name);
      if (ent.isDirectory()) walk(full);
      else if (ent.isFile() && (!suffix || ent.name.endsWith(suffix))) {
        total += fs.statSync(full).size;
      }
    }
  };
  walk(rootPath);
  return total;
};

export const parseArgs = (argv, rootDir) => {
  const defaultNative = path.join(rootDir, 'bin/pypurs-native');
  const defaultJs = path.join(rootDir, 'bin/pypurs.js');
  const worktreePolypurs = path.resolve(rootDir, '../../polypurs-pypurs');
  const mainPolypurs = path.resolve(rootDir, '../../polypurs');
  const opts = {
    bin: fs.existsSync(defaultNative) ? defaultNative : defaultJs,
    baseCompiler: null,
    abOnAlert: false,
    abPairs: 7,
    abWarmupPairs: 1,
    probeCacheDir: null,
    polypurs: fs.existsSync(worktreePolypurs) ? worktreePolypurs : mainPolypurs,
    baseline: null,
    libRoot: path.resolve(rootDir, '..'),
    python: null,
    summaryFile: process.env.GITHUB_STEP_SUMMARY || null,
    jsonOut: null,
    maxCompileReleaseMs: 90000,
    maxCompileDevMs: 60000,
    maxSingleModuleMs: 15000,
    maxWarmNoopMs: 10000,
    maxIncSingleMs: 15000,
    maxIncSharedMs: 20000,
    totalMultiplier: 3.5,
    caseMultiplier: 5.0,
    caseMinBaselineUs: 200,
    caseMinDeltaUs: 3000,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (a === '--bin') opts.bin = path.resolve(argv[++i]);
    else if (a === '--base-compiler') opts.baseCompiler = path.resolve(argv[++i]);
    else if (a === '--ab-on-alert') opts.abOnAlert = true;
    else if (a === '--ab-pairs') opts.abPairs = Math.max(1, Number(argv[++i]) || 7);
    else if (a === '--ab-warmup-pairs') opts.abWarmupPairs = Math.max(0, Number(argv[++i]) || 0);
    else if (a === '--probe-cache-dir') opts.probeCacheDir = path.resolve(argv[++i]);
    else if (a === '--polypurs') opts.polypurs = path.resolve(argv[++i]);
    else if (a === '--baseline') opts.baseline = path.resolve(argv[++i]);
    else if (a === '--lib-root') opts.libRoot = path.resolve(argv[++i]);
    else if (a === '--python') opts.python = argv[++i];
    else if (a === '--summary-file') opts.summaryFile = path.resolve(argv[++i]);
    else if (a === '--json') opts.jsonOut = path.resolve(argv[++i]);
    else if (a === '-h' || a === '--help') {
      console.log(
        'Usage: node tools/test/ci-benchmark-guard.mjs [--bin <pypurs>] [--base-compiler <pypurs>] [--ab-on-alert] [--ab-pairs <n>] [--polypurs <dir>] [--baseline <file>] [--lib-root <dir>] [--python <bin>] [--summary-file <md>] [--json <file>]',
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
  const pure = data.suite?.['pypurs-pure'];
  const allLabels = pure
    ? pure.labels.map(canonicalLabel)
    : (data.runtime?.labels || []).map(canonicalLabel);
  const allTimesUs = pure ? pure.times_us : data.runtime?.times_us || [];
  const caseMap = new Map(allLabels.map((l, i) => [l, allTimesUs[i]]));
  const totalMs =
    allTimesUs.length > 0
      ? allTimesUs.reduce((a, b) => a + b, 0) / 1000
      : Number(data.runtime?.totalMs ?? 0);

  const relNorm = data.compile?.release?.interleaved?.normMedianRatio ?? null;
  const devNorm = data.compile?.dev?.interleaved?.normMedianRatio ?? null;
  const rtNorm = data.runtime?.interleaved?.normMedianRatio ?? null;
  const calibrated =
    relNorm != null || devNorm != null || rtNorm != null
      ? {
          releaseCompileNorm: relNorm,
          releaseCompileMs: data.compile?.release?.backendTotalMs ?? null,
          devCompileNorm: devNorm,
          devCompileMs: data.compile?.dev?.backendTotalMs ?? null,
          runtimeNorm: rtNorm,
          runtimeMs: data.runtime?.totalMs ?? totalMs,
        }
      : null;

  const codeSize =
    data.codeSize?.releaseBytes != null || data.codeSize?.devBytes != null
      ? {
          releaseBytes: data.codeSize.releaseBytes ?? null,
          devBytes: data.codeSize.devBytes ?? null,
        }
      : null;

  return {
    baselinePath,
    allLabels,
    caseMap,
    totalMs,
    calibrated,
    codeSize,
  };
};

export const parseCompileOutput = (raw) => {
  const totalMatch = raw.match(/^\[pypurs\] backend total: (\d+) ms$/m);
  const feMatch = raw.match(/^\[pypurs\] mu frontend: (\d+) ms$/m);
  const optMatch = raw.match(/^\[pypurs\] optimize \+ emit: (\d+) ms$/m);
  const muMatch = raw.match(/^\[pypurs\] mu: (\d+) compiled, (\d+) cached \((\d+) total\)/m);
  const cacheMatch = raw.match(/^\[pypurs\] cache: (\d+) hits, (\d+) misses, (\d+) stores/m);
  const profMatch = raw.match(/^\[pypurs\] build-profile: (\{.+\})$/m);
  const rewriteWarnings = (raw.match(/rewrite limit/gi) || []).length;
  const muTotal = muMatch ? Number(muMatch[3]) : null;
  return {
    backendTotalMs: totalMatch ? Number(totalMatch[1]) : null,
    frontendMs: feMatch ? Number(feMatch[1]) : null,
    optEmitMs: optMatch ? Number(optMatch[1]) : null,
    modulesTotal: muTotal,
    muCompiled: muMatch ? Number(muMatch[1]) : null,
    muCached: muMatch ? Number(muMatch[2]) : null,
    muTotal,
    cacheHits: cacheMatch ? Number(cacheMatch[1]) : null,
    cacheMisses: cacheMatch ? Number(cacheMatch[2]) : null,
    cacheStores: cacheMatch ? Number(cacheMatch[3]) : null,
    profile: profMatch ? JSON.parse(profMatch[1]) : null,
    rewriteWarnings,
  };
};

export const DEFAULT_INCREMENTAL_CAPS = {
  maxWarmNoopMs: 10000,
  maxIncSingleMs: 15000,
  maxIncSharedMs: 20000,
};

const isNonNegInt = (v) => typeof v === 'number' && Number.isInteger(v) && v >= 0;
const isPosInt = (v) => typeof v === 'number' && Number.isInteger(v) && v > 0;

const unpackScenario = (scenario) => {
  if (!scenario || typeof scenario !== 'object') return null;
  if (scenario.parsed && typeof scenario.parsed === 'object') {
    return { ...scenario.parsed, wallMs: scenario.wallMs ?? scenario.parsed.wallMs ?? null };
  }
  return scenario;
};

const scenarioElapsedMs = (sc) => {
  if (typeof sc.wallMs === 'number' && Number.isFinite(sc.wallMs)) return sc.wallMs;
  if (typeof sc.backendTotalMs === 'number' && Number.isFinite(sc.backendTotalMs)) {
    return sc.backendTotalMs;
  }
  return null;
};

// Pure evaluator for incremental build cache & early-cutoff checks.
// Layer 1 enforces deterministic mu/cache/profile invariants; Layer 2 enforces generous
// wall-clock anti-explosion caps.
// Note on Release Purlog.Demand: pure re-export/dead modules (such as Prelude) are counted
// in `muTotal` but pruned before backend caching, so `cacheHits + cacheMisses` equals the
// active backend module count (`warmNoop.cacheHits + warmNoop.cacheMisses <= muTotal`).
// When `warmNoop` supplies an active cache total for the same `muTotal`, single-file entry
// edits compare `cacheHits` against `activeTotal - 1` (which equals `muTotal - 1` whenever
// no modules are pruned, and falls back to `muTotal - 1` when `warmNoop` is omitted).
export const evaluateIncrementalChecks = ({
  warmNoop = null,
  entryLiteral = null,
  entryStructural = null,
  sharedUtility = null,
  devWarmNoop = null,
  opts = {},
} = {}) => {
  const maxWarmNoopMs = opts.maxWarmNoopMs ?? DEFAULT_INCREMENTAL_CAPS.maxWarmNoopMs;
  const maxIncSingleMs = opts.maxIncSingleMs ?? DEFAULT_INCREMENTAL_CAPS.maxIncSingleMs;
  const maxIncSharedMs = opts.maxIncSharedMs ?? DEFAULT_INCREMENTAL_CAPS.maxIncSharedMs;
  const failures = [];
  const checks = [];

  const recordCheck = (name, sc, elapsedMs, capMs, reasons, extra = {}) => {
    failures.push(...reasons);
    const muSummary =
      sc.muCompiled != null || sc.muTotal != null
        ? `mu=${sc.muCompiled ?? '?'}c/${sc.muCached ?? '?'}h (${sc.muTotal ?? '?'})`
        : 'mu=n/a';
    const cacheSummary =
      sc.cacheHits != null || sc.cacheMisses != null || sc.cacheStores != null
        ? `cache=${sc.cacheHits ?? '?'}h/${sc.cacheMisses ?? '?'}m/${sc.cacheStores ?? '?'}s`
        : 'cache=n/a';
    const timeSummary = elapsedMs != null ? `${Math.round(elapsedMs)} ms (cap ${capMs} ms)` : 'n/a';
    const ok = reasons.length === 0;
    checks.push({
      name,
      ok,
      detail: ok ? `${muSummary}, ${cacheSummary}, ${timeSummary}` : reasons.join('; '),
      elapsedMs,
      capMs,
      muCompiled: sc.muCompiled ?? null,
      muCached: sc.muCached ?? null,
      muTotal: sc.muTotal ?? null,
      cacheHits: sc.cacheHits ?? null,
      cacheMisses: sc.cacheMisses ?? null,
      cacheStores: sc.cacheStores ?? null,
      ...extra,
    });
  };

  const warm = unpackScenario(warmNoop);
  if (warm) {
    const reasons = [];
    if (!isPosInt(warm.muTotal)) {
      reasons.push(`Layer 1 incremental/warmNoop: missing/invalid muTotal (${warm.muTotal})`);
    }
    if (warm.muCompiled !== 0) {
      reasons.push(
        `Layer 1 incremental/warmNoop: expected muCompiled === 0, got ${warm.muCompiled}`,
      );
    }
    if (isPosInt(warm.muTotal) && warm.muCached !== warm.muTotal) {
      reasons.push(
        `Layer 1 incremental/warmNoop: expected muCached === muTotal (${warm.muTotal}), got ${warm.muCached}`,
      );
    }
    if (warm.cacheMisses !== 0) {
      reasons.push(
        `Layer 1 incremental/warmNoop: expected cacheMisses === 0, got ${warm.cacheMisses}`,
      );
    }
    if (warm.cacheStores !== 0) {
      reasons.push(
        `Layer 1 incremental/warmNoop: expected cacheStores === 0, got ${warm.cacheStores}`,
      );
    }
    if (
      warm.cacheHits !== undefined &&
      (!isPosInt(warm.cacheHits) || (isPosInt(warm.muTotal) && warm.cacheHits > warm.muTotal))
    ) {
      reasons.push(
        `Layer 1 incremental/warmNoop: expected cacheHits in 1..${warm.muTotal}, got ${warm.cacheHits}`,
      );
    }
    const optimizedModules = Array.isArray(warm.profile?.modules)
      ? warm.profile.modules.filter((m) => m && m.source === 'optimized').length
      : null;
    if (optimizedModules !== null && optimizedModules !== 0) {
      reasons.push(
        `Layer 1 incremental/warmNoop: expected 0 modules with source === "optimized", got ${optimizedModules}`,
      );
    }
    const elapsedMs = scenarioElapsedMs(warm);
    if (elapsedMs != null && elapsedMs > maxWarmNoopMs) {
      reasons.push(
        `Layer 2 incremental/warmNoop: wall time ${Math.round(elapsedMs)} ms > ${maxWarmNoopMs} ms cap`,
      );
    }
    recordCheck('warmNoop', warm, elapsedMs, maxWarmNoopMs, reasons, { optimizedModules });
  }

  const warmActiveTotal =
    warm && isPosInt(warm.cacheHits) && isNonNegInt(warm.cacheMisses)
      ? warm.cacheHits + warm.cacheMisses
      : null;

  const checkSingleEntryEdit = (name, rawScenario) => {
    const sc = unpackScenario(rawScenario);
    if (!sc) return;
    const reasons = [];
    if (!isPosInt(sc.muTotal)) {
      reasons.push(`Layer 1 incremental/${name}: missing/invalid muTotal (${sc.muTotal})`);
    }
    if (sc.muCompiled !== 1) {
      reasons.push(`Layer 1 incremental/${name}: expected muCompiled === 1, got ${sc.muCompiled}`);
    }
    if (sc.cacheMisses !== 1) {
      reasons.push(
        `Layer 1 incremental/${name}: expected cacheMisses === 1, got ${sc.cacheMisses}`,
      );
    }
    const expectedCacheTotal =
      warmActiveTotal != null && warm?.muTotal === sc.muTotal ? warmActiveTotal : sc.muTotal;
    if (isPosInt(expectedCacheTotal)) {
      const expectedHits = expectedCacheTotal - 1;
      if (sc.cacheHits !== expectedHits) {
        reasons.push(
          `Layer 1 incremental/${name}: expected cacheHits === ${expectedHits} (active total ${expectedCacheTotal} - 1), got ${sc.cacheHits}`,
        );
      }
    } else if (!isNonNegInt(sc.cacheHits)) {
      reasons.push(`Layer 1 incremental/${name}: missing/invalid cacheHits (${sc.cacheHits})`);
    }
    const elapsedMs = scenarioElapsedMs(sc);
    if (elapsedMs != null && elapsedMs > maxIncSingleMs) {
      reasons.push(
        `Layer 2 incremental/${name}: wall time ${Math.round(elapsedMs)} ms > ${maxIncSingleMs} ms cap`,
      );
    }
    recordCheck(name, sc, elapsedMs, maxIncSingleMs, reasons);
  };

  checkSingleEntryEdit('entryLiteral', entryLiteral);
  checkSingleEntryEdit('entryStructural', entryStructural);

  const shared = unpackScenario(sharedUtility);
  if (shared) {
    const reasons = [];
    if (shared.muTotal !== undefined && !isPosInt(shared.muTotal)) {
      reasons.push(`Layer 1 incremental/sharedUtility: invalid muTotal (${shared.muTotal})`);
    }
    if (shared.muCompiled !== 1) {
      reasons.push(
        `Layer 1 incremental/sharedUtility: expected muCompiled === 1, got ${shared.muCompiled}`,
      );
    }
    if (!isPosInt(shared.cacheMisses) || shared.cacheMisses > 3) {
      reasons.push(
        `Layer 1 incremental/sharedUtility: expected 1 <= cacheMisses <= 3, got ${shared.cacheMisses}`,
      );
    }
    const elapsedMs = scenarioElapsedMs(shared);
    if (elapsedMs != null && elapsedMs > maxIncSharedMs) {
      reasons.push(
        `Layer 2 incremental/sharedUtility: wall time ${Math.round(elapsedMs)} ms > ${maxIncSharedMs} ms cap`,
      );
    }
    recordCheck('sharedUtility', shared, elapsedMs, maxIncSharedMs, reasons);
  }

  const devWarm = unpackScenario(devWarmNoop);
  if (devWarm) {
    const reasons = [];
    if (devWarm.muTotal !== undefined && !isPosInt(devWarm.muTotal)) {
      reasons.push(`Layer 1 incremental/devWarmNoop: invalid muTotal (${devWarm.muTotal})`);
    }
    if (devWarm.muCompiled !== 0) {
      reasons.push(
        `Layer 1 incremental/devWarmNoop: expected muCompiled === 0, got ${devWarm.muCompiled}`,
      );
    }
    if (devWarm.cacheMisses !== 0) {
      reasons.push(
        `Layer 1 incremental/devWarmNoop: expected cacheMisses === 0, got ${devWarm.cacheMisses}`,
      );
    }
    const elapsedMs = scenarioElapsedMs(devWarm);
    if (elapsedMs != null && elapsedMs > maxWarmNoopMs) {
      reasons.push(
        `Layer 2 incremental/devWarmNoop: wall time ${Math.round(elapsedMs)} ms > ${maxWarmNoopMs} ms cap`,
      );
    }
    recordCheck('devWarmNoop', devWarm, elapsedMs, maxWarmNoopMs, reasons);
  }

  return {
    ok: failures.length === 0,
    failures,
    checks,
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

const formatNorm = (m) =>
  m ? `\`${m.normMedianRatio.toFixed(2)}x\` (probe ${m.probeMedianMs.toFixed(1)} ms)` : 'n/a';

export const formatSummaryMarkdown = (ctx) => {
  const { opts, cal, probe, rel, relWallMs, relInterleaved, dev, devWallMs, devInterleaved } = ctx;
  const { baseline, runtime, runtimeInterleaved, codeSize, caps, evaluations, abResults } = ctx;
  const { slowestModules, failures, warnings, incremental, entryModule = 'AppWip' } = ctx;
  const nTotal = baseline.allLabels.length;
  const pct = (actual, base) => (base > 0 ? `${(actual / (base * cal.scale)).toFixed(2)}x` : 'n/a');
  const probeLine = probe
    ? `\`${probe.kind}\` (cpu=\`${probe.cpu_ms} ms\`, mem=\`${probe.mem_ms} ms\`, composite=\`${probe.composite_ms} ms\`)`
    : 'n/a';

  return [
    `## pypurs CI Benchmark & Compile Guardrails (\`polypurs\` ${nTotal}/${nTotal})`,
    '',
    `- **Status:** ${failures.length === 0 ? 'PASS' : `FAIL (${failures.length} violation(s))`}`,
    `- **Binary:** \`${path.basename(opts.bin)}\` · **Universal probe:** ${probeLine}`,
    `- **Legacy Python scale:** \`${cal.scale.toFixed(2)}x\` (\`${cal.calMs.toFixed(1)} ms\` vs M4 Pro \`${M4_PRO_CAL_MS} ms\`) · **Code size:** Release \`${codeSize.releaseBytes} B\`, \`--dev\` \`${codeSize.devBytes} B\``,
    `- **Oracles:** \`${nTotal} / ${nTotal}\` exact values validated`,
    '',
    `### Compile Time (\`${entryModule}\`, ${rel.modulesTotal} modules)`,
    '| Mode | `mu` frontend | Optimize + emit | Backend total | Wall clock | Normalized ratio | Cap |',
    '|---|---:|---:|---:|---:|---:|---:|',
    `| Release | ${rel.frontendMs} ms | ${rel.optEmitMs} ms | **${rel.backendTotalMs} ms** | ${Math.round(relWallMs)} ms | ${formatNorm(relInterleaved)} | ${opts.maxCompileReleaseMs} ms |`,
    `| \`--dev\` | ${dev.frontendMs} ms | ${dev.optEmitMs} ms | **${dev.backendTotalMs} ms** | ${Math.round(devWallMs)} ms | ${formatNorm(devInterleaved)} | ${opts.maxCompileDevMs} ms |`,
    '',
    '### Runtime Summary (CPython 3.13)',
    '| Group | Measured | Calibrated baseline | Ratio | Normalized ratio | Cap |',
    '|---|---:|---:|---:|---:|---:|',
    `| **All ${nTotal}** | **${runtime.totalMs.toFixed(2)} ms** | ${(baseline.totalMs * cal.scale).toFixed(2)} ms | **${pct(runtime.totalMs, baseline.totalMs)}** | ${formatNorm(runtimeInterleaved)} | ${caps.totalCapMs.toFixed(0)} ms |`,
    '',
    ...(evaluations && evaluations.length > 0
      ? [
          '### Unified Calibrator Evaluations',
          '| Metric | Kind | Status | Ratio | Detail |',
          '|---|---|---|---:|---|',
          ...evaluations.map(
            (e) =>
              `| \`${e.name}\` | \`${e.kind}\` | **${e.status.toUpperCase()}** | ${Number(e.ratio).toFixed(3)}x | ${e.reason} |`,
          ),
          '',
        ]
      : []),
    ...(abResults && Object.keys(abResults).length > 0
      ? [
          '### Pass-2 Paired Interleaved ABBA Escalations',
          '| Metric | Pairs | Base median | Head median | Paired ratio | Delta |',
          '|---|---:|---:|---:|---:|---:|',
          ...Object.entries(abResults).map(
            ([k, r]) =>
              `| \`${k}\` | ${r.pairs} | ${r.baseMedianMs.toFixed(2)} ms | ${r.headMedianMs.toFixed(2)} ms | ${r.pairedMedianRatio.toFixed(4)}x | ${r.deltaMs >= 0 ? '+' : ''}${r.deltaMs.toFixed(2)} ms |`,
          ),
          '',
        ]
      : []),
    ...(incremental && Array.isArray(incremental.checks) && incremental.checks.length > 0
      ? [
          '### Incremental Cache & Early-Cutoff Checks',
          '| Scenario | Status | `mu` (compiled / cached) | Cache (hits / misses / stores) | Wall clock | Cap |',
          '|---|---|---:|---:|---:|---:|',
          ...incremental.checks.map((c) => {
            const muCell =
              c.muCompiled != null && c.muTotal != null
                ? `${c.muCompiled} / ${c.muCached ?? c.muTotal - c.muCompiled} (${c.muTotal})`
                : 'n/a';
            const cacheCell =
              c.cacheHits != null || c.cacheMisses != null || c.cacheStores != null
                ? `${c.cacheHits ?? 'n/a'} / ${c.cacheMisses ?? 'n/a'} / ${c.cacheStores ?? 'n/a'}`
                : 'n/a';
            const wallCell = c.elapsedMs != null ? `${Math.round(c.elapsedMs)} ms` : 'n/a';
            const capCell = c.capMs != null ? `${c.capMs} ms` : 'n/a';
            return `| \`${c.name}\` | **${c.ok ? 'PASS' : 'FAIL'}** | ${muCell} | ${cacheCell} | ${wallCell} | ${capCell} |`;
          }),
          '',
        ]
      : []),
    '### Highest Runtime Ratios (baseline >= 200 us)',
    '| Benchmark | Measured | Calibrated baseline | Ratio |',
    '|---|---:|---:|---:|',
    ...runtime.topRatios.map(
      (r) =>
        `| \`${r.label}\` | ${r.actualUs.toFixed(1)} us | ${(r.baseUs * cal.scale).toFixed(1)} us | ${r.ratio.toFixed(2)}x |`,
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
