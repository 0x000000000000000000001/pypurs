# Build profiling (`--profile-build`)

Pass `--profile-build` to emit a single-line JSON profiling record on stderr (`[pypurs] build-profile: {...}`):

```bash
pypurs --main Main --profile-build
```

## Schema

```json
{
  "status": "completed",
  "phases": {
    "mu": { "ms": 213, "ok": 1, "failed": 0, "cancelled": 0 },
    "optimize_emit": { "ms": 942, "ok": 305, "failed": 0, "cancelled": 0 }
  },
  "modules": [
    {
      "name": "Test.Main",
      "phases": {
        "pbo": { "ms": 4.2 },
        "codegen": { "ms": 2.1 },
        "print": { "ms": 0.8 }
      }
    }
  ]
}
```

`tools/test/ci-benchmark-guard.mjs` parses `--profile-build` in CI to enforce zero failed/cancelled spans, zero rewrite-limit warnings, and single-module compile-time ceilings.
