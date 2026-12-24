_retained = [None]

def opaque(value):
    return value

def inspectColor(color):
    return type(color).__name__ == "_Ctor_Red"

def inspectBox(box):
    if type(box["color"]).__name__ != "_Ctor_Red":
        return False
    chain = box["chain"]
    while type(chain).__name__ == "_Ctor_Link":
        if type(chain._0).__name__ not in ("_Ctor_Red", "_Ctor_Blue"):
            return False
        chain = chain._2
    return type(chain).__name__ == "_Ctor_End"

def retainColor(fn):
    _retained[0] = fn

def recalledColor():
    color = _retained[0](None)
    return type(color).__name__ == "_Ctor_Red"
