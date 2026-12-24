_events = []
_threshold = [2]

def opaque(value):
    return value

def newCallback():
    def _outer(acc):
        _events.append(f"first:{acc}")
        def _inner(item):
            _events.append(f"second:{item}")
            return acc + item
        return _inner
    return _outer

def newPredicate():
    def _pred(item):
        _events.append(f"visit:{item}")
        return item > _threshold[0]
    return _pred

def setThreshold(value):
    _threshold[0] = value

def readEvents():
    return ",".join(_events)
