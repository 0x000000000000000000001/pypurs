_inputs = []
_calls = [0]

def opaque(x):
    return x

def countedDepth(x):
    _inputs.append("depth")
    return x

def countedInitial(x):
    _inputs.append("initial")
    return x

def readInputs():
    return ",".join(_inputs)

def observedStep(x):
    _calls[0] += 1
    return x + 2

def readCalls():
    return _calls[0]

def invoke(f, initial):
    return f(initial)["store"]
