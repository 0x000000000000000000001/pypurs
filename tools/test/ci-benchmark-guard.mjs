#!/usr/bin/env node
// Two-layer CI benchmark & compile-time guardrail powered by pinned polypurs
// and the shared universal calibrator (`polypurs/bin/ci/calibrator.mjs`).
//
// Layer 1 (deterministic, zero timing noise, blocking):
//   - Zero-purs compilation of polypurs full suite (AppWip, 150 benchmarks) in Release and --dev
//   - --profile-build JSON integrity: status === "completed", 0 failed/cancelled spans,
//     0 rewrite-limit warnings in stderr, >= 200 emitted modules
//   - Structural codegen sentinels on hot emitted modules (TCO loop, ThunkFusion,
//     TcoRecordOpt, zero `py_compile` syntax errors)
//   - Emitted `.py` code-size guard (+2% warn / +5% fail when baseline codeSize is recorded)
//   - 100% exact oracle validation across all 150 benchmarks via polypurs/bin/benchmark/validate.py
//
// Layer 2 (universal ~50 ms C11 probe normalization + conditional Pass-2 ABBA):
//   - Interleaves `polypurs/bin/ci/calibrator.mjs` (`cpu_alu` + `mem_alloc`) before & after
//     Release compile, --dev compile, and AppWip runtime execution.
//   - Enforces unified thresholds (+5% warn, +10% runtime / +15% compile fail) when a
//     calibrated baseline exists, with safe fallback ceilings for legacy baseline JSONs.
//   - Optional `--base-compiler <path> --ab-on-alert` escalates Pass-1 alerts into paired
//     interleaved ABBA (+5% blocking gate; zero overhead when Pass-1 is green).
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  M4_PRO_CAL_MS,
  canonicalLabel,
  checkCodegenSentinels,
  checkCompileGuardrails,
  detectPython,
  dirSizeBytes,
  formatSummaryMarkdown,
  loadBaseline,
  parseArgs,
  parseCompileOutput,
  runCmd,
} from './bench-guard-config.mjs';
import { ensureSpagoEnv } from './spago-helper.mjs';

const rootDir = fileURLToPath(new URL('../..', import.meta.url));

const calibrateRunner = (pyExe) => {
  const script = `
import json, time
def cal():
    s = 0
    for i in range(1_000_000):
        s = (s + ((i * 31) ^ (i >> 3))) & 0x3FFFFFFF
    return s
cal()
best = 1e9
for _ in range(7):
    t0 = time.perf_counter_ns()
    res = cal()
    ms = (time.perf_counter_ns() - t0) / 1e6
    if ms < best:
        best = ms
print(json.dumps({"cal_ms": round(best, 3), "checksum": res}))
`;
  const res = runCmd(pyExe, ['-B', '-c', script], { timeout: 30000 });
  if (res.status !== 0) {
    throw new Error(`Python calibration failed: ${res.stderr || res.stdout}`);
  }
  const parsed = JSON.parse(res.stdout.trim());
  if (parsed.checksum !== 659256736) {
    throw new Error(`Unexpected calibration checksum: ${parsed.checksum}`);
  }
  const rawScale = parsed.cal_ms / M4_PRO_CAL_MS;
  const scale = Math.min(4.0, Math.max(1.0, rawScale));
  return { calMs: parsed.cal_ms, rawScale, scale };
};

