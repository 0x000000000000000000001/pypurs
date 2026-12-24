# pypurs: raw
def runtimeImportImpl(nothing):
    def _1(just):
        def _2(module_name):
            def _3(body):
                def _eff():
                    return body(nothing)()
                return _eff
            return _3
        return _2
    return _1
