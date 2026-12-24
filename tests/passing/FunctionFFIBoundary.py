_retained = [None]

def opaque(value):
    return value

def invokeClosure(f, x):
    return f(x)

def invokeRecord(handler, x):
    return handler["callback"](x)

def roundTripForeign(value):
    return value

def retain(handler):
    _retained[0] = handler["callback"]

def recall(x):
    return _retained[0](x)