const prepareWorkspace = (polypursDir, libRoot, pyExe) => {
  const casesJson = path.join(polypursDir, 'bin/benchmark/cases.json');
  if (!fs.existsSync(casesJson)) {
    throw new Error(
      `Invalid --polypurs checkout (missing bin/benchmark/cases.json): ${polypursDir}`,
    );
  }
  const entryModule = 'AppWip';
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-bench-guard-'));
  const srcOut = path.join(work, 'src');

  const genScript = `
import pathlib, sys
sys.path.insert(0, ${JSON.stringify(path.join(polypursDir, 'bin/benchmark'))})
from status_suite import all_cases, copy_suite_sources, generate_suite_module, suite_config
copy_suite_sources(pathlib.Path(${JSON.stringify(srcOut)}), source_root=pathlib.Path(${JSON.stringify(path.join(polypursDir, 'src'))}), suffixes={'.purs', '.py'})
cases = all_cases()
pathlib.Path(${JSON.stringify(path.join(srcOut, 'AppWip.purs'))}).write_text(
    generate_suite_module(cases, module_name='AppWip', mode='pure')
)
yaml_tmpl = pathlib.Path(${JSON.stringify(path.join(polypursDir, 'run/bak/pypurs/spago.pypurs.yaml'))}).read_text()
yaml_text = yaml_tmpl.replace('../pypurs/', ${JSON.stringify(path.resolve(libRoot) + '/')})
pathlib.Path(${JSON.stringify(path.join(work, 'spago.yaml'))}).write_text(suite_config(yaml_text))
`;
  const genRes = runCmd(pyExe, ['-B', '-c', genScript], { cwd: polypursDir, timeout: 30000 });
  if (genRes.status !== 0) {
    throw new Error(`Failed to prepare benchmark workspace:\n${genRes.stderr || genRes.stdout}`);
  }

  const base = path.join(polypursDir, 'run/bak/pypurs');
  if (fs.existsSync(path.join(base, 'spago.lock'))) {
    fs.copyFileSync(path.join(base, 'spago.lock'), path.join(work, 'spago.lock'));
  }
  if (fs.existsSync(path.join(base, '.spago'))) {
    fs.symlinkSync(path.join(base, '.spago'), path.join(work, '.spago'));
  } else {
    const spagoBin = path.join(rootDir, 'node_modules/.bin/spago');
    const fetched = runCmd(fs.existsSync(spagoBin) ? spagoBin : 'spago', ['fetch'], {
      cwd: work,
      timeout: 180000,
      env: ensureSpagoEnv(rootDir),
    });
    if (fetched.status !== 0) {
      throw new Error(`spago fetch failed:\n${fetched.stderr || fetched.stdout}`);
    }
  }
  return { work, entryModule };
};

const invokeCompiler = (compilerBin, work, entryModule, label, extraArgs) => {
  const isJsBin = compilerBin.endsWith('.js');
  const fullArgs = ['--spago', '--no-cache', '--main', entryModule, ...extraArgs];
  const res = runCmd(
    isJsBin ? process.execPath : compilerBin,
    isJsBin ? ['--stack-size=4096', compilerBin, ...fullArgs] : fullArgs,
    { cwd: work, timeout: 180000 },
  );
  if (res.status !== 0) {
    throw new Error(
      `${entryModule} ${label} compile failed (${res.status}):\n${res.stderr.slice(-2000)}`,
    );
  }
  const parsed = parseCompileOutput(`${res.stderr}\n${res.stdout}`);
  return { parsed, wallMs: res.wallMs };
};

const runAndValidateBenchmarks = (work, polypursDir, pyExe, entryModule, outDirName = 'output') => {
  const execRes = runCmd(pyExe, ['-B', path.join(work, `${outDirName}/${entryModule}/main.py`)], {
    cwd: work,
    timeout: 240000,
  });
  if (execRes.status !== 0) {
    throw new Error(
      `Python execution failed (${execRes.status}):\n${(execRes.stderr || execRes.stdout).slice(-2000)}`,
    );
  }

  const valScript = `
import json, sys
sys.path.insert(0, ${JSON.stringify(path.join(polypursDir, 'bin/benchmark'))})
from status_suite import all_cases, validate_cases_output
data = sys.stdin.read()
res = validate_cases_output(data, all_cases(), 'pure', selection='wip-included')
print(json.dumps(res))
`;
  const valRes = runCmd(pyExe, ['-B', '-c', valScript], {
    input: execRes.stdout,
    timeout: 30000,
  });
  if (valRes.status !== 0) {
    throw new Error(`Oracle validation failed:\n${valRes.stderr || valRes.stdout}`);
  }
  return JSON.parse(valRes.stdout);
};

