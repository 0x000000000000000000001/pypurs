// Verify byte-for-byte identical Python output between JS host (`bin/pypurs.js`)
// and native Rust host (`bin/pypurs-native`).
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = fileURLToPath(new URL('../..', import.meta.url));

const parseArgs = (argv) => {
  const opts = {
    jsBin: 'bin/pypurs.js',
    nativeBin: 'bin/pypurs-native',
    project: null,
    main: 'Main',
    extraFlags: [],
  };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (a === 'hosts') continue;
    else if (a === '--js') opts.jsBin = argv[++i];
    else if (a === '--native') opts.nativeBin = argv[++i];
    else if (a === '--project') opts.project = argv[++i];
    else if (a === '--main') opts.main = argv[++i];
    else opts.extraFlags.push(a);
  }
  return opts;
};

const listPyFiles = (dir, base = dir) => {
  if (!fs.existsSync(dir)) return [];
  const out = [];
  for (const ent of fs
    .readdirSync(dir, { withFileTypes: true })
    .sort((a, b) => a.name.localeCompare(b.name))) {
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) {
      if (ent.name === '.mu-cache' || ent.name === '.pypurs-cache' || ent.name === '__pycache__')
        continue;
      out.push(...listPyFiles(full, base));
    } else if (ent.isFile() && ent.name.endsWith('.py')) {
      out.push(path.relative(base, full).split(path.sep).join('/'));
    }
  }
  return out;
};

const opts = parseArgs(process.argv.slice(2));
if (!opts.project) {
  console.error(
    'Usage: node tools/check/check-output-identity.mjs hosts --js <jsBin> --native <nativeBin> --project <dir> [--main Main] [--bundle] [--dev]',
  );
  process.exit(1);
}

const jsBinAbs = path.resolve(opts.jsBin);
const nativeBinAbs = path.resolve(opts.nativeBin);
const projectAbs = path.resolve(opts.project);
const tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-identity-'));

try {
  let workCwd = projectAbs;
  const spagoYamlPath = path.join(projectAbs, 'spago.yaml');
  if (fs.existsSync(spagoYamlPath) && !fs.existsSync(path.join(projectAbs, '.spago'))) {
    const rawYaml = fs.readFileSync(spagoYamlPath, 'utf8');
    if (/\bpackageSet\s*:/.test(rawYaml)) {
      workCwd = path.join(tmpRoot, 'proj');
      fs.cpSync(projectAbs, workCwd, {
        recursive: true,
        filter: (p) =>
          !['output', '.spago', '.pypurs-cache', '.mu-cache'].includes(path.basename(p)),
      });
      const rewritten = rawYaml.replace(
        /^(\s*path:\s*)(?:"([^"\n]+)"|'([^'\n]+)'|([^\s#\n]+))/gm,
        (_m, prefix, q1, q2, bare) => {
          const rel = q1 ?? q2 ?? bare;
          return `${prefix}${JSON.stringify(path.resolve(projectAbs, rel))}`;
        },
      );
      fs.writeFileSync(path.join(workCwd, 'spago.yaml'), rewritten, 'utf8');
      const spagoBin = path.join(repoRoot, 'node_modules/.bin/spago');
      execFileSync(fs.existsSync(spagoBin) ? spagoBin : 'spago', ['fetch'], {
        cwd: workCwd,
        stdio: 'pipe',
        env: {
          ...process.env,
          PATH: `${path.join(repoRoot, 'node_modules/.bin')}:${process.env.PATH}`,
        },
      });
    }
  }

  const outJs = path.join(tmpRoot, 'out-js');
  const outNative = path.join(tmpRoot, 'out-native');
  const commonFlags = ['--main', opts.main, '--no-cache', '--quiet', ...opts.extraFlags];

  execFileSync('node', ['--stack-size=4096', jsBinAbs, '--output', outJs, ...commonFlags], {
    cwd: workCwd,
    stdio: 'inherit',
  });
  execFileSync(nativeBinAbs, ['--output', outNative, ...commonFlags], {
    cwd: workCwd,
    stdio: 'inherit',
  });

  const jsFiles = listPyFiles(outJs);
  const nativeFiles = listPyFiles(outNative);

  if (JSON.stringify(jsFiles) !== JSON.stringify(nativeFiles)) {
    console.error('File list mismatch between JS and Native hosts!');
    console.error('JS:', jsFiles);
    console.error('Native:', nativeFiles);
    process.exit(1);
  }

  let diffs = 0;
  for (const rel of jsFiles) {
    const a = fs.readFileSync(path.join(outJs, rel));
    const b = fs.readFileSync(path.join(outNative, rel));
    if (!a.equals(b)) {
      console.error(`Byte mismatch in ${rel}: JS=${a.length}B vs Native=${b.length}B`);
      diffs += 1;
    }
  }
  if (diffs > 0) {
    process.exit(1);
  }
  console.log(
    `Output identity OK (${jsFiles.length} .py files byte-for-byte identical for ${opts.project} ${opts.extraFlags.join(' ')})`,
  );
} finally {
  fs.rmSync(tmpRoot, { recursive: true, force: true });
}
