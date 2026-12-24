# ADR-0001: Optimization passes are pure

## Status

Accepted

## Context

`pypurs` runs on two hosts (Node.js `bin/pypurs.js` and Rust native
`bin/pypurs-native` built with `purust`) and schedules module optimization and
translation in parallel across worker threads.

## Decision

Every pass in `Pypurs.TastPass.*` and `Pypurs.PyPass.*` is a pure function with
no I/O, no global mutable state, and deterministic traversal order.

## Consequences

- Parallel compilation cannot race on pass state.
- `bin/pypurs.js` and `bin/pypurs-native` remain byte-for-byte identical.
- Every pass can be unit-tested in isolation across multiple types.
