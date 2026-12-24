def mergeImpl(left, right):
    out = dict(right)
    out.update(left)
    return out
