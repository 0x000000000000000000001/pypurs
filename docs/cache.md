# Modular binary cache v3

`pypurs` caches compiled module artifacts under `output/.pypurs-cache/` using a compact binary wire format (`pypurs-cache-v3`) paired with an interface `StubCache` for early cutoff.

## What is cached

Each module entry stores:

- Content-addressed dependency hashes (source `.purs`, companion `.py`, compiler toolchain fingerprint, build profile Release vs `--dev`, and upstream interface digests).
- Serialized PBO semantics and constructor metadata (`StubCache`) so downstream modules can type- and tag-check without re-optimizing unchanged upstream dependencies.
- Generated Python module payload and helper requirements.

## Early cutoff

When an edited module changes only its internal implementation (for example, changing a string literal or function body without altering its exported interface/inlining stubs), downstream modules see an unchanged upstream stub digest and are served directly from cache.

On the 2,711-module `b8x` workspace (`Test.Main`, 1,287 reachable modules):

| Scenario | Release (`pypurs`) | Dev (`pypurs --dev`) |
| --- | ---: | ---: |
| Cold build | 6.99 s | 4.48 s |
| Warm no-op rebuild | ~0.09 s (1,287 hits, 0 misses) | ~0.09 s (1,287 hits, 0 misses) |
| 1-file edit (`Test.Main` literal) | 0.16 s | 0.14 s |
| 1-file edit (`Test.Main` structural) | 0.16 s | 0.13 s |
| 1-file edit (`Util.Json.String` shared utility) | 3.48 s | 0.14 s |

See [ADR-0005](decisions/ADR-0005-cache-key-and-early-cutoff.md) for the cache key invariants.
