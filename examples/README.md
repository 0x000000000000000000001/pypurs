# Examples

Runnable PureScript-to-Python 3.12+ examples built with `pypurs`.

| Example | Description | Dependencies |
| --- | --- | --- |
| [`hello-world`](hello-world/README.md) | Pure PureScript CLI app compiled to modular and bundled Python | Python 3.12+ stdlib only |
| [`hello-ffi`](hello-ffi/README.md) | Idiomatic Python FFI: pure functions, `Effect`, `EffectFnAff` (`async def`), constants, and keyword escaping | Python 3.12+ stdlib only |
| [`uv-packages-ffi`](uv-packages-ffi/README.md) | Using third-party Python packages managed via `pyproject.toml` and `uv` | Python 3.12+ (`uv`) |
| [`ai-ml-numpy-torch`](ai-ml-numpy-torch/README.md) | Zero-copy numeric buffers and tensor/ML pipeline typed in PureScript, with pure-stdlib fallback | Python 3.12+ (optional `numpy`/`torch`) |
| [`task-list-api`](task-list-api/README.md) | Persistent HTTP/1.1 CRUD API on `pypurs-node-http` + `asyncio` + `sqlite3` stdlib | Python 3.12+ stdlib only |
