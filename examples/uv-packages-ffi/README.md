# uv-packages-ffi

Shows how to manage external Python packages with `pyproject.toml` and `uv` while compiling PureScript sources with `pypurs`.

```bash
uv sync
pypurs --spago --main Main --bundle
uv run python output/Main/main.py
```

The FFI module works out of the box even without external packages installed (falling back cleanly to stdlib `urllib.parse` and `json`), and automatically uses `httpx` or `orjson` when present in the `uv` environment.
