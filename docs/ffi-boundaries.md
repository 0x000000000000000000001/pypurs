# Host FFI boundaries

`pypurs` itself is written in PureScript and compiles cleanly to two interchangeable host runtimes:

1. **JavaScript host (`bin/pypurs.js`):** bundled with `esbuild` for Node.js 20+.
2. **Native Rust host (`bin/pypurs-native`):** compiled autonomously by [`purust`](https://github.com/0x000000000000000000001/purust) and `cargo --release`.

## 1-to-1 companion parity

Every PureScript module under `src/` that declares a `foreign import` MUST provide both a `.js` and a `.rs` host companion file with identical observable semantics. This invariant is enforced automatically by `npm run check:conventions` (`ffi-parity` rule).

## Byte-for-byte output identity

The JS host and native Rust host must emit byte-for-byte identical Python modules, bundles, and runtime files across Release, `--bundle`, and `--dev` builds. This is verified in CI and locally by:

```bash
node tools/check/check-output-identity.mjs hosts \
  --js bin/pypurs.js \
  --native bin/pypurs-native \
  --project examples/hello-world --bundle
```

On the 2,711-module `b8x` corpus (1,287 reachable modules), all 1,290 emitted `.py` files match SHA-256 hashes identically between `bin/pypurs.js` and `bin/pypurs-native`.
