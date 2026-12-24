# ADR-0005: Cache key and early cutoff

## Status

Accepted

## Context

Incremental rebuilds on large PureScript workspaces must avoid recompiling
downstream modules whose observed upstream interface and implementation hashes
have not changed.

## Decision

`pypurs` uses an observation-driven binary module cache (v2) stored under
`<output>/.pypurs-cache/` paired with `mu` stub caching under
`<output>/.mu-cache/pypurs-stubs-v1.bin`:

- Cache keys include compiler version, mode (`dev`/`release`), emission mode,
  directives hash, verified contracts, module CoreFn digest, FFI SHA-256, and
  hashes of observed upstream bindings, constructors, and arities.
- Early cutoff publishes freshly computed upstream implementation/arity hashes
  as soon as optimization completes so downstream cached modules skip codegen.
- Output files are written conditionally (`FileEmission`) only when bytes
  change, preserving timestamps and avoiding unnecessary Python `.pyc` churn.

## Consequences

- Cold, partial, restored, and `--no-cache` builds produce identical Python
  outputs.
- Single-file edits rebuild in sub-second time in both `--dev` and release.
