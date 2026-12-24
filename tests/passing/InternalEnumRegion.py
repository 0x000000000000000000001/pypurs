_retained = [None]

def opaque(value):
    return value

def _is_red(color):
    return isinstance(color, tuple) and len(color) == 1 and color[0] == 0

def _is_color(color):
    return isinstance(color, tuple) and len(color) == 1 and color[0] in (0, 1)

def inspectColor(color):
    return _is_red(color)

def inspectBox(box):
    if not _is_red(box["color"]):
        return False
    chain = box["chain"]
    while isinstance(chain, tuple) and len(chain) == 4 and chain[0] == 1:
        if not _is_color(chain[1]):
            return False
        chain = chain[3]
    return isinstance(chain, tuple) and len(chain) == 1 and chain[0] == 0

def retainColor(fn):
    _retained[0] = fn

def recalledColor():
    color = _retained[0](None)
    return _is_red(color)
