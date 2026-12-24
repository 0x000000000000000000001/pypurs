# ADR-0004: Budgets are safety valves

## Status

Accepted

## Context

Whole-module optimization passes must stay linear and bounded even on large
real-world codebases such as `b8x` (2,700+ modules).

## Decision

All numeric safety valves (AST node scan budgets, module/group size caps,
rewrite limits, inlining fuel, specialization limits) are centralized in
`Pypurs.Budget`. Passes must never scatter magic numeric limits across source
files.

## Consequences

- Build performance regressions are easy to audit and tune from one module.
- Every pass has an explicit, deterministic fallback path when a budget is hit.
