_events = []

def opaque(x):
    return x

def stamp(x):
    _events.append(str(x))
    return x

def reset():
    _events.clear()

def events():
    return ",".join(_events)
