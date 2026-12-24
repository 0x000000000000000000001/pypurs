# hello-ffi

Demonstrates idiomatic Python 3.12+ FFI alongside `.purs` modules:

- Typed constants (`VERSION`)
- Pure multi-argument functions (`formatGreeting`)
- Synchronous `Effect` (`currentPlatform`)
- Asynchronous `EffectFnAff` backed by native `async def` on `asyncio` (`delayedEchoImpl`)
- Reserved keyword export (`@pypurs_export("from")`)

```bash
pypurs --spago --main Main --bundle
python3 output/Main/main.py
python3 output/Main/main.bundle.py
```
