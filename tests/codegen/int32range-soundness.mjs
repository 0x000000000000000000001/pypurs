// Direct AST + Python runtime soundness and precision tests for Pypurs.PyPass.Int32Range.
// Covers P0 optIfStmt post-branch flow, P0 wrap32 modulo-2^32 interval evaluation, and
// P1 unbounded-interval propagation across shifts, floor division, bitwise ops, branches,
// loops, tuple assignments/swaps, multi-step copy chains, PyForRange, nested defs,
// 0xFFFFFFFF masks, and IEEE-754 float64 division precision boundaries.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { detectPythons } from '../../tools/test/spago-helper.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const pythons = detectPythons().map((p) => p.bin);

async function loadCompilerModules() {
  const Int32Range = await import(path.join(root, 'output/Pypurs.PyPass.Int32Range/index.js'));
  const Interval = await import(
    path.join(root, 'output/Pypurs.PyPass.Int32Range.Interval/index.js')
  );
  const PyAst = await import(path.join(root, 'output/Pypurs.PyAst/index.js'));
  const Printer = await import(path.join(root, 'output/Pypurs.Printer/index.js'));
  const CoreFn = await import(
    path.join(root, 'output/PureScript.Backend.Optimizer.CoreFn/index.js')
  );
  const MaybeMod = await import(path.join(root, 'output/Data.Maybe/index.js'));
  const SetMod = await import(path.join(root, 'output/Data.Set/index.js'));
  return { Int32Range, Interval, PyAst, Printer, CoreFn, MaybeMod, SetMod };
}

function makeHelpers({ Interval, PyAst, CoreFn, MaybeMod }) {
  const id = (s) => PyAst.PyGenIdent.create(s);
  const v = (s) => PyAst.PyVar.create(CoreFn.Qualified.create(MaybeMod.Nothing.value)(id(s)));
  const int = (n) => PyAst.PyInt.create(n);
  const raw = (s) => PyAst.PyRaw.create(s);
  const bin = (op, a, b) => PyAst.PyBinary.create(op)(a)(b);
  const assign = (lhs, rhs) => PyAst.PyAssign.create(lhs)(rhs);
  const ret = (e) => PyAst.PyReturn.create(MaybeMod.Just.create(e));
  const wrap = (e) => Interval.wrap32(e);
  return { id, v, int, raw, bin, assign, ret, wrap };
}

function optimizeAndPrint(mods, decls) {
  const { Int32Range, Printer, CoreFn, SetMod } = mods;
  const mod = {
    name: CoreFn.ModuleName('Int32RangeTest'),
    imports: [],
    hasForeign: false,
    usesRuntime: false,
    runtimeHelpers: SetMod.empty,
    ctors: [],
    decls,
    localExports: [],
    foreignExports: [],
    reExports: [],
  };
  const opt = Int32Range.optimizeModule(mod);
  const printed = Printer.printModularModule(opt)(false);
  // Strip module header lines so generated functions can run standalone via python3 -c
  return printed
    .split('\n')
    .filter(
      (l) => !l.startsWith('from .') && !l.startsWith('from __future__') && !l.startsWith('#'),
    )
    .join('\n');
}

function countWraps(pySrc) {
  return (pySrc.match(/0x80000000/g) || []).length / 2;
}

