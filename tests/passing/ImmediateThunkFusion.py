_calls = [0]
_depth_calls = [0]
_value_calls = [0]

def opaque(value):
    return value

def countedSeed(_unit):
    _calls[0] += 1
    return 4

def readCalls():
    return _calls[0]

def invoke(f):
    return f(None)

def countedDepth(n):
    _depth_calls[0] += 1
    return n

def readDepthCalls():
    return _depth_calls[0]

def countedValue(v):
    _value_calls[0] += 1
    return v

def readValueCalls():
    return _value_calls[0]
