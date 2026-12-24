def _inspect_chain(chain):
    while type(chain).__name__ == "_Ctor_Cell":
        if not (isinstance(chain._0, int) and not isinstance(chain._0, bool)):
            return False
        chain = chain._1
    return type(chain).__name__ == "_Ctor_Stop"

def opaque(value):
    return value

def inspectChain(chain):
    return _inspect_chain(chain)

def inspectWrapped(wrapped):
    if type(wrapped).__name__ == "_Ctor_Missing":
        return True
    if type(wrapped).__name__ == "_Ctor_Present":
        return _inspect_chain(wrapped._0)
    return False

def observe(f, chain):
    if not _inspect_chain(chain):
        raise RuntimeError("public tree lost")
    return f(chain)