test('Int32Range AST soundness: unbounded interval propagation, bitwise/shift/div, wrap32, and optIfStmt', async () => {
  const mods = await loadCompilerModules();
  const { PyAst } = mods;
  const { id, v, int, raw, bin, assign, ret, wrap } = makeHelpers(mods);

  // Build an unbounded loop helper: u = 0; while steps > 0: u = u + step; steps = steps - 1
  const unboundedLoop = (uName, stepName, stepsName) => [
    assign(v(uName), int(0)),
    PyAst.PyWhile.create(bin(PyAst.PyGt.value, v(stepsName), int(0)))([
      assign(v(uName), bin(PyAst.PyAdd.value, v(uName), v(stepName))),
      assign(v(stepsName), bin(PyAst.PySub.value, v(stepsName), int(1))),
    ]),
  ];

  const fnDefs = [
    // 1. P1-1a: unbounded u >> 31 must NOT shrink into i32Full
    {
      name: 'f_unbounded_shr',
      params: ['step', 'steps'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        ret(wrap(bin(PyAst.PyShr.value, v('u'), int(31)))),
      ],
      expectedWraps: 1,
    },
    // 2. P1-1b: unbounded u // 1000000000 must NOT shrink into i32Full
    {
      name: 'f_unbounded_div',
      params: ['step', 'steps'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        ret(wrap(bin(PyAst.PyFloorDiv.value, v('u'), int(1000000000)))),
      ],
      expectedWraps: 1,
    },
    // 3. P1-1c: unbounded u | 1, u ^ 1, u & a must NOT assume i32Full
    {
      name: 'f_unbounded_bitops',
      params: ['step', 'steps', 'a'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        ret(
          PyAst.PyTuple.create([
            wrap(bin(PyAst.PyBitOr.value, v('u'), int(1))),
            wrap(bin(PyAst.PyBitXor.value, v('u'), int(1))),
            wrap(bin(PyAst.PyBitAnd.value, v('u'), v('a'))),
          ]),
        ),
      ],
      expectedWraps: 3,
    },
    // 4. P1-2a: dropFlowBlocks propagates already-unbounded u into w inside if
    {
      name: 'f_drop_copy_if',
      params: ['step', 'steps', 'c'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        assign(v('w'), int(0)),
        PyAst.PyIf.create(v('c'))([assign(v('w'), v('u'))])([]),
        ret(wrap(v('w'))),
      ],
      expectedWraps: 1,
    },
    // 5. P1-2b: dropFlowBlocks keeps u unbounded when only partially overwritten in if
    {
      name: 'f_drop_partial_overwrite',
      params: ['step', 'steps', 'c'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        PyAst.PyIf.create(v('c'))([assign(v('u'), int(0))])([]),
        ret(wrap(v('u'))),
      ],
      expectedWraps: 1,
    },
    // 6. P1-2c: updateTupleRanges propagates already-unbounded u into tuple LHS
    {
      name: 'f_tuple_copy',
      params: ['step', 'steps'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        assign(PyAst.PyTuple.create([v('w'), v('z')]), PyAst.PyTuple.create([v('u'), int(1)])),
        ret(wrap(v('w'))),
      ],
      expectedWraps: 1,
    },
    // 7. P1-2d: simultaneous tuple swap (a, b) = (b, a) propagates unbounded b to a
    {
      name: 'f_tuple_swap',
      params: ['step', 'steps'],
      body: [
        ...unboundedLoop('b', 'step', 'steps'),
        assign(v('a'), int(0)),
        assign(PyAst.PyTuple.create([v('a'), v('b')]), PyAst.PyTuple.create([v('b'), v('a')])),
        ret(wrap(v('a'))),
      ],
      expectedWraps: 1,
    },
    // 8. 5-step copy chain inside while loop requires fixed-point convergence
    {
      name: 'f_copy_chain',
      params: ['step', 'steps'],
      body: [
        assign(v('u'), int(0)),
        assign(v('c1'), int(0)),
        assign(v('c2'), int(0)),
        assign(v('c3'), int(0)),
        assign(v('c4'), int(0)),
        assign(v('c5'), int(0)),
        PyAst.PyWhile.create(bin(PyAst.PyGt.value, v('steps'), int(0)))([
          assign(v('c5'), v('c4')),
          assign(v('c4'), v('c3')),
          assign(v('c3'), v('c2')),
          assign(v('c2'), v('c1')),
          assign(v('c1'), v('u')),
          assign(v('u'), bin(PyAst.PyAdd.value, v('u'), v('step'))),
          assign(v('steps'), bin(PyAst.PySub.value, v('steps'), int(1))),
        ]),
        ret(wrap(v('c5'))),
      ],
      expectedWraps: 1,
    },
    // 9. Unsigned 32-bit mask (a & 0xFFFFFFFF) must not downgrade to signed i32Full
    {
      name: 'f_u32_mask',
      params: ['a'],
      body: [
        assign(v('t'), bin(PyAst.PyBitAnd.value, v('a'), raw('0xFFFFFFFF'))),
        ret(wrap(v('t'))),
      ],
      expectedWraps: 1,
    },
    // 10. PyForRange with unbounded hi propagates unboundedness to loop var and copies
    {
      name: 'f_unbounded_for',
      params: ['step', 'steps'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        assign(v('x'), int(0)),
        PyAst.PyForRange.create(id('i'))(int(0))(v('u'))([assign(v('x'), v('i'))]),
        ret(PyAst.PyTuple.create([wrap(v('x')), wrap(v('i'))])),
      ],
      expectedWraps: 2,
    },
    // 11. Nested PyDef capturing outer unbounded variable preserves unboundedness
    {
      name: 'f_nested_def',
      params: ['step', 'steps'],
      body: [
        ...unboundedLoop('u', 'step', 'steps'),
        PyAst.PyDef.create({ name: id('inner'), params: [], body: [ret(wrap(v('u')))] }),
        ret(PyAst.PyCall.create(v('inner'))([])),
      ],
      expectedWraps: 1,
    },
    // 12. P0 #1 direct AST: optIfStmt preserves post-then assignments when else exits
    {
      name: 'f_if_else_exits',
      params: ['c'],
      body: [
        assign(v('r'), int(0)),
        PyAst.PyIf.create(v('c'))([assign(v('r'), int(2147483647))])([ret(int(0))]),
        ret(wrap(bin(PyAst.PyAdd.value, v('r'), int(1)))),
      ],
      expectedWraps: 1,
    },
    // 13. P0 #2 direct AST: nested wrap32 straddling i32Max does not clamp to i32Full
    {
      name: 'f_nested_wrap',
      params: ['k'],
      body: [
        ret(
          wrap(
            bin(
              PyAst.PySub.value,
              wrap(
                bin(PyAst.PyAdd.value, int(2147483640), bin(PyAst.PyMod.value, v('k'), int(10))),
              ),
              int(5),
            ),
          ),
        ),
      ],
      expectedWraps: 2,
    },
    // 14. Float64 rounding boundary: (2147483647 * 2147483647) // 2147483647 + 1 wraps to i32Min
    {
      name: 'f_f64_div_boundary',
      params: [],
      body: [
        ret(
          wrap(
            bin(
              PyAst.PyAdd.value,
              bin(
                PyAst.PyFloorDiv.value,
                bin(PyAst.PyMul.value, int(2147483647), int(2147483647)),
                int(2147483647),
              ),
              int(1),
            ),
          ),
        ),
      ],
      expectedWraps: 1,
    },
    // 15. Positive precision check: provably bounded bitwise/shift/div/mod still elide wrap32
    {
      name: 'f_bounded_precision',
      params: ['a', 'b', 'k'],
      body: [
        ret(
          PyAst.PyTuple.create([
            wrap(bin(PyAst.PyBitOr.value, v('a'), v('b'))),
            wrap(bin(PyAst.PyBitXor.value, v('a'), v('b'))),
            wrap(bin(PyAst.PyBitAnd.value, v('a'), v('b'))),
            wrap(bin(PyAst.PyShr.value, v('a'), int(1))),
            wrap(bin(PyAst.PyFloorDiv.value, v('a'), int(2))),
            wrap(
              bin(PyAst.PyShr.value, bin(PyAst.PyBitAnd.value, v('a'), raw('0xFFFFFFFF')), int(1)),
            ),
            wrap(bin(PyAst.PyAdd.value, bin(PyAst.PyMod.value, v('k'), int(10)), int(5))),
          ]),
        ),
      ],
      expectedWraps: 0,
    },
  ];

  // Check generated code wrap counts individually
  const allCode = [];
  for (const spec of fnDefs) {
    const defStmt = PyAst.PyDef.create({
      name: id(spec.name),
      params: spec.params.map(id),
      body: spec.body,
    });
    const pyCode = optimizeAndPrint(mods, [defStmt]);
    const wraps = countWraps(pyCode);
    assert.equal(
      wraps,
      spec.expectedWraps,
      `${spec.name}: expected ${spec.expectedWraps} wrap32(s), got ${wraps}:\n${pyCode}`,
    );
    allCode.push(pyCode);
  }

  // Execute the generated Python code across all detected Python 3.12+ runtimes to verify
  // exact 32-bit two's-complement wraparound on out-of-range runtime values!
  const driver = `
${allCode.join('\n')}
def i32(x):
    return ((x + 0x80000000) & 0xFFFFFFFF) - 0x80000000

# 1. u = 2^62 (2^31 * 2^31, done via step=2^31 steps=2^31 would be slow, use step=2^61, steps=2)
assert f_unbounded_shr(1 << 61, 2) == -2147483648
# 2. u = 3 * 10^18 -> u // 10^9 = 3 * 10^9 -> wraps to i32(3000000000) = -1294967296
assert f_unbounded_div(1500000000000000000, 2) == i32(3000000000)
# 3. u = 2^31 -> u | 1 = 2^31+1 -> wraps to -2147483647; u ^ 1 -> -2147483647; u & -1 -> -2147483648
assert f_unbounded_bitops(1 << 30, 2, -1) == (-2147483647, -2147483647, -2147483648)
# 4. dropFlowBlocks copy inside if
assert f_drop_copy_if(1 << 30, 2, True) == -2147483648
assert f_drop_copy_if(1 << 30, 2, False) == 0
# 5. dropFlowBlocks partial overwrite inside if (branch not taken retains unbounded u)
assert f_drop_partial_overwrite(1 << 30, 2, False) == -2147483648
assert f_drop_partial_overwrite(1 << 30, 2, True) == 0
# 6. updateTupleRanges copy
assert f_tuple_copy(1 << 30, 2) == -2147483648
# 7. simultaneous tuple swap
assert f_tuple_swap(1 << 30, 2) == -2147483648
# 8. 5-step copy chain (after 7 steps of 1<<30, c5 = 2 * (1<<30) = 2^31)
assert f_copy_chain(1 << 30, 7) == -2147483648
# 9. a & 0xFFFFFFFF for a = -1 must wrap back to -1, not stay 4294967295
assert f_u32_mask(-1) == -1
# 11. nested def capturing outer unbounded u
assert f_nested_def(1 << 30, 2) == -2147483648
# 12. optIfStmt post-then flow
assert f_if_else_exits(True) == -2147483648
assert f_if_else_exits(False) == 0
# 13. nested wrap32 straddling i32Max
assert f_nested_wrap(8) == 2147483643
assert f_nested_wrap(9) == 2147483644
assert f_nested_wrap(7) == 2147483642
# 14. f64 division boundary
assert f_f64_div_boundary() == -2147483648
# 15. bounded precision check
assert f_bounded_precision(-1, 5, 8) == (-1, -6, 5, -1, -1, 2147483647, 13)
print("OK")
`;

  for (const py of pythons) {
    const out = execFileSync(py, ['-c', driver], { encoding: 'utf8' }).trim();
    assert.equal(out, 'OK', `Python runtime check failed on ${py}`);
  }
});
