import asyncio
import platform


def pypurs_export(name):
    def _wrap(fn):
        return fn

    return _wrap


version: str = "1.0.0"


def formatGreeting(name: str, ver: int) -> str:
    return f"Hello {name} {ver // 100}.{ver % 100}!"


def currentPlatform() -> str:
    return platform.system()


async def delayedEchoImpl(ms: int, msg: str) -> str:
    await asyncio.sleep(max(0, ms) / 1000.0)
    return f"[echo after {ms}ms] {msg}"


@pypurs_export("from")
def from_(origin: str) -> str:
    return f"Greetings from {origin}"
