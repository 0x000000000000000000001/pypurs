_calls = [0]

def opaque(x):
    return x

def counted(x):
    _calls[0] += 1
    return x + 3

def readCalls():
    return _calls[0]

def invoke(f, x):
    return f(x)
