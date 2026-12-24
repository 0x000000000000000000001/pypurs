fnil = []

def fcons(hd, tl):
    return [hd, *tl]

def fappendImpl(left, right):
    return [*left, *right]

def fflattenImpl(v):
    out = []
    for xs in v:
        out.extend(xs)
    return out

def ftoArray(vect):
    return vect