const evaluateRuntimeGuardrails = (validated, baseline, cal, opts, failures) => {
  const allLabels = validated.labels.map(canonicalLabel);
  const allTimesUs = validated.times_us;
  const actualMap = new Map(allLabels.map((label, i) => [label, allTimesUs[i]]));
  const missingActual = baseline.allLabels.filter((l) => !Number.isFinite(actualMap.get(l)));
  if (missingActual.length > 0) {
    failures.push(
      `Layer 1 runtime: missing ${missingActual.length} benchmark timing(s) (${missingActual.slice(0, 5).join(', ')})`,
    );
  }
  const totalMs = allTimesUs.reduce((a, b) => a + b, 0) / 1000;
  const totalCapMs = Math.max(3000, baseline.totalMs * cal.scale * opts.totalMultiplier);
  const nTotal = baseline.allLabels.length;

  console.log(
    `Runtime (${allLabels.length}/${nTotal} oracles PASS): total=${totalMs.toFixed(2)} ms (cap ${totalCapMs.toFixed(0)} ms)`,
  );

  if (!baseline.calibrated && (!Number.isFinite(totalMs) || totalMs > totalCapMs)) {
    failures.push(
      `Layer 2 runtime: ${nTotal} total ${totalMs.toFixed(2)} ms > ${totalCapMs.toFixed(0)} ms cap (calibrated baseline ${(baseline.totalMs * cal.scale).toFixed(1)} ms)`,
    );
  }

  const rows = allLabels.map((label, i) => ({
    label,
    actualUs: allTimesUs[i],
    baseUs: baseline.caseMap.get(label) ?? allTimesUs[i],
  }));

  for (const r of rows) {
    const calBase = r.baseUs * cal.scale;
    r.ratio = r.actualUs / calBase;
    if (
      r.baseUs >= opts.caseMinBaselineUs &&
      r.actualUs > calBase * opts.caseMultiplier &&
      r.actualUs - calBase > opts.caseMinDeltaUs
    ) {
      failures.push(
        `Layer 2 runtime explosion: ${r.label} = ${r.actualUs.toFixed(1)} us vs calibrated baseline ${calBase.toFixed(1)} us (${r.ratio.toFixed(2)}x > ${opts.caseMultiplier}x cap)`,
      );
    }
  }

  const topSlowest = [...rows].sort((a, b) => b.actualUs - a.actualUs).slice(0, 6);
  const topRatios = [...rows]
    .filter((r) => r.baseUs >= opts.caseMinBaselineUs)
    .sort((a, b) => b.ratio - a.ratio)
    .slice(0, 6);

  return {
    runtime: { totalMs, labels: allLabels, times_us: allTimesUs, topSlowest, topRatios },
    caps: { totalCapMs },
  };
};

const stripPayload = (interleaved) => {
  const { payload: _ignored, ...rest } = interleaved;
  return rest;
};

const recordEvaluation = (ev, failures, warnings) => {
  if (ev.status === 'fail') failures.push(`${ev.name}: ${ev.reason}`);
  else if (ev.status === 'warn') warnings.push(`${ev.name}: ${ev.reason}`);
};

