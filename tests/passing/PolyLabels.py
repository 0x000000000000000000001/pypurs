def unsafeGet(s, o):
    return o[s]

def unsafeSet(s, a, o):
    out = dict(o)
    out[s] = a
    return out
