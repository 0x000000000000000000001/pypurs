def opaque(value):
    return value

def invoke(f, x):
    return f(x)

def overapply(f, x, y):
    return f(x)(y)