const main = async () => {
  const opts = parseArgs(process.argv.slice(2), rootDir);
  if (!fs.existsSync(opts.bin)) throw new Error(`Missing pypurs binary: ${opts.bin}`);
  if (opts.baseCompiler && !fs.existsSync(opts.baseCompiler)) {
    throw new Error(`Missing --base-compiler binary: ${opts.baseCompiler}`);
  }
  const pyExe = detectPython(opts.python);

  const calibratorPath = path.join(opts.polypurs, 'bin/ci/calibrator.mjs');
  if (!fs.existsSync(calibratorPath)) {
    throw new Error(`Missing universal calibrator: ${calibratorPath}`);
  }
  const { runUniversalProbe, measureInterleaved, runPairedAB, evaluateMetric, DEFAULT_THRESHOLDS } =
    await import(pathToFileURL(calibratorPath).href);

  const failures = [];
  const warnings = [];
  const evaluations = [];
  const abResults = {};

  const probe = runUniversalProbe({ rounds: 1, cacheDir: opts.probeCacheDir });
  console.log(
    `Universal probe (${probe.kind}): cpu=${probe.cpu_ms} ms, mem=${probe.mem_ms} ms, composite=${probe.composite_ms} ms`,
  );

  const cal = calibrateRunner(pyExe);
  console.log(
    `Legacy Python calibration (${pyExe}): ${cal.calMs.toFixed(1)} ms (M4 Pro ref ${M4_PRO_CAL_MS} ms, scale=${cal.scale.toFixed(2)}x)`,
  );

  const baseline = loadBaseline(opts.polypurs, opts.baseline);
  const { work, entryModule } = prepareWorkspace(opts.polypurs, opts.libRoot, pyExe);

  try {
    const measureCompile = (label, extraArgs) => {
      const m = measureInterleaved(
        () => {
          const out = invokeCompiler(opts.bin, work, entryModule, label, extraArgs);
          const elapsedMs = out.parsed.backendTotalMs ?? out.wallMs;
          return { elapsedMs, payload: out };
        },
        { profile: 'composite', rounds: 1, warmup: 0, cacheDir: opts.probeCacheDir },
      );
      const { parsed, wallMs } = m.payload;
      console.log(
        `Compile ${label.padEnd(7)} (${entryModule}, ${parsed.modulesTotal} mods): backend=${parsed.backendTotalMs} ms (mu=${parsed.frontendMs} ms, opt+emit=${parsed.optEmitMs} ms, wall=${Math.round(wallMs)} ms, norm=${m.normMedianRatio.toFixed(2)}x)`,
      );
      return { parsed, wallMs, interleaved: stripPayload(m) };
    };

    const {
      parsed: rel,
      wallMs: relWallMs,
      interleaved: relInterleaved,
    } = measureCompile('Release', ['--profile-build', '--output', 'output']);
    const {
      parsed: dev,
      wallMs: devWallMs,
      interleaved: devInterleaved,
    } = measureCompile('--dev', ['--dev', '--profile-build', '--output', 'output-dev']);

    const codeSize = {
      releaseBytes: dirSizeBytes(path.join(work, 'output'), '.py'),
      devBytes: dirSizeBytes(path.join(work, 'output-dev'), '.py'),
    };
    console.log(
      `Code size (.py): Release=${codeSize.releaseBytes} B, --dev=${codeSize.devBytes} B`,
    );

    const slowestModules = checkCompileGuardrails(rel, dev, opts, failures, warnings, entryModule);
    const sentinels = checkCodegenSentinels(path.join(work, 'output'), pyExe, entryModule);
    for (const s of sentinels) {
      console.log(`  [${s.ok ? 'PASS' : 'FAIL'}] ${s.name}: ${s.detail}`);
      if (!s.ok) failures.push(`Layer 1 sentinel: ${s.name} (${s.detail})`);
    }

    const rtMeasured = measureInterleaved(
      () => {
        const val = runAndValidateBenchmarks(work, opts.polypurs, pyExe, entryModule, 'output');
        const sumMs = val.times_us.reduce((a, b) => a + b, 0) / 1000;
        return { elapsedMs: sumMs, payload: val };
      },
      { profile: 'composite', rounds: 1, warmup: 0, cacheDir: opts.probeCacheDir },
    );
    const validated = rtMeasured.payload;
    const runtimeInterleaved = stripPayload(rtMeasured);
    const { runtime, caps } = evaluateRuntimeGuardrails(validated, baseline, cal, opts, failures);

    // Layer 1 deterministic code-size evaluation (+2% warn / +5% fail).
    if (baseline.codeSize?.releaseBytes) {
      const ev = evaluateMetric({
        name: 'release_code_size',
        kind: 'code_size',
        currentValue: codeSize.releaseBytes,
        baselineValue: baseline.codeSize.releaseBytes,
        thresholds: DEFAULT_THRESHOLDS,
      });
      evaluations.push(ev);
      recordEvaluation(ev, failures, warnings);
    }

    // Layer 2 Pass 1 normalized evaluations + conditional Pass 2 ABBA escalation.
    const maybeEscalate = (ev, name, kind, currentValue, baselineValue, rawDelta, runAb) => {
      if (ev.needsAb && opts.abOnAlert && opts.baseCompiler) {
        console.log(`Escalating ${name} to Pass-2 paired ABBA (${opts.abPairs} pairs)...`);
        const ab = runAb();
        abResults[name] = ab;
        const resolved = evaluateMetric({
          name,
          kind,
          currentValue,
          baselineValue,
          rawDelta,
          thresholds: DEFAULT_THRESHOLDS,
          abResult: ab,
        });
        console.log(`  ABBA ${name}: ${resolved.status.toUpperCase()} (${resolved.reason})`);
        return resolved;
      }
      return ev;
    };

    if (baseline.calibrated?.releaseCompileNorm) {
      const rawDelta =
        baseline.calibrated.releaseCompileMs != null
          ? rel.backendTotalMs - baseline.calibrated.releaseCompileMs
          : null;
      let ev = evaluateMetric({
        name: 'compile_release',
        kind: 'compile',
        currentValue: relInterleaved.normMedianRatio,
        baselineValue: baseline.calibrated.releaseCompileNorm,
        rawDelta,
        thresholds: DEFAULT_THRESHOLDS,
      });
      ev = maybeEscalate(
        ev,
        'compile_release',
        'compile',
        relInterleaved.normMedianRatio,
        baseline.calibrated.releaseCompileNorm,
        rawDelta,
        () =>
          runPairedAB(
            () => {
              const r = invokeCompiler(opts.baseCompiler, work, entryModule, 'base-Release', [
                '--output',
                'output-ab-base',
              ]);
              return { elapsedMs: r.parsed.backendTotalMs ?? r.wallMs, payload: null };
            },
            () => {
              const r = invokeCompiler(opts.bin, work, entryModule, 'head-Release', [
                '--output',
                'output-ab-head',
              ]);
              return { elapsedMs: r.parsed.backendTotalMs ?? r.wallMs, payload: null };
            },
            { pairs: opts.abPairs, warmupPairs: opts.abWarmupPairs },
          ),
      );
      evaluations.push(ev);
      recordEvaluation(ev, failures, warnings);
    }

    if (baseline.calibrated?.devCompileNorm) {
      const rawDelta =
        baseline.calibrated.devCompileMs != null
          ? dev.backendTotalMs - baseline.calibrated.devCompileMs
          : null;
      let ev = evaluateMetric({
        name: 'compile_dev',
        kind: 'compile',
        currentValue: devInterleaved.normMedianRatio,
        baselineValue: baseline.calibrated.devCompileNorm,
        rawDelta,
        thresholds: DEFAULT_THRESHOLDS,
      });
      ev = maybeEscalate(
        ev,
        'compile_dev',
        'compile',
        devInterleaved.normMedianRatio,
        baseline.calibrated.devCompileNorm,
        rawDelta,
        () =>
          runPairedAB(
            () => {
              const r = invokeCompiler(opts.baseCompiler, work, entryModule, 'base-dev', [
                '--dev',
                '--output',
                'output-ab-dev-base',
              ]);
              return { elapsedMs: r.parsed.backendTotalMs ?? r.wallMs, payload: null };
            },
            () => {
              const r = invokeCompiler(opts.bin, work, entryModule, 'head-dev', [
                '--dev',
                '--output',
                'output-ab-dev-head',
              ]);
              return { elapsedMs: r.parsed.backendTotalMs ?? r.wallMs, payload: null };
            },
            { pairs: opts.abPairs, warmupPairs: opts.abWarmupPairs },
          ),
      );
      evaluations.push(ev);
      recordEvaluation(ev, failures, warnings);
    }

    if (baseline.calibrated?.runtimeNorm) {
      const rawDelta =
        baseline.calibrated.runtimeMs != null
          ? runtime.totalMs - baseline.calibrated.runtimeMs
          : null;
      let ev = evaluateMetric({
        name: 'runtime_total',
        kind: 'runtime',
        currentValue: runtimeInterleaved.normMedianRatio,
        baselineValue: baseline.calibrated.runtimeNorm,
        rawDelta,
        thresholds: DEFAULT_THRESHOLDS,
      });
      ev = maybeEscalate(
        ev,
        'runtime_total',
        'runtime',
        runtimeInterleaved.normMedianRatio,
        baseline.calibrated.runtimeNorm,
        rawDelta,
        () => {
          invokeCompiler(opts.baseCompiler, work, entryModule, 'base-Release', [
            '--output',
            'output-ab-rt-base',
          ]);
          return runPairedAB(
            () => {
              const v = runAndValidateBenchmarks(
                work,
                opts.polypurs,
                pyExe,
                entryModule,
                'output-ab-rt-base',
              );
              return { elapsedMs: v.times_us.reduce((a, b) => a + b, 0) / 1000, payload: null };
            },
            () => {
              const v = runAndValidateBenchmarks(work, opts.polypurs, pyExe, entryModule, 'output');
              return { elapsedMs: v.times_us.reduce((a, b) => a + b, 0) / 1000, payload: null };
            },
            { pairs: opts.abPairs, warmupPairs: opts.abWarmupPairs },
          );
        },
      );
      evaluations.push(ev);
      recordEvaluation(ev, failures, warnings);
    }

    const summaryMd = formatSummaryMarkdown({
      opts,
      cal,
      probe,
      rel,
      relWallMs,
      relInterleaved,
      dev,
      devWallMs,
      devInterleaved,
      baseline,
      runtime,
      runtimeInterleaved,
      codeSize,
      caps,
      evaluations,
      abResults,
      slowestModules,
      failures,
      warnings,
      entryModule,
    });
    if (opts.summaryFile) fs.appendFileSync(opts.summaryFile, `${summaryMd}\n`);
    if (opts.jsonOut) {
      const payload = {
        ok: failures.length === 0,
        probe,
        calibration: cal,
        codeSize,
        compile: {
          release: { ...rel, interleaved: relInterleaved },
          dev: { ...dev, interleaved: devInterleaved },
          slowestModules: slowestModules.slice(0, 10),
        },
        sentinels,
        runtime: { ...runtime, interleaved: runtimeInterleaved },
        evaluations,
        abResults,
        failures,
        warnings,
      };
      fs.writeFileSync(opts.jsonOut, `${JSON.stringify(payload, null, 2)}\n`);
    }

    if (failures.length > 0) {
      console.error('\nBENCHMARK GUARD FAILED:');
      for (const f of failures) console.error(`  - ${f}`);
      process.exit(1);
    }
    console.log(
      '\nPASS: all Layer 1 deterministic invariants and Layer 2 compile/runtime guardrails passed.',
    );
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
};

await main();
