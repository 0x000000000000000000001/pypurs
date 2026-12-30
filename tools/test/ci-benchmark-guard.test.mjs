import assert from 'node:assert/strict';
import test from 'node:test';
import {
  DEFAULT_INCREMENTAL_CAPS,
  evaluateIncrementalChecks,
  formatSummaryMarkdown,
  parseCompileOutput,
} from './bench-guard-config.mjs';

test('parseCompileOutput extracts mu, cache, timing, profile, and existing fields', () => {
  const raw = [
    '[pypurs] mu: 1 compiled, 259 cached (260 total) [in-memory]',
    '[pypurs] stubs: 259 cached, 0 materialized',
    '[pypurs] mu frontend: 42 ms',
    '[pypurs] cache: 259 hits, 1 misses, 1 stores',
    '[pypurs] optimize + emit: 118 ms',
    '[pypurs] build-profile: {"version":1,"status":"completed","phases":{},"modules":[{"name":"AppWip","source":"optimized","phases":{}}]}',
    '[pypurs] backend total: 175 ms',
  ].join('\n');

  const parsed = parseCompileOutput(raw);
  assert.equal(parsed.backendTotalMs, 175);
  assert.equal(parsed.frontendMs, 42);
  assert.equal(parsed.optEmitMs, 118);
  assert.equal(parsed.modulesTotal, 260);
  assert.equal(parsed.muCompiled, 1);
  assert.equal(parsed.muCached, 259);
  assert.equal(parsed.muTotal, 260);
  assert.equal(parsed.cacheHits, 259);
  assert.equal(parsed.cacheMisses, 1);
  assert.equal(parsed.cacheStores, 1);
  assert.equal(parsed.rewriteWarnings, 0);
  assert.equal(parsed.profile?.status, 'completed');
  assert.equal(parsed.profile?.modules?.length, 1);
});

test('parseCompileOutput returns nulls when cache or mu lines are absent', () => {
  const raw = [
    '[pypurs] backend total: 95 ms',
    'warning: rewrite limit exceeded',
    'warning: REWRITE LIMIT hit again',
  ].join('\n');

  const parsed = parseCompileOutput(raw);
  assert.equal(parsed.backendTotalMs, 95);
  assert.equal(parsed.frontendMs, null);
  assert.equal(parsed.optEmitMs, null);
  assert.equal(parsed.modulesTotal, null);
  assert.equal(parsed.muCompiled, null);
  assert.equal(parsed.muCached, null);
  assert.equal(parsed.muTotal, null);
  assert.equal(parsed.cacheHits, null);
  assert.equal(parsed.cacheMisses, null);
  assert.equal(parsed.cacheStores, null);
  assert.equal(parsed.profile, null);
  assert.equal(parsed.rewriteWarnings, 2);
});

const makeHealthyScenarios = ({ muTotal = 260, activeTotal = 260 } = {}) => ({
  warmNoop: {
    parsed: {
      muCompiled: 0,
      muCached: muTotal,
      muTotal,
      cacheHits: activeTotal,
      cacheMisses: 0,
      cacheStores: 0,
      backendTotalMs: 120,
      profile: {
        status: 'completed',
        modules: [
          { name: 'Bench', source: 'cache', phases: {} },
          { name: 'AppWip', source: 'cache', phases: {} },
        ],
      },
    },
    wallMs: 180,
  },
  entryLiteral: {
    parsed: {
      muCompiled: 1,
      muCached: muTotal - 1,
      muTotal,
      cacheHits: activeTotal - 1,
      cacheMisses: 1,
      cacheStores: 1,
      backendTotalMs: 240,
    },
    wallMs: 310,
  },
  entryStructural: {
    parsed: {
      muCompiled: 1,
      muCached: muTotal - 1,
      muTotal,
      cacheHits: activeTotal - 1,
      cacheMisses: 1,
      cacheStores: 1,
      backendTotalMs: 255,
    },
    wallMs: 330,
  },
  sharedUtility: {
    parsed: {
      muCompiled: 1,
      muCached: muTotal - 1,
      muTotal,
      cacheHits: activeTotal - 2,
      cacheMisses: 2,
      cacheStores: 2,
      backendTotalMs: 410,
    },
    wallMs: 490,
  },
  devWarmNoop: {
    parsed: {
      muCompiled: 0,
      muCached: muTotal,
      muTotal,
      cacheHits: muTotal,
      cacheMisses: 0,
      cacheStores: 0,
      backendTotalMs: 110,
    },
    wallMs: 160,
  },
});

