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
      ref: 9418d2faa76adb58d1ec768a0a2289a0b73a948e
    argonaut-core:
      git: https://github.com/0x000000000000000000001/pypurs-argonaut-core.git
      ref: 43989a015b04eff1bd389bcc7d3c45f53353c1e4
    arraybuffer-types:
      git: https://github.com/0x000000000000000000001/pypurs-arraybuffer-types.git
      ref: 9cb36f46e4bfa643a8655cecd7185a20af20aa87
    arrays:
      git: https://github.com/0x000000000000000000001/pypurs-arrays.git
      ref: 8a93bc6dbe7d83793b2af220972e962239910eaa
    assert:
      git: https://github.com/0x000000000000000000001/pypurs-assert.git
      ref: 0f636aa6c6e81bc6329db53cf3cc7c67fea973d5
    avar:
      git: https://github.com/0x000000000000000000001/pypurs-avar.git
      ref: 5385ecfe3e14f8ff9ec27b368fe7ceb96595cfc8
    catenable-lists:
      git: https://github.com/0x000000000000000000001/pypurs-catenable-lists.git
      ref: d36783ce0a48f57310e4b12d176f7028187688d2
    console:
      git: https://github.com/0x000000000000000000001/pypurs-console.git
      ref: 334f1404abf936c43009ab65ac563662fd44ac5c
    control:
      git: https://github.com/0x000000000000000000001/pypurs-control.git
      ref: 81fe4126f3262acb1d9c1e26913f997b3c7936b0
    datetime:
      git: https://github.com/0x000000000000000000001/pypurs-datetime.git
      ref: d9961cb1e1dee51fc9834b25d59fdd9714462711
    debug:
      git: https://github.com/0x000000000000000000001/pypurs-debug.git
      ref: d1c5c02c816c6fbb6a856d111401f1ab92a3cf73
    effect:
      git: https://github.com/0x000000000000000000001/pypurs-effect.git
      ref: 179e4a6975e87c1039025c48a9d8b2fdf6d71d28
    enums:
      git: https://github.com/0x000000000000000000001/pypurs-enums.git
      ref: aaf74ec063bc5ca9ef039b192666dee1fd390a7e
    exceptions:
      git: https://github.com/0x000000000000000000001/pypurs-exceptions.git
      ref: e266808761dc3cc702474a91687b0026c7985914
    foldable-traversable:
      git: https://github.com/0x000000000000000000001/pypurs-foldable-traversable.git
      ref: 96c92b028b1bf4cce8f9d1d7feb387b3c2b554f3
    foreign:
      git: https://github.com/0x000000000000000000001/pypurs-foreign.git
      ref: 385dc0659d02dd59009c55c7ba6148288a8bcdfd
    foreign-object:
      git: https://github.com/0x000000000000000000001/pypurs-foreign-object.git
      ref: 1aac76e772b5ee5116b086245ba0f9f7b648196c
    free:
      git: https://github.com/0x000000000000000000001/pypurs-free.git
      ref: e84f9b9a94bd1bce4ba78152ee9f30180db363f9
    functions:
      git: https://github.com/0x000000000000000000001/pypurs-functions.git
      ref: b571d0e558d36b9c4abf4dd7a827767e9cab3d98
    integers:
      git: https://github.com/0x000000000000000000001/pypurs-integers.git
      ref: b80202f1ee40f5da2e12876f5c19b4d5841ec22c
    js-bigints:
      git: https://github.com/0x000000000000000000001/pypurs-js-bigints.git
      ref: 8f00b5ad627274128919595ebcbff07204e6fd16
    js-date:
      git: https://github.com/0x000000000000000000001/pypurs-js-date.git
      ref: ee9cc25363fd5636b4aa5182b16558ae4e7797df
    js-promise:
      git: https://github.com/0x000000000000000000001/pypurs-js-promise.git
      ref: 7a65d01118767a76128e6dd81f6f78321011ee79
    js-promise-aff:
      git: https://github.com/0x000000000000000000001/pypurs-js-promise-aff.git
      ref: 8173177d2d6d5868206120b0f1d4bede8475bb93
    js-uri:
      git: https://github.com/0x000000000000000000001/pypurs-js-uri.git
      ref: 45c07c3043960c9052ce50d7aade87890fa18b2e
    lazy:
      git: https://github.com/0x000000000000000000001/pypurs-lazy.git
      ref: 03e8684c44eac148ea2152b04ad75e1799bafd6c
    math:
      git: https://github.com/0x000000000000000000001/pypurs-math.git
      ref: 44859ee51dc392b2e8f15394991288522fc79136
    node-buffer:
      git: https://github.com/0x000000000000000000001/pypurs-node-buffer.git
      ref: c8b90e0fd8fbda675e44dedc3088b70abff9231c
    node-child-process:
      git: https://github.com/0x000000000000000000001/pypurs-node-child-process.git
      ref: 745b95eb0f7aafc5bc87101ba744ba984c344ba4
    node-event-emitter:
      git: https://github.com/0x000000000000000000001/pypurs-node-event-emitter.git
      ref: 972251cd0d9e32e5995d1aaf184ca4f03d606ad4
    node-fs:
      git: https://github.com/0x000000000000000000001/pypurs-node-fs.git
      ref: 83f0281208a9bb73da967bb5022a7be044940d68
    node-http:
      git: https://github.com/0x000000000000000000001/pypurs-node-http.git
      ref: 6749408a6e6f344415d8395a4200da144fbc613a
    node-net:
      git: https://github.com/0x000000000000000000001/pypurs-node-net.git
      ref: afd18a1583c573a014368d96f88ce74b2756aa60
    node-os:
      git: https://github.com/0x000000000000000000001/pypurs-node-os.git
      ref: b9ccad9d09aeaf14a9a1dae1dbc88d73ef4d161a
    node-path:
      git: https://github.com/0x000000000000000000001/pypurs-node-path.git
      ref: d2814fb36996d8f835d6390b6cd7e52717c60a3f
    node-process:
      git: https://github.com/0x000000000000000000001/pypurs-node-process.git
      ref: 022899d035331b536756a481e4fd74ce658de9ad
    node-streams:
      git: https://github.com/0x000000000000000000001/pypurs-node-streams.git
      ref: 660eedac484c92eca3a216dccc1225e0912b1f24
    now:
      git: https://github.com/0x000000000000000000001/pypurs-now.git
      ref: cabefcca0f42ee17715ad253160dfef7535e4c80
    nullable:
      git: https://github.com/0x000000000000000000001/pypurs-nullable.git
      ref: 5e08426d1ce10ddec74420014159d8ae3f71c9ac
    numbers:
      git: https://github.com/0x000000000000000000001/pypurs-numbers.git
      ref: 4b2e8ef9fc19bca977aefec3625055d40fa6aa33
    ordered-collections:
      git: https://github.com/0x000000000000000000001/pypurs-ordered-collections.git
      ref: e7c52288f2aa7119f0da6407a4f52098a451dff5
    partial:
      git: https://github.com/0x000000000000000000001/pypurs-partial.git
      ref: 30bb692b1dce9e3a7fffbd5e7f7f37618364daf2
    prelude:
      git: https://github.com/0x000000000000000000001/pypurs-prelude.git
      ref: f8b2d986df6859464c30812c602901d6f730cbd3
    quickcheck:
      git: https://github.com/0x000000000000000000001/pypurs-quickcheck.git
      ref: e1823fc1a93b432d4b5fe61447ab8085bcd13288
    random:
      git: https://github.com/0x000000000000000000001/pypurs-random.git
      ref: e792fc8c0761fe4784f0300a76c6460d6af8fa3e
    record:
      git: https://github.com/0x000000000000000000001/pypurs-record.git
      ref: 17abd78c8be25b9ac55ed5930c093153d1e2a08d
    refs:
      git: https://github.com/0x000000000000000000001/pypurs-refs.git
      ref: 8a2220cd429507741b36f63bc6cbc1b8031699f1
    run:
      git: https://github.com/0x000000000000000000001/pypurs-run.git
      ref: 4920d2ad09fe255b0ec60537d4ad32e46c2ea376
    simple-json:
      git: https://github.com/0x000000000000000000001/pypurs-simple-json.git
      ref: 625c02aa81c8e14a9576a1ee3ae40a6f9f0204ce
    spec:
      git: https://github.com/0x000000000000000000001/pypurs-spec.git
      ref: 70e78dac6266b913e9efda803c9c89f9fda08503
    st:
      git: https://github.com/0x000000000000000000001/pypurs-st.git
      ref: 22dce70b0d30ee68d37795c6e029883ccab6fde2
    strings:
      git: https://github.com/0x000000000000000000001/pypurs-strings.git
      ref: 315770966000b42b232cf0622491e5f1e13fcfab
    strings-extra:
      git: https://github.com/0x000000000000000000001/pypurs-strings-extra.git
      ref: ee5db6908e9577f8a6bb9ecb5f4d55ea3f3613ff
    unfoldable:
      git: https://github.com/0x000000000000000000001/pypurs-unfoldable.git
      ref: 6aa3ed5c04059dde508cbd3e44e07add4335a872
    unsafe-coerce:
      git: https://github.com/0x000000000000000000001/pypurs-unsafe-coerce.git
      ref: ebc2c0aad0919633cbb7faf70b4ab4f5163ecf70
    uuid:
      git: https://github.com/0x000000000000000000001/pypurs-uuid.git
      ref: cc410763cf2538f7e788b77e320a260872ae2f0d
    variant:
      git: https://github.com/0x000000000000000000001/pypurs-variant.git
      ref: 6326121323ba770f690163440fba9279efd0e28b
    yoga-json:
      git: https://github.com/0x000000000000000000001/pypurs-yoga-json.git
      ref: cc314c3265c11c5b503029888e24ca5c18ff3024
