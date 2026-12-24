# Publication scope

<!-- pypurs:identity:start -->
| Item | Source of truth |
| --- | --- |
| Package | `@keywinf/pypurs` |
| Documentation target | `1.0.0`, the version in this checkout |
| Published release | [Latest GitHub release](https://github.com/0x000000000000000000001/pypurs/releases/latest) |
| npm registry | [Current npm versions](https://www.npmjs.com/package/@keywinf/pypurs?activeTab=versions) |
| Source version | [`package.json`](../package.json) |
| Versioning | [Semantic Versioning 2.0.0](https://semver.org/) |
| Version tag | `v1.0.0` (annotated tag, SHA-256 checksums, GitHub build provenance) |
<!-- pypurs:identity:end -->

## Supported platforms

| Target | Distribution | Status |
| --- | --- | --- |
| `linux-amd64` | Standalone native binary (`install.sh` / GitHub Releases) + Nix + npm JS host | Tier 1 |
| `linux-arm64` | Standalone native binary (`install.sh` / GitHub Releases) + Nix + npm JS host | Tier 1 |
| `darwin-arm64` | Standalone native binary (`install.sh` / GitHub Releases) + Nix + npm JS host | Tier 1 |

## Supported Python runtimes

- **CPython 3.12** and **CPython 3.13** (Tier 1, validated across all passing fixtures, library ports, codegen tests, and examples).
- Zero PyPI dependencies required for pure PureScript applications and all 58 core `pypurs-*` library ports.
