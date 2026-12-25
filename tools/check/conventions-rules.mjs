// Structural rules, 10-layer boundaries, and PureScript source parsers for
// `tools/check/check-conventions.mjs`.

export const moduleLimit = 400;
export const functionLimit = 60;

const skipKeywords = new Set([
  'module',
  'import',
  'type',
  'data',
  'newtype',
  'class',
  'instance',
  'derive',
  'foreign',
  'infix',
  'infixl',
  'infixr',
]);

// Layer boundaries: lower layers never depend on orchestration or printing.
export const layerRules = [
  {
    layer: /^Pypurs\.(Budget|Hash|RuntimeNames)$/,
    allows: () => false,
    message: 'core leaf modules must not depend on internal compiler modules',
  },
  {
    layer: /^Pypurs\.PyAst(\.|$)/,
    allows: (name) => /^Pypurs\.PyAst(\.|$)/.test(name),
    message: 'PyAst is a base layer and may only depend on PyAst modules',
  },
  {
    layer: /^Pypurs\.Frontend(\.|$)/,
    allows: (name) => /^Pypurs\.Frontend(\.|$)/.test(name),
    message: 'Frontend may only depend on Frontend modules',
  },
  {
    layer: /^Pypurs\.TastPass\.Common(\.|$)/,
    allows: (name) => /^Pypurs\.TastPass\.Common(\.|$)/.test(name) || name === 'Pypurs.Budget',
    message: 'TastPass.Common helpers may only depend on TastPass.Common modules and Budget',
  },
  {
    layer: /^Pypurs\.PyPass(\.|$)/,
    allows: (name) =>
      /^(Pypurs\.PyPass|Pypurs\.PyAst)(\.|$)/.test(name) ||
      name === 'Pypurs.RuntimeNames' ||
      name === 'Pypurs.Budget',
    message: 'PyPass may only depend on PyPass, PyAst, Budget and RuntimeNames',
  },
  {
    layer: /^Pypurs\.Printer(\.|$)/,
    allows: (name) =>
      /^(Pypurs\.Printer|Pypurs\.PyAst)(\.|$)/.test(name) || name === 'Pypurs.RuntimeNames',
    message: 'Printer may only depend on Printer, PyAst and RuntimeNames',
  },
];

export const forbiddenImports = [
  {
    from: /^Pypurs\./,
    to: /^Main(\.|$)/,
    message: 'compiler modules must not depend on the Main orchestration layer',
  },
  {
    from: /^Pypurs\.CodeGen(\.|$)/,
    to: /^Pypurs\.(Printer|Frontend|Build)(\.|$)/,
    message: 'CodeGen must not depend on Printer, Frontend or Build',
  },
  {
    from: /^Pypurs\.TastPass(\.|$)/,
    to: /^Pypurs\.(CodeGen|PyPass|Printer|Frontend|Build)(\.|$)/,
    message: 'TAST passes must not depend on CodeGen, PyPass, Printer, Frontend or Build',
  },
  {
    from: /^Main\.(Selection|Options|Init)$/,
    to: /^Main(\.|$)/,
    message: 'leaf Main modules must not depend on other Main modules',
  },
];

export function lineCount(source) {
  const lines = source.split('\n');
  return source.endsWith('\n') ? lines.length - 1 : lines.length;
}

export function declarations(source) {
  const lines = source.split('\n');
  const found = [];
  let current = null;
  let blockComment = false;

  const close = () => {
    if (current === null) return;
    found.push({
      name: current.name,
      line: current.line,
      length: current.lastContent - current.line + 1,
    });
    current = null;
  };

  for (let index = 0; index < lines.length; index++) {
    const line = lines[index];
    const trimmed = line.trim();

    if (blockComment) {
      if (line.includes('-}')) blockComment = false;
      continue;
    }
    if (trimmed === '') continue;
    if (line.trimStart().startsWith('{-') && !line.includes('-}')) {
      blockComment = true;
      if (!/^\s/.test(line)) close();
      continue;
    }
    if (/^\s/.test(line)) {
      if (current !== null) current.lastContent = index + 1;
      continue;
    }
    if (line.startsWith('--') || line.startsWith('|')) {
      close();
      continue;
    }

    const keyword = line.match(/^([a-z]+)/)?.[1];
    if (keyword && skipKeywords.has(keyword)) {
      close();
      continue;
    }

    const nameMatch = line.match(/^([A-Za-z_][\w']*|\([^)]*\))/);
    if (!nameMatch) {
      close();
      continue;
    }
    const name = nameMatch[1];
    if (current !== null && current.name === name) {
      current.lastContent = index + 1;
      continue;
    }
    close();
    current = { name, line: index + 1, lastContent: index + 1 };
  }
  close();
  return found;
}

export function importsOf(source) {
  return [...source.matchAll(/^import\s+([\w.]+)/gm)].map((match) => ({
    name: match[1],
    line: source.slice(0, match.index).split('\n').length,
  }));
}

export function moduleNameOf(source) {
  return source.match(/^module\s+([\w.]+)/m)?.[1] ?? '<unknown>';
}

export function rawSentinelsOf(lines) {
  return lines
    .map((line, index) => ({ line, index }))
    .filter(({ line }) => /PyRaw\s+""/.test(line) && !/\bPyRaw\s+""\s*->/.test(line));
}

export function emDashLinesOf(source) {
  const lines = [];
  source.split('\n').forEach((line, index) => {
    if (line.includes('\u2014')) lines.push(index + 1);
  });
  return lines;
}

export function hasForeignImport(source) {
  return /^foreign import\s+(?!data\b)/m.test(source);
}