```

</details>

| Package | Repository | Pinned commit |
| --- | --- | --- |
| `aff` | [pypurs-aff](https://github.com/0x000000000000000000001/pypurs-aff) | `9418d2faa76a` |
| `argonaut-core` | [pypurs-argonaut-core](https://github.com/0x000000000000000000001/pypurs-argonaut-core) | `43989a015b04` |
| `arraybuffer-types` | [pypurs-arraybuffer-types](https://github.com/0x000000000000000000001/pypurs-arraybuffer-types) | `9cb36f46e4bf` |
| `arrays` | [pypurs-arrays](https://github.com/0x000000000000000000001/pypurs-arrays) | `8a93bc6dbe7d` |
| `assert` | [pypurs-assert](https://github.com/0x000000000000000000001/pypurs-assert) | `0f636aa6c6e8` |
| `avar` | [pypurs-avar](https://github.com/0x000000000000000000001/pypurs-avar) | `5385ecfe3e14` |
| `catenable-lists` | [pypurs-catenable-lists](https://github.com/0x000000000000000000001/pypurs-catenable-lists) | `d36783ce0a48` |
| `console` | [pypurs-console](https://github.com/0x000000000000000000001/pypurs-console) | `334f1404abf9` |
| `control` | [pypurs-control](https://github.com/0x000000000000000000001/pypurs-control) | `81fe4126f326` |
| `datetime` | [pypurs-datetime](https://github.com/0x000000000000000000001/pypurs-datetime) | `d9961cb1e1de` |
| `debug` | [pypurs-debug](https://github.com/0x000000000000000000001/pypurs-debug) | `d1c5c02c816c` |
| `effect` | [pypurs-effect](https://github.com/0x000000000000000000001/pypurs-effect) | `179e4a6975e8` |
| `enums` | [pypurs-enums](https://github.com/0x000000000000000000001/pypurs-enums) | `aaf74ec063bc` |
| `exceptions` | [pypurs-exceptions](https://github.com/0x000000000000000000001/pypurs-exceptions) | `e266808761dc` |
| `foldable-traversable` | [pypurs-foldable-traversable](https://github.com/0x000000000000000000001/pypurs-foldable-traversable) | `96c92b028b1b` |
| `foreign` | [pypurs-foreign](https://github.com/0x000000000000000000001/pypurs-foreign) | `385dc0659d02` |
| `foreign-object` | [pypurs-foreign-object](https://github.com/0x000000000000000000001/pypurs-foreign-object) | `1aac76e772b5` |
| `free` | [pypurs-free](https://github.com/0x000000000000000000001/pypurs-free) | `e84f9b9a94bd` |
| `functions` | [pypurs-functions](https://github.com/0x000000000000000000001/pypurs-functions) | `b571d0e558d3` |
| `integers` | [pypurs-integers](https://github.com/0x000000000000000000001/pypurs-integers) | `b80202f1ee40` |
| `js-bigints` | [pypurs-js-bigints](https://github.com/0x000000000000000000001/pypurs-js-bigints) | `8f00b5ad6272` |
| `js-date` | [pypurs-js-date](https://github.com/0x000000000000000000001/pypurs-js-date) | `ee9cc25363fd` |
| `js-promise` | [pypurs-js-promise](https://github.com/0x000000000000000000001/pypurs-js-promise) | `7a65d0111876` |
| `js-promise-aff` | [pypurs-js-promise-aff](https://github.com/0x000000000000000000001/pypurs-js-promise-aff) | `8173177d2d6d` |
| `js-uri` | [pypurs-js-uri](https://github.com/0x000000000000000000001/pypurs-js-uri) | `45c07c304396` |
| `lazy` | [pypurs-lazy](https://github.com/0x000000000000000000001/pypurs-lazy) | `03e8684c44ea` |
| `math` | [pypurs-math](https://github.com/0x000000000000000000001/pypurs-math) | `44859ee51dc3` |
| `node-buffer` | [pypurs-node-buffer](https://github.com/0x000000000000000000001/pypurs-node-buffer) | `c8b90e0fd8fb` |
| `node-child-process` | [pypurs-node-child-process](https://github.com/0x000000000000000000001/pypurs-node-child-process) | `745b95eb0f7a` |
| `node-event-emitter` | [pypurs-node-event-emitter](https://github.com/0x000000000000000000001/pypurs-node-event-emitter) | `972251cd0d9e` |
| `node-fs` | [pypurs-node-fs](https://github.com/0x000000000000000000001/pypurs-node-fs) | `83f0281208a9` |
| `node-http` | [pypurs-node-http](https://github.com/0x000000000000000000001/pypurs-node-http) | `6749408a6e6f` |
| `node-net` | [pypurs-node-net](https://github.com/0x000000000000000000001/pypurs-node-net) | `afd18a1583c5` |
| `node-os` | [pypurs-node-os](https://github.com/0x000000000000000000001/pypurs-node-os) | `b9ccad9d09ae` |
| `node-path` | [pypurs-node-path](https://github.com/0x000000000000000000001/pypurs-node-path) | `d2814fb36996` |
| `node-process` | [pypurs-node-process](https://github.com/0x000000000000000000001/pypurs-node-process) | `022899d03533` |
| `node-streams` | [pypurs-node-streams](https://github.com/0x000000000000000000001/pypurs-node-streams) | `660eedac484c` |
| `now` | [pypurs-now](https://github.com/0x000000000000000000001/pypurs-now) | `cabefcca0f42` |
| `nullable` | [pypurs-nullable](https://github.com/0x000000000000000000001/pypurs-nullable) | `5e08426d1ce1` |
| `numbers` | [pypurs-numbers](https://github.com/0x000000000000000000001/pypurs-numbers) | `4b2e8ef9fc19` |
| `ordered-collections` | [pypurs-ordered-collections](https://github.com/0x000000000000000000001/pypurs-ordered-collections) | `e7c52288f2aa` |
| `partial` | [pypurs-partial](https://github.com/0x000000000000000000001/pypurs-partial) | `30bb692b1dce` |
| `prelude` | [pypurs-prelude](https://github.com/0x000000000000000000001/pypurs-prelude) | `f8b2d986df68` |
| `quickcheck` | [pypurs-quickcheck](https://github.com/0x000000000000000000001/pypurs-quickcheck) | `e1823fc1a93b` |
| `random` | [pypurs-random](https://github.com/0x000000000000000000001/pypurs-random) | `e792fc8c0761` |
| `record` | [pypurs-record](https://github.com/0x000000000000000000001/pypurs-record) | `17abd78c8be2` |
| `refs` | [pypurs-refs](https://github.com/0x000000000000000000001/pypurs-refs) | `8a2220cd4295` |
| `run` | [pypurs-run](https://github.com/0x000000000000000000001/pypurs-run) | `4920d2ad09fe` |
| `simple-json` | [pypurs-simple-json](https://github.com/0x000000000000000000001/pypurs-simple-json) | `625c02aa81c8` |
| `spec` | [pypurs-spec](https://github.com/0x000000000000000000001/pypurs-spec) | `70e78dac6266` |
| `st` | [pypurs-st](https://github.com/0x000000000000000000001/pypurs-st) | `22dce70b0d30` |
| `strings` | [pypurs-strings](https://github.com/0x000000000000000000001/pypurs-strings) | `315770966000` |
| `strings-extra` | [pypurs-strings-extra](https://github.com/0x000000000000000000001/pypurs-strings-extra) | `ee5db6908e95` |
| `unfoldable` | [pypurs-unfoldable](https://github.com/0x000000000000000000001/pypurs-unfoldable) | `6aa3ed5c0405` |
| `unsafe-coerce` | [pypurs-unsafe-coerce](https://github.com/0x000000000000000000001/pypurs-unsafe-coerce) | `ebc2c0aad091` |
| `uuid` | [pypurs-uuid](https://github.com/0x000000000000000000001/pypurs-uuid) | `cc410763cf25` |
| `variant` | [pypurs-variant](https://github.com/0x000000000000000000001/pypurs-variant) | `6326121323ba` |
| `yoga-json` | [pypurs-yoga-json](https://github.com/0x000000000000000000001/pypurs-yoga-json) | `cc314c3265c1` |
<!-- pypurs:libraries-catalog:end -->

## Verification

All 58 `pypurs-*` ports are validated on Python 3.12 and Python 3.13 in both modular (`output/Test.Main/main.py`) and single-file bundle (`output/Test.Main/main.bundle.py`) modes, plus direct `pytest` suites where present. See [Testing](testing.md) and [Quality record](quality.md).
