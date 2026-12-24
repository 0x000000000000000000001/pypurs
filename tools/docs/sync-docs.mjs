#!/usr/bin/env node
// Synchronize (or --check) the package.json version and pinned pypurs-*
// revisions across compiler source, Nix flake, installer, README, and docs.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const rootDir = fileURLToPath(new URL('../..', import.meta.url));
const checkOnly = process.argv.includes('--check');

const pkg = JSON.parse(fs.readFileSync(path.join(rootDir, 'package.json'), 'utf8'));
const sources = JSON.parse(fs.readFileSync(path.join(rootDir, 'bootstrap-sources.json'), 'utf8'));
const ver = pkg.version;
if (!/^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$/.test(ver)) {
  throw new Error(`Invalid SemVer in package.json: ${ver}`);
}

const VER_RE = '\\d+\\.\\d+\\.\\d+(?:-[0-9A-Za-z.-]+)?';
const REPO = 'https://github.com/0x000000000000000000001/pypurs';
const TAG = `v${ver}`;
const fence = (lang, lines) => '```' + lang + '\n' + lines.join('\n') + '\n```';

const libraryEntries = Object.entries(sources.libraries ?? {}).sort(([a], [b]) =>
  a.localeCompare(b),
);
const libPin = (name) => {
  const pin = sources.libraries?.[name];
  if (!pin || !/^[a-f0-9]{40}$/.test(pin.rev) || !pin.url) {
    throw new Error(`bootstrap-sources.json: invalid library pin for ${name}`);
  }
  return pin;
};
const extraPackagesLines = (entries) => [
  '  extraPackages:',
  ...entries.flatMap(([name, pin]) => [
    `    ${name}:`,
    `      git: ${pin.url}`,
    `      ref: ${pin.rev}`,
  ]),
];

const QUICKSTART_SPAGO_BLOCK = [
  '<!-- pypurs:libraries-spago:start -->',
  fence('yaml', [
    'package:',
    '  name: my-app',
    '  dependencies:',
    '    - prelude',
    '    - effect',
    '    - console',
    '',
    'workspace:',
    '  packageSet:',
    '    registry: 77.10.1',
    ...extraPackagesLines(['prelude', 'effect', 'console'].map((name) => [name, libPin(name)])),
  ]),
  '<!-- pypurs:libraries-spago:end -->',
].join('\n');

const QUICKSTART_CLONE_BLOCK = [
  '<!-- pypurs:libraries-clone:start -->',
  fence('bash', [
    'cd ..',
    ...['prelude', 'effect', 'console'].flatMap((name) => {
      const pin = libPin(name);
      return [`git clone ${pin.url}`, `git -C pypurs-${name} checkout --detach ${pin.rev}`];
    }),
    'cd hello',
  ]),
  '<!-- pypurs:libraries-clone:end -->',
].join('\n');

const MIGRATION_LIBRARIES_BLOCK = [
  '<!-- pypurs:libraries-migration:start -->',
  `Pinned revisions for \`${TAG}\` from [\`bootstrap-sources.json\`](${REPO}/blob/${TAG}/bootstrap-sources.json) (see the [Libraries guide](libraries.md) for all ${libraryEntries.length} pinned core ports):`,
  '',
  fence('yaml', [
    'workspace:',
    '  packageSet:',
    '    registry: 77.10.1',
    ...extraPackagesLines(
      ['prelude', 'effect', 'console', 'arrays', 'strings', 'aff'].map((name) => [
        name,
        libPin(name),
      ]),
    ),
  ]),
  '<!-- pypurs:libraries-migration:end -->',
].join('\n');

