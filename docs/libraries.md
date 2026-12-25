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
      ref: 154a36921ec28f99ddf567d84e5dfd7fa6de10b0
    argonaut-core:
      git: https://github.com/0x000000000000000000001/pypurs-argonaut-core.git
      ref: 0d9c64a12a7f7fb6023e3aab36e4412ae9a6ff3f
    arraybuffer-types:
      git: https://github.com/0x000000000000000000001/pypurs-arraybuffer-types.git
      ref: 55dddf661a7a72335a08dafb9e6e2596f1f70a9a
    arrays:
      git: https://github.com/0x000000000000000000001/pypurs-arrays.git
      ref: da7b02cda0c8193b268841bde0280889f7e9205f
    assert:
      git: https://github.com/0x000000000000000000001/pypurs-assert.git
      ref: 89fbc8d4fc5e1a80f1ce8b80689faac1eba31cf2
    avar:
      git: https://github.com/0x000000000000000000001/pypurs-avar.git
      ref: 11e57ba5848a38caf8fcaa99463a48a2be9fa6f5
    catenable-lists:
      git: https://github.com/0x000000000000000000001/pypurs-catenable-lists.git
      ref: e2fb1fa1c9716c0a6d697d691bfa36186109196c
    console:
      git: https://github.com/0x000000000000000000001/pypurs-console.git
      ref: 85d1ce49c5ce41f8767f51e52934982db544d564
    control:
      git: https://github.com/0x000000000000000000001/pypurs-control.git
      ref: 3025185f75604bf43a6725a65ce83efe49e4168a
    datetime:
      git: https://github.com/0x000000000000000000001/pypurs-datetime.git
      ref: a65d05640a2e9c40522255067b46bd93b71dba1d
    debug:
      git: https://github.com/0x000000000000000000001/pypurs-debug.git
      ref: 8e1f17a5ac424b07d74c707e0be79d8b012d63ab
    effect:
      git: https://github.com/0x000000000000000000001/pypurs-effect.git
      ref: 0126651edd01e9653ed55f1af9c827f2a12062a2
    enums:
      git: https://github.com/0x000000000000000000001/pypurs-enums.git
      ref: 1c853e28f1ac7a0ff8a7dcf7b91c87eee4689241
    exceptions:
      git: https://github.com/0x000000000000000000001/pypurs-exceptions.git
      ref: f1a9b4a7565606b4b61d85dc69c789ad2104e1bc
    foldable-traversable:
      git: https://github.com/0x000000000000000000001/pypurs-foldable-traversable.git
      ref: 6c53d647d23765e0ce53be461d7e37c7d23f6760
    foreign:
      git: https://github.com/0x000000000000000000001/pypurs-foreign.git
      ref: 60eed33f6a2fe4511dae56f7b8e9ed2a60a98892
    foreign-object:
      git: https://github.com/0x000000000000000000001/pypurs-foreign-object.git
      ref: e932139d65d7f503f7c4e10f906c7461db92a5a3
    free:
      git: https://github.com/0x000000000000000000001/pypurs-free.git
      ref: 6b2bfe79a3fde438804fb9a652dccb7a11a843a1
    functions:
      git: https://github.com/0x000000000000000000001/pypurs-functions.git
      ref: 9ba5fea5e0930c32bf4b78448ba2a3f8e63d0dc4
    integers:
      git: https://github.com/0x000000000000000000001/pypurs-integers.git
      ref: d56c595a39151d0bb3f1de6372e6bef9cc2f0e44
    js-bigints:
      git: https://github.com/0x000000000000000000001/pypurs-js-bigints.git
      ref: 7b42ddaaa03492f07ee4a80ede9dc55be9fdd1da
    js-date:
      git: https://github.com/0x000000000000000000001/pypurs-js-date.git
      ref: 4c497c8c61c2a701d06c91f641aa54685c30a0c8
    js-promise:
      git: https://github.com/0x000000000000000000001/pypurs-js-promise.git
      ref: a36152290291a72b431980699c96bf00c7fa8cdd
    js-promise-aff:
      git: https://github.com/0x000000000000000000001/pypurs-js-promise-aff.git
      ref: 1bad4ca2958c05179b0b96005e51a400b0af62d9
    js-uri:
      git: https://github.com/0x000000000000000000001/pypurs-js-uri.git
      ref: 4034e4014faa1e797f8a73a698b7beb744908e9b
    lazy:
      git: https://github.com/0x000000000000000000001/pypurs-lazy.git
      ref: 8017968c0a79497445c038289d405f3b5bad7c5a
    math:
      git: https://github.com/0x000000000000000000001/pypurs-math.git
      ref: 4a3b83dcee47dd187ad912ff4149a80ce27424e1
    node-buffer:
      git: https://github.com/0x000000000000000000001/pypurs-node-buffer.git
      ref: e8f0de24c35467d0fa9b0dee152f23fc09854b74
    node-child-process:
      git: https://github.com/0x000000000000000000001/pypurs-node-child-process.git
      ref: b4b642aca9539ff398209b2ab47207017b9fb665
    node-event-emitter:
      git: https://github.com/0x000000000000000000001/pypurs-node-event-emitter.git
      ref: 3d0a9dc68266f6106de4c24e1ac539979f1387c4
    node-fs:
      git: https://github.com/0x000000000000000000001/pypurs-node-fs.git
      ref: 394d20f086bc821f17b29d9f598220fff27855d8
    node-http:
      git: https://github.com/0x000000000000000000001/pypurs-node-http.git
      ref: 4403bbe17c01f1091079404d64268ef1b237ce7c
    node-net:
      git: https://github.com/0x000000000000000000001/pypurs-node-net.git
      ref: 93933038b901f5c727b4f710681bc7237b925e09
    node-os:
      git: https://github.com/0x000000000000000000001/pypurs-node-os.git
      ref: cf4983b60f0607272d6f4d080038cbf386295a35
    node-path:
      git: https://github.com/0x000000000000000000001/pypurs-node-path.git
      ref: 80331bf247f3bca918c040c462624bde2e44f78a
    node-process:
      git: https://github.com/0x000000000000000000001/pypurs-node-process.git
      ref: 172706fe37ac2650c438352fc2bd724d8659e7cb
    node-streams:
      git: https://github.com/0x000000000000000000001/pypurs-node-streams.git
      ref: 1457c948d4034611ac74d1c7f13238eed4fc77ed
    now:
      git: https://github.com/0x000000000000000000001/pypurs-now.git
      ref: fefa9cbf340a867bb6a1fad40a6dad7c514ed077
    nullable:
      git: https://github.com/0x000000000000000000001/pypurs-nullable.git
      ref: 5554052208e9623985347239bb7be34c03b988a3
    numbers:
      git: https://github.com/0x000000000000000000001/pypurs-numbers.git
      ref: 6c8359b4aafd2de8d7636be48aeb889748098cee
    ordered-collections:
      git: https://github.com/0x000000000000000000001/pypurs-ordered-collections.git
      ref: edaf82cf4a132adcf70001b089aaacbfdad63d61
    partial:
      git: https://github.com/0x000000000000000000001/pypurs-partial.git
      ref: db4508b8ea4737b2506b4bdf4d6e6b8747494db8
    prelude:
      git: https://github.com/0x000000000000000000001/pypurs-prelude.git
      ref: c93e4707ae89c87f2a22a298d420a3db749e6ea1
    quickcheck:
      git: https://github.com/0x000000000000000000001/pypurs-quickcheck.git
      ref: 6515ad2af3db1027328b1ace2e4a38df7bb074aa
    random:
      git: https://github.com/0x000000000000000000001/pypurs-random.git
      ref: 0a169d344e87348f99284358a67e10352660cf65
    record:
      git: https://github.com/0x000000000000000000001/pypurs-record.git
      ref: 047fb967872e53e5d0754e88a35701c42b3ba04c
    refs:
      git: https://github.com/0x000000000000000000001/pypurs-refs.git
      ref: 3fe856f8ee04f7b3f9f1cb8cbc1ba4b3bf5dfc0a
    run:
      git: https://github.com/0x000000000000000000001/pypurs-run.git
      ref: 1d0b3427e9251812412ae7f5c10ac3419fbaaecf
    simple-json:
      git: https://github.com/0x000000000000000000001/pypurs-simple-json.git
      ref: ce1e35ecb1032546826dfc301f48201c62de74b1
    spec:
      git: https://github.com/0x000000000000000000001/pypurs-spec.git
      ref: 1b079152fa898c8767873a67da62e23f731fcaec
    st:
      git: https://github.com/0x000000000000000000001/pypurs-st.git
      ref: 238fd56d24604d7411c840daefd388d77c219f62
    strings:
      git: https://github.com/0x000000000000000000001/pypurs-strings.git
      ref: e80f43791ae1f10237553c2693216521c376ea4e
    strings-extra:
      git: https://github.com/0x000000000000000000001/pypurs-strings-extra.git
      ref: 4610af3f1088639c2f65c64d66911ce988d86ee5
    unfoldable:
      git: https://github.com/0x000000000000000000001/pypurs-unfoldable.git
      ref: cf5f2e9d18e530d9bc3a95a3b11fcd1df74523be
    unsafe-coerce:
      git: https://github.com/0x000000000000000000001/pypurs-unsafe-coerce.git
      ref: ce4e2f5a320a58c7eeb927b0bd9fe043316dc60f
    uuid:
      git: https://github.com/0x000000000000000000001/pypurs-uuid.git
      ref: 90d42aae33f1743fca4532ff553c2948891bde02
    variant:
      git: https://github.com/0x000000000000000000001/pypurs-variant.git
      ref: 10418c328b6ebdad4e28c9a7bec1649fddc2a97a
    yoga-json:
      git: https://github.com/0x000000000000000000001/pypurs-yoga-json.git
      ref: b27453acbb0a76072b6d3a131a95b50ef581845f
