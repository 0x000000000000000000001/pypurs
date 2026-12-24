def _inspect_chain(chain):
    while isinstance(chain, tuple) and len(chain) == 3 and chain[0] == 1:
        if not (isinstance(chain[1], int) and not isinstance(chain[1], bool)):
            return False
        chain = chain[2]
    return isinstance(chain, tuple) and len(chain) == 1 and chain[0] == 0

def opaque(value):
    return value

def inspectChain(chain):
    return _inspect_chain(chain)

def inspectWrapped(wrapped):
    if isinstance(wrapped, tuple) and len(wrapped) == 1 and wrapped[0] == 0:
        return True
    if isinstance(wrapped, tuple) and len(wrapped) == 2 and wrapped[0] == 1:
        return _inspect_chain(wrapped[1])
    return False

def observe(f, chain):
    if not _inspect_chain(chain):
        raise RuntimeError("public tree lost")
    return f(chain)
