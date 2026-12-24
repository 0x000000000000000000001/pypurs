# Development guide

## Prerequisites

- **Node.js** 20+ and **npm** 10+
- **Python** 3.12 and/or 3.13 (plus `ruff` and `pytest` for quality checks and library tests)
- **Rust** stable toolchain (optional, required only to rebuild `bin/pypurs-native` via `purust`)
- **shellcheck** (optional locally, required in CI via `SHELLCHECK_REQUIRED=1`)

Or run `nix develop` to enter a reproducible shell with all required tools pre-installed.

## Local workflow

```bash
npm ci                 # Install JS toolchain (purescript, spago, purs-tidy, esbuild, prettier)
npm run build          # Compile src/ and bundle bin/pypurs.js
npm run build:native   # Build autonomous bin/pypurs-native via purust + cargo --release
npm run check          # Full static, doc, chart, shell, Python, golden, and codegen suite
npm run test:smoke     # CLI, init, install.sh, idiomatic FFI, and examples smoke test
```

## Updating generated files

- Format PureScript, JS, and JSON: `npm run format`
- Format all 58 `pypurs-*` Python FFI files: `npm run format:packages`
- Regenerate `docs/compiler/source-map.md`: `npm run docs:source-map`
- Regenerate Neon DSO README SVG charts and `?v=<sha8>` refs: `npm run gen:charts`
- Synchronize versions and `bootstrap-sources.json` pins across docs: `npm run sync:docs`
- Update golden snapshots (only after intentional codegen changes): `npm run golden:update`

## Conventions

`npm run check:conventions` enforces:

- Responsibility `-- |` headers on every module in `src/`.
- Strict 9-layer import boundaries (for example `Pypurs.PyPass.*` cannot import `Pypurs.CodeGen.*` or `Pypurs.Printer.*`).
- 1-to-1 `.js` and `.rs` host FFI companion parity for every `foreign import` under `src/`.
- Module and function size limits.
- Zero wave-numbered filenames and zero em-dash (`U+2014`) characters.

Contributions (including AI-assisted contributions) are welcome; see [CONTRIBUTING.md](../CONTRIBUTING.md).
