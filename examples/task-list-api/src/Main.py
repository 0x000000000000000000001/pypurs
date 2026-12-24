import asyncio
import json
import signal


def encodeTasksJson(tasks: list[dict]) -> str:
    return json.dumps(tasks, separators=(",", ":"))


def encodeTaskJson(task: dict) -> str:
    return json.dumps(task, separators=(",", ":"))


def parseTitleJson(body: str) -> str:
    try:
        data = json.loads(body)
        if isinstance(data, dict) and isinstance(data.get("title"), str):
            return data["title"].strip()
    except Exception:
        pass
    return ""


def installShutdownHook(cb) -> None:
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        return
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, cb)
        except NotImplementedError:
            pass
