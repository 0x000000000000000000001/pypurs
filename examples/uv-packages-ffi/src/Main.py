import json

try:
    import orjson as _orjson
except ImportError:
    _orjson = None

encoderName: str = "orjson" if _orjson is not None else "stdlib json"


def encodeRecord(rec: dict) -> str:
    if _orjson is not None:
        return _orjson.dumps(rec, option=_orjson.OPT_SORT_KEYS).decode("utf-8")
    return json.dumps(rec, sort_keys=True, separators=(",", ":"))