test('evaluateIncrementalChecks passes when all 5 scenarios satisfy Layer 1 and Layer 2', () => {
  const res = evaluateIncrementalChecks({
    ...makeHealthyScenarios({ muTotal: 260, activeTotal: 260 }),
    opts: DEFAULT_INCREMENTAL_CAPS,
  });
  assert.equal(res.ok, true);
  assert.deepEqual(res.failures, []);
  assert.equal(res.checks.length, 5);
  assert.ok(res.checks.every((c) => c.ok));
});

test('evaluateIncrementalChecks supports Purlog-pruned active module totals', () => {
  // Release Purlog.Demand prunes dead/re-export modules (e.g. Prelude) so activeTotal < muTotal.
  const res = evaluateIncrementalChecks({
    ...makeHealthyScenarios({ muTotal: 300, activeTotal: 275 }),
    opts: DEFAULT_INCREMENTAL_CAPS,
  });
  assert.equal(res.ok, true);
  assert.deepEqual(res.failures, []);

  const broken = makeHealthyScenarios({ muTotal: 300, activeTotal: 275 });
  broken.entryLiteral.parsed.cacheHits = 270;
  const badRes = evaluateIncrementalChecks({ ...broken, opts: DEFAULT_INCREMENTAL_CAPS });
  assert.equal(badRes.ok, false);
  assert.ok(badRes.failures.some((f) => f.includes('entryLiteral') && f.includes('cacheHits')));
});

test('evaluateIncrementalChecks catches warmNoop regressions (compiled, misses, stores, optimized)', () => {
  const s = makeHealthyScenarios();
  s.warmNoop.parsed.muCompiled = 1;
  s.warmNoop.parsed.muCached = 259;
  s.warmNoop.parsed.cacheMisses = 1;
  s.warmNoop.parsed.cacheStores = 1;
  s.warmNoop.parsed.profile.modules.push({ name: 'Test.TCO', source: 'optimized', phases: {} });

  const res = evaluateIncrementalChecks(s);
  assert.equal(res.ok, false);
  assert.ok(res.failures.some((f) => f.includes('warmNoop') && f.includes('muCompiled')));
  assert.ok(res.failures.some((f) => f.includes('warmNoop') && f.includes('muCached')));
  assert.ok(res.failures.some((f) => f.includes('warmNoop') && f.includes('cacheMisses')));
  assert.ok(res.failures.some((f) => f.includes('warmNoop') && f.includes('cacheStores')));
  assert.ok(res.failures.some((f) => f.includes('warmNoop') && f.includes('optimized')));
});

test('evaluateIncrementalChecks catches entryLiteral, entryStructural, sharedUtility, and devWarmNoop failures', () => {
  const s = makeHealthyScenarios();
  s.entryLiteral.parsed.muCompiled = 2;
  s.entryLiteral.parsed.cacheMisses = 2;
  s.entryLiteral.parsed.cacheHits = 258;
  s.entryStructural.parsed.cacheHits = 250;
  s.sharedUtility.parsed.cacheMisses = 12;
  s.devWarmNoop.parsed.muCompiled = 1;
  s.devWarmNoop.parsed.cacheMisses = 1;

  const res = evaluateIncrementalChecks(s);
  assert.equal(res.ok, false);
  assert.ok(res.failures.some((f) => f.includes('entryLiteral') && f.includes('muCompiled')));
  assert.ok(res.failures.some((f) => f.includes('entryLiteral') && f.includes('cacheMisses')));
  assert.ok(res.failures.some((f) => f.includes('entryStructural') && f.includes('cacheHits')));
  assert.ok(res.failures.some((f) => f.includes('sharedUtility') && f.includes('cacheMisses')));
  assert.ok(res.failures.some((f) => f.includes('devWarmNoop') && f.includes('muCompiled')));
  assert.ok(res.failures.some((f) => f.includes('devWarmNoop') && f.includes('cacheMisses')));
});