const LIBRARIES_CATALOG_BLOCK = [
  '<!-- pypurs:libraries-catalog:start -->',
  `Pinned revisions for \`${TAG}\` from [\`bootstrap-sources.json\`](${REPO}/blob/${TAG}/bootstrap-sources.json) (${libraryEntries.length} core ports):`,
  '',
  '<details>',
  `<summary>Copy-pasteable <code>workspace.extraPackages</code> snippet (all ${libraryEntries.length} pinned core ports)</summary>`,
  '',
  fence('yaml', [
    'workspace:',
    '  packageSet:',
    '    registry: 77.10.1',
    ...extraPackagesLines(libraryEntries),
  ]),
  '',
  '</details>',
  '',
  '| Package | Repository | Pinned commit |',
  '| --- | --- | --- |',
  ...libraryEntries.map(([name, pin]) => {
    const repoUrl = pin.url.replace(/\.git$/, '');
    const repoName = repoUrl.split('/').pop();
    return `| \`${name}\` | [${repoName}](${repoUrl}) | \`${pin.rev.slice(0, 12)}\` |`;
  }),
  '<!-- pypurs:libraries-catalog:end -->',
].join('\n');

const IDENTITY_BLOCK = [
  '<!-- pypurs:identity:start -->',
  '| Item | Source of truth |',
  '| --- | --- |',
  `| Package | \`${pkg.name}\` |`,
  `| Documentation target | \`${ver}\`, the version in this checkout |`,
  '| Published release | [Latest GitHub release](https://github.com/0x000000000000000000001/pypurs/releases/latest) |',
  `| npm registry | [Current npm versions](https://www.npmjs.com/package/${pkg.name}?activeTab=versions) |`,
  '| Source version | [`package.json`](../package.json) |',
  '| Versioning | [Semantic Versioning 2.0.0](https://semver.org/) |',
  `| Version tag | \`v${ver}\` (annotated tag, SHA-256 checksums, GitHub build provenance) |`,
  '<!-- pypurs:identity:end -->',
].join('\n');

function replaceRequired(text, pattern, replacement, file, label) {
  const probe = new RegExp(pattern.source, pattern.flags.replace('g', ''));
  if (!probe.test(text)) {
    throw new Error(`sync-docs: expected pattern (${label}) did not match in ${file}`);
  }
  return text.replace(pattern, replacement);
}

