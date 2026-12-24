// Single-file executable JS host bundler for pypurs (bin/pypurs.js).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createHash } from 'node:crypto';
import { isBuiltin } from 'node:module';
import { build } from 'esbuild';

const result = await build({
  entryPoints: ['output/Main/index.js'],
  bundle: true,
  platform: 'node',
  format: 'cjs',
  write: false,
  metafile: true,
  footer: { js: '//# sourceURL=pypurs-backend.cjs' },
});
for (const output of Object.values(result.metafile.outputs)) {
  for (const dependency of output.imports) {
    assert.ok(
      dependency.external && isBuiltin(dependency.path),
      `Unfingerprinted host dependency: ${dependency.path}`,
    );
  }
}
const source = result.outputFiles[0].text;
const pboInputs = Object.keys(result.metafile.inputs)
  .filter((file) => file.startsWith('output/PureScript.Backend.Optimizer.'))
  .sort();
const versions = {
  pypursVersion: JSON.parse(fs.readFileSync('package.json', 'utf8')).version,
  pboVersion:
    'compiled-' +
    createHash('sha256')
      .update(JSON.stringify(pboInputs.map((file) => [file, fs.readFileSync(file, 'utf8')])))
      .digest('hex'),
};

function start(source, versions) {
  const backend = createHash('sha256')
    .update(JSON.stringify(['pypurs-executable', 1, source, versions, start.toString()]))
    .digest('hex');
  const compiled = { exports: {} };
  const require = createRequire(import.meta.url);
  new Function('require', 'module', 'exports', source)(require, compiled, compiled.exports);
  compiled.exports.mainWithToolchain({
    ...versions,
    backend,
    nodeVersion: process.versions.node,
    v8Version: process.versions.v8,
    platform: process.platform,
    arch: process.arch,
  })();
}

const executable =
  '#!/usr/bin/env node\n' +
  "import { createHash } from 'node:crypto';\nimport { createRequire } from 'node:module';\n" +
  `const source = ${JSON.stringify(source)};\nconst versions = ${JSON.stringify(versions)};\n` +
  start.toString() +
  '\nstart(source, versions);\n';
fs.mkdirSync('bin', { recursive: true });
fs.writeFileSync('bin/pypurs.js.tmp', executable, { mode: 0o755 });
fs.renameSync('bin/pypurs.js.tmp', 'bin/pypurs.js');
console.log(`Bundled bin/pypurs.js (${Buffer.byteLength(executable)} bytes)`);
