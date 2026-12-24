_events = []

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

def readEvents():
    return ",".join(_events)