const rules = [
  {
    file: 'src/Main/Options.purs',
    update: (s, file) =>
      replaceRequired(
        s,
        new RegExp(`(pypursVersion = ")${VER_RE}(")`),
        `$1${ver}$2`,
        file,
        'pypursVersion',
      ),
  },
  {
    file: 'flake.nix',
    update: (s, file) => {
      let out = replaceRequired(
        s,
        new RegExp(`(version = ")${VER_RE}(";)`),
        `$1${ver}$2`,
        file,
        'flake package version',
      );
      out = replaceRequired(
        out,
        new RegExp(`(grep -q 'pypurs )${VER_RE}(' version\\.log)`),
        `$1${ver}$2`,
        file,
        'flake version check',
      );
      return out;
    },
  },
  {
    file: 'install.sh',
    update: (s, file) => {
      let out = replaceRequired(
        s,
        new RegExp(`(PYPURS_VERSION=)${VER_RE}`, 'g'),
        `$1${ver}`,
        file,
        'PYPURS_VERSION example',
      );
      out = replaceRequired(
        out,
        new RegExp(`(\\(e\\.g\\. )${VER_RE}( or v)${VER_RE}(\\))`),
        `$1${ver}$2${ver}$3`,
        file,
        'version usage example',
      );
      return out;
    },
  },
  {
    file: 'README.md',
    update: (s, file) => {
      const steps = [
        [
          new RegExp(`(Pin a specific version \\(\`)${VER_RE}(\`)`, 'g'),
          `$1${ver}$2`,
          'pin version',
        ],
        [new RegExp(`(PYPURS_VERSION=)${VER_RE}`, 'g'), `$1${ver}`, 'PYPURS_VERSION'],
        [new RegExp(`(@keywinf/pypurs@)${VER_RE}`, 'g'), `$1${ver}`, 'npm @keywinf/pypurs@ver'],
        [
          new RegExp(`(github:0x000000000000000000001/pypurs/v)${VER_RE}`, 'g'),
          `$1${ver}`,
          'nix flake tag',
        ],
        [new RegExp(`(git checkout v)${VER_RE}`, 'g'), `$1${ver}`, 'git checkout tag'],
        [new RegExp(`(pypurs-)${VER_RE}(-<target>)`, 'g'), `$1${ver}$2`, 'release asset name'],
        [
          new RegExp(
            `(\\[release \`v)${VER_RE}(\`\\]\\(https://github\\.com/0x000000000000000000001/pypurs/releases/tag/v)${VER_RE}(\\))`,
            'g',
          ),
          `$1${ver}$2${ver}$3`,
          'release tag link',
        ],
        [
          new RegExp(`((?:Thoroughly tested|Production-ready) \\(\`v)${VER_RE}(\`\\))`),
          `$1${ver}$2`,
          'status version badge',
        ],
      ];
      let out = s;
      for (const [pattern, replacement, label] of steps) {
        out = replaceRequired(out, pattern, replacement, file, label);
      }
      return out;
    },
  },
  {
    file: 'docs/quality.md',
    update: (s, file) => {
      let out = replaceRequired(
        s,
        new RegExp(`(# Quality record \\(\`v)${VER_RE}(\`\\))`),
        `$1${ver}$2`,
        file,
        'quality heading version',
      );
      out = replaceRequired(
        out,
        new RegExp(`(for \`pypurs\` \`v)${VER_RE}(\`\\.)`),
        `$1${ver}$2`,
        file,
        'quality lead version',
      );
      return out;
    },
  },
  {
    file: 'docs/publication-scope.md',
    update: (s, file) =>
      replaceRequired(
        s,
        /<!-- pypurs:identity:start -->[\s\S]*?<!-- pypurs:identity:end -->/,
        IDENTITY_BLOCK,
        file,
        'identity block markers',
      ),
  },
  {
    file: 'docs/quickstart.md',
    update: (s, file) => {
      let out = replaceRequired(
        s,
        /<!-- pypurs:libraries-spago:start -->[\s\S]*?<!-- pypurs:libraries-spago:end -->/,
        QUICKSTART_SPAGO_BLOCK,
        file,
        'quickstart libraries-spago block markers',
      );
      out = replaceRequired(
        out,
        /<!-- pypurs:libraries-clone:start -->[\s\S]*?<!-- pypurs:libraries-clone:end -->/,
        QUICKSTART_CLONE_BLOCK,
        file,
        'quickstart libraries-clone block markers',
      );
      return out;
    },
  },
  {
    file: 'docs/migration.md',
    update: (s, file) =>
      replaceRequired(
        s,
        /<!-- pypurs:libraries-migration:start -->[\s\S]*?<!-- pypurs:libraries-migration:end -->/,
        MIGRATION_LIBRARIES_BLOCK,
        file,
        'migration libraries block markers',
      ),
  },
  {
    file: 'docs/libraries.md',
    update: (s, file) =>
      replaceRequired(
        s,
        /<!-- pypurs:libraries-catalog:start -->[\s\S]*?<!-- pypurs:libraries-catalog:end -->/,
        LIBRARIES_CATALOG_BLOCK,
        file,
        'libraries catalog block markers',
      ),
  },
];

const stale = [];
for (const { file, update } of rules) {
  const fullPath = path.join(rootDir, file);
  const before = fs.readFileSync(fullPath, 'utf8');
  const after = update(before, file);
  if (after !== before) {
    stale.push(file);
    if (!checkOnly) {
      fs.writeFileSync(fullPath, after);
    }
  }
}

if (checkOnly) {
  if (stale.length > 0) {
    console.error(`Version sync drift detected (package.json is ${ver}):`);
    for (const f of stale) console.error(`  - ${f}`);
    console.error('Run `npm run sync:docs` to synchronize.');
    process.exit(1);
  }
  console.log(`sync-docs: ${rules.length} files synchronized with pypurs ${ver}.`);
} else if (stale.length > 0) {
  console.log(`sync-docs: updated ${stale.length} file(s) to pypurs ${ver}: ${stale.join(', ')}`);
} else {
  console.log(`sync-docs: all ${rules.length} files already match pypurs ${ver}.`);
}