```

</details>

| Package | Repository | Pinned commit |
| --- | --- | --- |
| `aff` | [pypurs-aff](https://github.com/0x000000000000000000001/pypurs-aff) | `154a36921ec2` |
| `argonaut-core` | [pypurs-argonaut-core](https://github.com/0x000000000000000000001/pypurs-argonaut-core) | `0d9c64a12a7f` |
| `arraybuffer-types` | [pypurs-arraybuffer-types](https://github.com/0x000000000000000000001/pypurs-arraybuffer-types) | `55dddf661a7a` |
| `arrays` | [pypurs-arrays](https://github.com/0x000000000000000000001/pypurs-arrays) | `da7b02cda0c8` |
| `assert` | [pypurs-assert](https://github.com/0x000000000000000000001/pypurs-assert) | `89fbc8d4fc5e` |
| `avar` | [pypurs-avar](https://github.com/0x000000000000000000001/pypurs-avar) | `11e57ba5848a` |
| `catenable-lists` | [pypurs-catenable-lists](https://github.com/0x000000000000000000001/pypurs-catenable-lists) | `e2fb1fa1c971` |
| `console` | [pypurs-console](https://github.com/0x000000000000000000001/pypurs-console) | `85d1ce49c5ce` |
| `control` | [pypurs-control](https://github.com/0x000000000000000000001/pypurs-control) | `3025185f7560` |
| `datetime` | [pypurs-datetime](https://github.com/0x000000000000000000001/pypurs-datetime) | `a65d05640a2e` |
| `debug` | [pypurs-debug](https://github.com/0x000000000000000000001/pypurs-debug) | `8e1f17a5ac42` |
| `effect` | [pypurs-effect](https://github.com/0x000000000000000000001/pypurs-effect) | `0126651edd01` |
| `enums` | [pypurs-enums](https://github.com/0x000000000000000000001/pypurs-enums) | `1c853e28f1ac` |
| `exceptions` | [pypurs-exceptions](https://github.com/0x000000000000000000001/pypurs-exceptions) | `f1a9b4a75656` |
| `foldable-traversable` | [pypurs-foldable-traversable](https://github.com/0x000000000000000000001/pypurs-foldable-traversable) | `6c53d647d237` |
| `foreign` | [pypurs-foreign](https://github.com/0x000000000000000000001/pypurs-foreign) | `60eed33f6a2f` |
| `foreign-object` | [pypurs-foreign-object](https://github.com/0x000000000000000000001/pypurs-foreign-object) | `e932139d65d7` |
| `free` | [pypurs-free](https://github.com/0x000000000000000000001/pypurs-free) | `6b2bfe79a3fd` |
| `functions` | [pypurs-functions](https://github.com/0x000000000000000000001/pypurs-functions) | `9ba5fea5e093` |
| `integers` | [pypurs-integers](https://github.com/0x000000000000000000001/pypurs-integers) | `d56c595a3915` |
| `js-bigints` | [pypurs-js-bigints](https://github.com/0x000000000000000000001/pypurs-js-bigints) | `7b42ddaaa034` |
| `js-date` | [pypurs-js-date](https://github.com/0x000000000000000000001/pypurs-js-date) | `4c497c8c61c2` |
| `js-promise` | [pypurs-js-promise](https://github.com/0x000000000000000000001/pypurs-js-promise) | `a36152290291` |
| `js-promise-aff` | [pypurs-js-promise-aff](https://github.com/0x000000000000000000001/pypurs-js-promise-aff) | `1bad4ca2958c` |
| `js-uri` | [pypurs-js-uri](https://github.com/0x000000000000000000001/pypurs-js-uri) | `4034e4014faa` |
| `lazy` | [pypurs-lazy](https://github.com/0x000000000000000000001/pypurs-lazy) | `8017968c0a79` |
| `math` | [pypurs-math](https://github.com/0x000000000000000000001/pypurs-math) | `4a3b83dcee47` |
| `node-buffer` | [pypurs-node-buffer](https://github.com/0x000000000000000000001/pypurs-node-buffer) | `e8f0de24c354` |
| `node-child-process` | [pypurs-node-child-process](https://github.com/0x000000000000000000001/pypurs-node-child-process) | `b4b642aca953` |
| `node-event-emitter` | [pypurs-node-event-emitter](https://github.com/0x000000000000000000001/pypurs-node-event-emitter) | `3d0a9dc68266` |
| `node-fs` | [pypurs-node-fs](https://github.com/0x000000000000000000001/pypurs-node-fs) | `394d20f086bc` |
| `node-http` | [pypurs-node-http](https://github.com/0x000000000000000000001/pypurs-node-http) | `4403bbe17c01` |
| `node-net` | [pypurs-node-net](https://github.com/0x000000000000000000001/pypurs-node-net) | `93933038b901` |
| `node-os` | [pypurs-node-os](https://github.com/0x000000000000000000001/pypurs-node-os) | `cf4983b60f06` |
| `node-path` | [pypurs-node-path](https://github.com/0x000000000000000000001/pypurs-node-path) | `80331bf247f3` |
| `node-process` | [pypurs-node-process](https://github.com/0x000000000000000000001/pypurs-node-process) | `172706fe37ac` |
| `node-streams` | [pypurs-node-streams](https://github.com/0x000000000000000000001/pypurs-node-streams) | `1457c948d403` |
| `now` | [pypurs-now](https://github.com/0x000000000000000000001/pypurs-now) | `fefa9cbf340a` |
| `nullable` | [pypurs-nullable](https://github.com/0x000000000000000000001/pypurs-nullable) | `5554052208e9` |
| `numbers` | [pypurs-numbers](https://github.com/0x000000000000000000001/pypurs-numbers) | `6c8359b4aafd` |
| `ordered-collections` | [pypurs-ordered-collections](https://github.com/0x000000000000000000001/pypurs-ordered-collections) | `edaf82cf4a13` |
| `partial` | [pypurs-partial](https://github.com/0x000000000000000000001/pypurs-partial) | `db4508b8ea47` |
| `prelude` | [pypurs-prelude](https://github.com/0x000000000000000000001/pypurs-prelude) | `c93e4707ae89` |
| `quickcheck` | [pypurs-quickcheck](https://github.com/0x000000000000000000001/pypurs-quickcheck) | `6515ad2af3db` |
| `random` | [pypurs-random](https://github.com/0x000000000000000000001/pypurs-random) | `0a169d344e87` |
| `record` | [pypurs-record](https://github.com/0x000000000000000000001/pypurs-record) | `047fb967872e` |
| `refs` | [pypurs-refs](https://github.com/0x000000000000000000001/pypurs-refs) | `3fe856f8ee04` |
| `run` | [pypurs-run](https://github.com/0x000000000000000000001/pypurs-run) | `1d0b3427e925` |
| `simple-json` | [pypurs-simple-json](https://github.com/0x000000000000000000001/pypurs-simple-json) | `ce1e35ecb103` |
| `spec` | [pypurs-spec](https://github.com/0x000000000000000000001/pypurs-spec) | `1b079152fa89` |
| `st` | [pypurs-st](https://github.com/0x000000000000000000001/pypurs-st) | `238fd56d2460` |
| `strings` | [pypurs-strings](https://github.com/0x000000000000000000001/pypurs-strings) | `e80f43791ae1` |
| `strings-extra` | [pypurs-strings-extra](https://github.com/0x000000000000000000001/pypurs-strings-extra) | `4610af3f1088` |
| `unfoldable` | [pypurs-unfoldable](https://github.com/0x000000000000000000001/pypurs-unfoldable) | `cf5f2e9d18e5` |
| `unsafe-coerce` | [pypurs-unsafe-coerce](https://github.com/0x000000000000000000001/pypurs-unsafe-coerce) | `ce4e2f5a320a` |
| `uuid` | [pypurs-uuid](https://github.com/0x000000000000000000001/pypurs-uuid) | `90d42aae33f1` |
| `variant` | [pypurs-variant](https://github.com/0x000000000000000000001/pypurs-variant) | `10418c328b6e` |
| `yoga-json` | [pypurs-yoga-json](https://github.com/0x000000000000000000001/pypurs-yoga-json) | `b27453acbb0a` |
<!-- pypurs:libraries-catalog:end -->

## Verification

All 58 `pypurs-*` ports are validated on Python 3.12 and Python 3.13 in both modular (`output/Test.Main/main.py`) and single-file bundle (`output/Test.Main/main.bundle.py`) modes, plus direct `pytest` suites where present. See [Testing](testing.md) and [Quality record](quality.md).
