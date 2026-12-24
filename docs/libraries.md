# PureScript libraries (`pypurs-*`)

Pure PureScript libraries (libraries containing only `.purs` files and no `.js` FFI) work straight from the PureScript Registry with zero changes.

Libraries that include JavaScript FFI use their corresponding `pypurs-*` port under `workspace.extraPackages` in `spago.yaml`. Every core port runs strictly on the Python 3.12+ standard library (zero PyPI dependencies), including `aff` (`asyncio`), `uuid` (`uuid`), `argonaut-core` (`json`), `js-bigints` (`int`), and `node-*` (`http.server`, `os`, `pathlib`, `subprocess`).

Every port repository tracks upstream PureScript Registry `77.10.1` on its `upstream` remote and adds idiomatic Python 3.12+ `.py` companion modules alongside the original `.purs` and `.js` sources.

## Pinned core ports

<!-- pypurs:libraries-catalog:start -->
Pinned revisions for `v1.0.0` from [`bootstrap-sources.json`](https://github.com/0x000000000000000000001/pypurs/blob/v1.0.0/bootstrap-sources.json) (58 core ports):

<details>
<summary>Copy-pasteable <code>workspace.extraPackages</code> snippet (all 58 pinned core ports)</summary>

```yaml
workspace:
  packageSet:
    registry: 77.10.1
  extraPackages:
    aff:
      git: https://github.com/0x000000000000000000001/pypurs-aff.git
      ref: 88bbe67f20d39d5e03f5291d6bc75cbe4c73970b
    argonaut-core:
      git: https://github.com/0x000000000000000000001/pypurs-argonaut-core.git
      ref: b4cba87522a6fbb073edf1707dd02f12ee056435
    arraybuffer-types:
      git: https://github.com/0x000000000000000000001/pypurs-arraybuffer-types.git
      ref: ce44588f3f1e92d30cf28d4b69f91a365419b61a
    arrays:
      git: https://github.com/0x000000000000000000001/pypurs-arrays.git
      ref: a8e492c2a517a8b013db7b925a642e35034540de
    assert:
      git: https://github.com/0x000000000000000000001/pypurs-assert.git
      ref: 3dec3d3c77567cf7fef29ec2528e796128291a25
    avar:
      git: https://github.com/0x000000000000000000001/pypurs-avar.git
      ref: 12efba43ea93bdb1d5f4c54120e47413d566d711
    catenable-lists:
      git: https://github.com/0x000000000000000000001/pypurs-catenable-lists.git
      ref: 19db9951eb04f488385743606fc2acee0921b869
    console:
      git: https://github.com/0x000000000000000000001/pypurs-console.git
      ref: eda1c4eb48693f84973c876434db0c6272073194
    control:
      git: https://github.com/0x000000000000000000001/pypurs-control.git
      ref: ca8f36a095e11366f6575d97002cf85c26e24ecf
    datetime:
      git: https://github.com/0x000000000000000000001/pypurs-datetime.git
      ref: c9b2708c33693a6727c3b22cb227bdcbe98a8d1b
    debug:
      git: https://github.com/0x000000000000000000001/pypurs-debug.git
      ref: ea8c31ac3fd91e82781ba7e8875944ce2d86a885
    effect:
      git: https://github.com/0x000000000000000000001/pypurs-effect.git
      ref: 58908ee84fe13bd89ef749df6c9234296e77ba9b
    enums:
      git: https://github.com/0x000000000000000000001/pypurs-enums.git
      ref: 68718ff10fb4f0a28a2416c12070d2aa079bd67c
    exceptions:
      git: https://github.com/0x000000000000000000001/pypurs-exceptions.git
      ref: dbd86e4816ea6a29665912c3a03d1099589f117f
    foldable-traversable:
      git: https://github.com/0x000000000000000000001/pypurs-foldable-traversable.git
      ref: a6c4bc1e53ceb583cbf0da9d198c064b5f2049f9
    foreign:
      git: https://github.com/0x000000000000000000001/pypurs-foreign.git
      ref: 77d7f0ddfcd2a8ec624b4c8e6b465308190815d6
    foreign-object:
      git: https://github.com/0x000000000000000000001/pypurs-foreign-object.git
      ref: e0de8f30d85699b2bd9ee6a07649391dde3d15db
    free:
      git: https://github.com/0x000000000000000000001/pypurs-free.git
      ref: bfd1ad9a448bdcf0ff00a75ca1be504c101619ce
    functions:
      git: https://github.com/0x000000000000000000001/pypurs-functions.git
      ref: 7ca20fe9820791d7b717c22c1c606fe4910db89f
    integers:
      git: https://github.com/0x000000000000000000001/pypurs-integers.git
      ref: 25ae9437de63f85fdf05c19063af42e6d979dc06
    js-bigints:
      git: https://github.com/0x000000000000000000001/pypurs-js-bigints.git
      ref: c74ced7f6ab96861468889f061284c741ec4a93b
    js-date:
      git: https://github.com/0x000000000000000000001/pypurs-js-date.git
      ref: b8d7312497cd10d7572ebb4303911e4b9db760c6
    js-promise:
      git: https://github.com/0x000000000000000000001/pypurs-js-promise.git
      ref: 2acd9ce1d67d89f8f703f0753df28a575b0ad487
    js-promise-aff:
      git: https://github.com/0x000000000000000000001/pypurs-js-promise-aff.git
      ref: 8314fb22740f4e4dcbdbdb9e405db23ae75379ee
    js-uri:
      git: https://github.com/0x000000000000000000001/pypurs-js-uri.git
      ref: f0ace04e5006c538d3fd22d7add1af033809d3cf
    lazy:
      git: https://github.com/0x000000000000000000001/pypurs-lazy.git
      ref: 555b1ce3108c483761b5bce8ee9e1fda62cd8b88
    math:
      git: https://github.com/0x000000000000000000001/pypurs-math.git
      ref: 7831df313691755066e7779df31497812a4629f6
    node-buffer:
      git: https://github.com/0x000000000000000000001/pypurs-node-buffer.git
      ref: fb9ec27c683a0e31c0e4f3ac2c1e84f062302ccd
    node-child-process:
      git: https://github.com/0x000000000000000000001/pypurs-node-child-process.git
      ref: 346675c93976b5018d0957d6331000c4f4ff8303
    node-event-emitter:
      git: https://github.com/0x000000000000000000001/pypurs-node-event-emitter.git
      ref: 890fcd50ae8e308577939683c4419e6aaf4fd33e
    node-fs:
      git: https://github.com/0x000000000000000000001/pypurs-node-fs.git
      ref: 79b24622cadc7460f7d3da3ded6a73e77f7a5601
    node-http:
      git: https://github.com/0x000000000000000000001/pypurs-node-http.git
      ref: 37cc127123af6fdb53d0fac66408125f5e870c92
    node-net:
      git: https://github.com/0x000000000000000000001/pypurs-node-net.git
      ref: 51f4edfbadff70ca25deaa0dc0dfe7ecbdcd79a6
    node-os:
      git: https://github.com/0x000000000000000000001/pypurs-node-os.git
      ref: b5c9a801586b3e8f256fb1f704ad26c916704e5f
    node-path:
      git: https://github.com/0x000000000000000000001/pypurs-node-path.git
      ref: 0a429c96ea1bbf1fce698345c64390f714c3d33b
    node-process:
      git: https://github.com/0x000000000000000000001/pypurs-node-process.git
      ref: 7d919ae6266120fda860519d99102f89f23435ef
    node-streams:
      git: https://github.com/0x000000000000000000001/pypurs-node-streams.git
      ref: 84093ba5c6f8172bbcfde4b59498a52b30b7b2b2
    now:
      git: https://github.com/0x000000000000000000001/pypurs-now.git
      ref: 89f604e9bf50894093e78518710972d9584279b3
    nullable:
      git: https://github.com/0x000000000000000000001/pypurs-nullable.git
      ref: 1e6768e76daca34cc035304f5a557c7f77b71179
    numbers:
      git: https://github.com/0x000000000000000000001/pypurs-numbers.git
      ref: 14f90cb7020c49cc2600abb8bd715a5ce45d81e8
    ordered-collections:
      git: https://github.com/0x000000000000000000001/pypurs-ordered-collections.git
      ref: 46cc37eec3d09bde4513c4836fbfb6c20e0003f2
    partial:
      git: https://github.com/0x000000000000000000001/pypurs-partial.git
      ref: 08a5c0bf8338d391daaf90db2373127746274b7f
    prelude:
      git: https://github.com/0x000000000000000000001/pypurs-prelude.git
      ref: 2cc4cecf4543a8f8677022a9a2b98b658c6c41a1
    quickcheck:
      git: https://github.com/0x000000000000000000001/pypurs-quickcheck.git
      ref: 18f1d0fb20b9bd5b9746ba4ac41c7e0cd4e53078
    random:
      git: https://github.com/0x000000000000000000001/pypurs-random.git
      ref: ede668e287d508691812f65970af5202c8ab3b65
    record:
      git: https://github.com/0x000000000000000000001/pypurs-record.git
      ref: 7c6f670fe078da822a600a1668161d53fbb3dd68
    refs:
      git: https://github.com/0x000000000000000000001/pypurs-refs.git
      ref: 8097b6a6f18003f01e65260a4e73729ae9851b2d
    run:
      git: https://github.com/0x000000000000000000001/pypurs-run.git
      ref: fbc88715f478c827b4abeb238c4f112990fc9157
    simple-json:
      git: https://github.com/0x000000000000000000001/pypurs-simple-json.git
      ref: 9e9aa3dd698cde73b1074a95431dbdb05c5ba230
    spec:
      git: https://github.com/0x000000000000000000001/pypurs-spec.git
      ref: b46f73659c32b584ee6e4611eadf395be37136ca
    st:
      git: https://github.com/0x000000000000000000001/pypurs-st.git
      ref: dfe124dff4601e787b378bf2a0a768b3e278dac4
    strings:
      git: https://github.com/0x000000000000000000001/pypurs-strings.git
      ref: f1e8532c3f92f9a0e83d00fd1d49769fa8e06cde
    strings-extra:
      git: https://github.com/0x000000000000000000001/pypurs-strings-extra.git
      ref: 9d524d8c12defdd2d11d03685f245a129069e7d6
    unfoldable:
      git: https://github.com/0x000000000000000000001/pypurs-unfoldable.git
      ref: 5cf7e7ed6e1d9a48f73363a8bd41f80e253f581f
    unsafe-coerce:
      git: https://github.com/0x000000000000000000001/pypurs-unsafe-coerce.git
      ref: 7e6b8b9559ea1818c066df41a96127b6e4b6fd05
    uuid:
      git: https://github.com/0x000000000000000000001/pypurs-uuid.git
      ref: d52676dd2519f4587c1eacaf6f4a63af10006bf1
    variant:
      git: https://github.com/0x000000000000000000001/pypurs-variant.git
      ref: 1a2e92e5a588c04cc82563b2733c92fa8d56933c
    yoga-json:
      git: https://github.com/0x000000000000000000001/pypurs-yoga-json.git
      ref: 437c4792552946c57f8d50457352d189a796e7ea
```

</details>

| Package | Repository | Pinned commit |
| --- | --- | --- |
| `aff` | [pypurs-aff](https://github.com/0x000000000000000000001/pypurs-aff) | `88bbe67f20d3` |
| `argonaut-core` | [pypurs-argonaut-core](https://github.com/0x000000000000000000001/pypurs-argonaut-core) | `b4cba87522a6` |
| `arraybuffer-types` | [pypurs-arraybuffer-types](https://github.com/0x000000000000000000001/pypurs-arraybuffer-types) | `ce44588f3f1e` |
| `arrays` | [pypurs-arrays](https://github.com/0x000000000000000000001/pypurs-arrays) | `a8e492c2a517` |
| `assert` | [pypurs-assert](https://github.com/0x000000000000000000001/pypurs-assert) | `3dec3d3c7756` |
| `avar` | [pypurs-avar](https://github.com/0x000000000000000000001/pypurs-avar) | `12efba43ea93` |
| `catenable-lists` | [pypurs-catenable-lists](https://github.com/0x000000000000000000001/pypurs-catenable-lists) | `19db9951eb04` |
| `console` | [pypurs-console](https://github.com/0x000000000000000000001/pypurs-console) | `eda1c4eb4869` |
| `control` | [pypurs-control](https://github.com/0x000000000000000000001/pypurs-control) | `ca8f36a095e1` |
| `datetime` | [pypurs-datetime](https://github.com/0x000000000000000000001/pypurs-datetime) | `c9b2708c3369` |
| `debug` | [pypurs-debug](https://github.com/0x000000000000000000001/pypurs-debug) | `ea8c31ac3fd9` |
| `effect` | [pypurs-effect](https://github.com/0x000000000000000000001/pypurs-effect) | `58908ee84fe1` |
| `enums` | [pypurs-enums](https://github.com/0x000000000000000000001/pypurs-enums) | `68718ff10fb4` |
| `exceptions` | [pypurs-exceptions](https://github.com/0x000000000000000000001/pypurs-exceptions) | `dbd86e4816ea` |
| `foldable-traversable` | [pypurs-foldable-traversable](https://github.com/0x000000000000000000001/pypurs-foldable-traversable) | `a6c4bc1e53ce` |
| `foreign` | [pypurs-foreign](https://github.com/0x000000000000000000001/pypurs-foreign) | `77d7f0ddfcd2` |
| `foreign-object` | [pypurs-foreign-object](https://github.com/0x000000000000000000001/pypurs-foreign-object) | `e0de8f30d856` |
| `free` | [pypurs-free](https://github.com/0x000000000000000000001/pypurs-free) | `bfd1ad9a448b` |
| `functions` | [pypurs-functions](https://github.com/0x000000000000000000001/pypurs-functions) | `7ca20fe98207` |
| `integers` | [pypurs-integers](https://github.com/0x000000000000000000001/pypurs-integers) | `25ae9437de63` |
| `js-bigints` | [pypurs-js-bigints](https://github.com/0x000000000000000000001/pypurs-js-bigints) | `c74ced7f6ab9` |
| `js-date` | [pypurs-js-date](https://github.com/0x000000000000000000001/pypurs-js-date) | `b8d7312497cd` |
| `js-promise` | [pypurs-js-promise](https://github.com/0x000000000000000000001/pypurs-js-promise) | `2acd9ce1d67d` |
| `js-promise-aff` | [pypurs-js-promise-aff](https://github.com/0x000000000000000000001/pypurs-js-promise-aff) | `8314fb22740f` |
| `js-uri` | [pypurs-js-uri](https://github.com/0x000000000000000000001/pypurs-js-uri) | `f0ace04e5006` |
| `lazy` | [pypurs-lazy](https://github.com/0x000000000000000000001/pypurs-lazy) | `555b1ce3108c` |
| `math` | [pypurs-math](https://github.com/0x000000000000000000001/pypurs-math) | `7831df313691` |
| `node-buffer` | [pypurs-node-buffer](https://github.com/0x000000000000000000001/pypurs-node-buffer) | `fb9ec27c683a` |
| `node-child-process` | [pypurs-node-child-process](https://github.com/0x000000000000000000001/pypurs-node-child-process) | `346675c93976` |
| `node-event-emitter` | [pypurs-node-event-emitter](https://github.com/0x000000000000000000001/pypurs-node-event-emitter) | `890fcd50ae8e` |
| `node-fs` | [pypurs-node-fs](https://github.com/0x000000000000000000001/pypurs-node-fs) | `79b24622cadc` |
| `node-http` | [pypurs-node-http](https://github.com/0x000000000000000000001/pypurs-node-http) | `37cc127123af` |
| `node-net` | [pypurs-node-net](https://github.com/0x000000000000000000001/pypurs-node-net) | `51f4edfbadff` |
| `node-os` | [pypurs-node-os](https://github.com/0x000000000000000000001/pypurs-node-os) | `b5c9a801586b` |
| `node-path` | [pypurs-node-path](https://github.com/0x000000000000000000001/pypurs-node-path) | `0a429c96ea1b` |
| `node-process` | [pypurs-node-process](https://github.com/0x000000000000000000001/pypurs-node-process) | `7d919ae62661` |
| `node-streams` | [pypurs-node-streams](https://github.com/0x000000000000000000001/pypurs-node-streams) | `84093ba5c6f8` |
| `now` | [pypurs-now](https://github.com/0x000000000000000000001/pypurs-now) | `89f604e9bf50` |
| `nullable` | [pypurs-nullable](https://github.com/0x000000000000000000001/pypurs-nullable) | `1e6768e76dac` |
| `numbers` | [pypurs-numbers](https://github.com/0x000000000000000000001/pypurs-numbers) | `14f90cb7020c` |
| `ordered-collections` | [pypurs-ordered-collections](https://github.com/0x000000000000000000001/pypurs-ordered-collections) | `46cc37eec3d0` |
| `partial` | [pypurs-partial](https://github.com/0x000000000000000000001/pypurs-partial) | `08a5c0bf8338` |
| `prelude` | [pypurs-prelude](https://github.com/0x000000000000000000001/pypurs-prelude) | `2cc4cecf4543` |
| `quickcheck` | [pypurs-quickcheck](https://github.com/0x000000000000000000001/pypurs-quickcheck) | `18f1d0fb20b9` |
| `random` | [pypurs-random](https://github.com/0x000000000000000000001/pypurs-random) | `ede668e287d5` |
| `record` | [pypurs-record](https://github.com/0x000000000000000000001/pypurs-record) | `7c6f670fe078` |
| `refs` | [pypurs-refs](https://github.com/0x000000000000000000001/pypurs-refs) | `8097b6a6f180` |
| `run` | [pypurs-run](https://github.com/0x000000000000000000001/pypurs-run) | `fbc88715f478` |
| `simple-json` | [pypurs-simple-json](https://github.com/0x000000000000000000001/pypurs-simple-json) | `9e9aa3dd698c` |
| `spec` | [pypurs-spec](https://github.com/0x000000000000000000001/pypurs-spec) | `b46f73659c32` |
| `st` | [pypurs-st](https://github.com/0x000000000000000000001/pypurs-st) | `dfe124dff460` |
| `strings` | [pypurs-strings](https://github.com/0x000000000000000000001/pypurs-strings) | `f1e8532c3f92` |
| `strings-extra` | [pypurs-strings-extra](https://github.com/0x000000000000000000001/pypurs-strings-extra) | `9d524d8c12de` |
| `unfoldable` | [pypurs-unfoldable](https://github.com/0x000000000000000000001/pypurs-unfoldable) | `5cf7e7ed6e1d` |
| `unsafe-coerce` | [pypurs-unsafe-coerce](https://github.com/0x000000000000000000001/pypurs-unsafe-coerce) | `7e6b8b9559ea` |
| `uuid` | [pypurs-uuid](https://github.com/0x000000000000000000001/pypurs-uuid) | `d52676dd2519` |
| `variant` | [pypurs-variant](https://github.com/0x000000000000000000001/pypurs-variant) | `1a2e92e5a588` |
| `yoga-json` | [pypurs-yoga-json](https://github.com/0x000000000000000000001/pypurs-yoga-json) | `437c47925529` |
<!-- pypurs:libraries-catalog:end -->

## Verification

All 58 `pypurs-*` ports are validated on Python 3.12 and Python 3.13 in both modular (`output/Test.Main/main.py`) and single-file bundle (`output/Test.Main/main.bundle.py`) modes, plus direct `pytest` suites where present. See [Testing](testing.md) and [Quality record](quality.md).
