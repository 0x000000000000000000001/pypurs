# Release process

`pypurs` uses a two-stage automated release pipeline (`.github/workflows/release.yml` and `.github/workflows/publish.yml`) with cryptographic build provenance.

## 1. Prepare a release version

1. Update `"version"` in `package.json` and document release highlights in `CHANGELOG.md`.
2. Run `npm run sync:docs` to synchronize the version across `src/Main/Options.purs`, `flake.nix`, `install.sh`, `README.md`, and `docs/`.
3. Rebuild `bin/pypurs.js` and `bin/pypurs-native`, then verify `npm run check`, `npm run test:smoke`, `run-passing.mjs`, `run-library-tests.mjs --all`, and `test:bench-guard` are 100% green.
4. Commit and merge into `main`.

## 2. Build Tier-1 assets and Draft Release (`release.yml`)

Create and push an annotated SemVer tag (`git tag -a vX.Y.Z -m "Release vX.Y.Z"`):

- Builds standalone native binaries for all three Tier-1 targets: `linux-amd64`, `linux-arm64`, and `darwin-arm64`.
- Generates `-SHA256SUMS` for every binary and packs the npm tarball with `-npm-SHA256SUMS`.
- Smoke-tests every binary (`release-smoke.mjs`, `examples/task-list-api/test.mjs`), runs `self-compile-corpus.mjs` (`linux-amd64`), and verifies JS == Native byte-for-byte identity (`linux-amd64`, `darwin-arm64`).
- Attests every binary, checksum file, and tarball with Sigstore build provenance (`actions/attest-build-provenance@v2`).
- Uploads all assets to a **Draft GitHub Release**.

## 3. Verify and publish (`publish.yml`)

After reviewing the Draft Release, dispatch `.github/workflows/publish.yml` against the annotated tag `vX.Y.Z`:

- Verifies every Sigstore attestation (`gh attestation verify --deny-self-hosted-runners`) and SHA-256 checksum.
- Publishes the reviewed npm tarball via **OIDC Trusted Publishing** (`npm publish --provenance --access public`), fetches it back from npm, compares bytes identically against the reviewed candidate, and smoke-tests `bin/pypurs.js --version`.
- Promotes the Draft GitHub Release to public (`--draft=false`).
