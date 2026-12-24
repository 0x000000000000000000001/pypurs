# Contributing to `pypurs`

Welcome! Contributions (including AI-assisted contributions) are very welcome.

`pypurs` compiles PureScript to typed Python 3.12+ using embedded [mu](https://github.com/0x000000000000000000001/mu) and our TAST fork of `purescript-backend-optimizer` (PBO), distributed as both an autonomous native binary (`bin/pypurs-native`, compiled to Rust via `purust`) and a byte-identical Node.js host (`bin/pypurs.js`).

## Local setup

```bash
npm ci                       # Install dev dependencies and build bin/pypurs.js
npm run check:toolchain      # Verify local PBO and mu checkouts and pinned revisions
npm run check                # Format, conventions, docs, shell, build, golden, codegen
```

To build the autonomous native binary via `purust`:

```bash
npm run build:native
```

## Guidelines

- Keep all optimization passes general, semantics-preserving, and pure (no benchmark-specific pattern matches).
- Test optimizations across multiple types (`Int`, `Number`, `String`, `Boolean`, `Record`, ADT, `newtype`) and edge cases (32-bit `Int` overflow, IEEE-754 `NaN`/`-0.0`/`±Inf`, UTF-16 vs Unicode code points, Python `bool` subclassing `int`).
- Keep `bin/pypurs.js` and `bin/pypurs-native` byte-for-byte identical (`tools/check/check-output-identity.mjs hosts`).
- Every module under `src/` with `foreign import` must provide matching `.js` and `.rs` host FFI companions.
- Use Conventional Commits for PR titles and commits (`feat(codegen): ...`), checked by `npm run check:commit`.
- Never use em-dashes in prose, comments, or documentation.
- Ensure `npm run check` passes cleanly (`0` convention violations, `0` doc errors/warnings, green goldens and codegen tests).
