# pypurs: raw
def assertThrowsImpl(arg):
    def _1(f):
        def _eff():
            try:
                f(arg)
            except BaseException as exc:
                return str(exc)
            raise RuntimeError("Assertion failed: An error should have been thrown")
        return _eff
    return _1
