# task-list-api

Persistent HTTP/1.1 JSON CRUD API written in PureScript and compiled by `pypurs` to Python 3.12+.

- HTTP server: `pypurs-node-http` (built on Python `asyncio`)
- Storage: Python stdlib `sqlite3` (zero PyPI dependencies)
- Graceful shutdown on `SIGTERM` / `SIGINT`

```bash
pypurs --spago --main Main --bundle
PORT=8787 DB_PATH=/tmp/tasks.db python3 output/Main/main.py
```

Run the automated end-to-end test across modular, `--bundle-only`, and `--dev`:

```bash
node examples/task-list-api/test.mjs
```