test('evaluateIncrementalChecks catches missing cache/mu lines (nulls do not pass <= 3)', () => {
  const missing = parseCompileOutput('[pypurs] backend total: 100 ms\n');
  const res = evaluateIncrementalChecks({
    warmNoop: { parsed: missing, wallMs: 100 },
    entryLiteral: { parsed: missing, wallMs: 100 },
    entryStructural: { parsed: missing, wallMs: 100 },
    sharedUtility: { parsed: missing, wallMs: 100 },
    devWarmNoop: { parsed: missing, wallMs: 100 },
  });
  assert.equal(res.ok, false);
  for (const name of [
    'warmNoop',
    'entryLiteral',
    'entryStructural',
    'sharedUtility',
    'devWarmNoop',
  ]) {
    const check = res.checks.find((c) => c.name === name);
    assert.equal(check?.ok, false, `${name} must fail when compiler cache output is missing`);
  }
});

test('evaluateIncrementalChecks enforces Layer 2 wall-clock anti-explosion caps and flat inputs', () => {
  const res = evaluateIncrementalChecks({
    warmNoop: {
      muCompiled: 0,
      muCached: 200,
      muTotal: 200,
      cacheHits: 200,
      cacheMisses: 0,
      cacheStores: 0,
      wallMs: 10001,
    },
    entryLiteral: {
      muCompiled: 1,
      muTotal: 200,
      cacheHits: 199,
      cacheMisses: 1,
      wallMs: 15001,
    },
    entryStructural: {
      muCompiled: 1,
      muTotal: 200,
      cacheHits: 199,
      cacheMisses: 1,
      wallMs: 500,
    },
    sharedUtility: {
      muCompiled: 1,
      muTotal: 200,
      cacheMisses: 3,
      wallMs: 20001,
    },
    devWarmNoop: null,
  });
  assert.equal(res.ok, false);
  assert.equal(res.checks.length, 4);
  assert.ok(res.failures.some((f) => f.includes('Layer 2 incremental/warmNoop')));
  assert.ok(res.failures.some((f) => f.includes('Layer 2 incremental/entryLiteral')));
  assert.ok(res.failures.some((f) => f.includes('Layer 2 incremental/sharedUtility')));
  assert.equal(
    res.failures.some((f) => f.includes('entryStructural')),
    false,
  );
});

test('formatSummaryMarkdown renders additive incremental section and remains backwards-compatible', () => {
  const baseCtx = {
    opts: { bin: '/tmp/pypurs-native', maxCompileReleaseMs: 90000, maxCompileDevMs: 60000 },
    cal: { calMs: 50.1, scale: 1.0 },
    probe: { kind: 'c11', cpu_ms: 25, mem_ms: 25, composite_ms: 25 },
    rel: { modulesTotal: 260, frontendMs: 500, optEmitMs: 1200, backendTotalMs: 1800 },
    relWallMs: 1850,
    relInterleaved: null,
    dev: { modulesTotal: 260, frontendMs: 450, optEmitMs: 800, backendTotalMs: 1300 },
    devWallMs: 1350,
    devInterleaved: null,
    baseline: { allLabels: ['A'], totalMs: 100 },
    runtime: { totalMs: 100, topRatios: [] },
    runtimeInterleaved: null,
    codeSize: { releaseBytes: 1000, devBytes: 1200 },
    caps: { totalCapMs: 3000 },
    evaluations: [],
    abResults: {},
    slowestModules: [],
    failures: [],
    warnings: [],
    entryModule: 'AppWip',
  };

  const legacyMd = formatSummaryMarkdown(baseCtx);
  assert.equal(legacyMd.includes('Incremental Cache & Early-Cutoff Checks'), false);

  const inc = evaluateIncrementalChecks(makeHealthyScenarios());
  const withIncMd = formatSummaryMarkdown({ ...baseCtx, incremental: inc });
  assert.equal(withIncMd.includes('### Incremental Cache & Early-Cutoff Checks'), true);
  assert.equal(withIncMd.includes('`warmNoop`'), true);
  assert.equal(withIncMd.includes('`sharedUtility`'), true);
  assert.equal(withIncMd.includes('`devWarmNoop`'), true);
});
