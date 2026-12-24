import array
import math

try:
    import numpy as _np
except ImportError:
    _np = None

backendName: str = "numpy" if _np is not None else "stdlib array/memoryview"


def fromNumbers(xs: list[float]):
    if _np is not None:
        return _np.asarray(xs, dtype=_np.float64)
    return memoryview(array.array("d", xs))


def dot(a, b) -> float:
    if _np is not None:
        return float(_np.dot(a, b))
    return float(sum(x * y for x, y in zip(a, b, strict=False)))


def l2Norm(a) -> float:
    if _np is not None:
        return float(_np.linalg.norm(a))
    return math.sqrt(sum(x * x for x in a))


def softmax(a) -> list[float]:
    if _np is not None:
        shifted = a - _np.max(a)
        exps = _np.exp(shifted)
        return [float(x) for x in (exps / _np.sum(exps))]
    vals = list(a)
    if not vals:
        return []
    m = max(vals)
    exps = [math.exp(v - m) for v in vals]
    total = sum(exps)
    return [e / total for e in exps]
