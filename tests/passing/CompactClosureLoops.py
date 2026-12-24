def opaque(value):
    return value

def invoke(f, x):
    return f(x)

def inspect(f):
    return callable(f)
