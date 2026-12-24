import fs from 'node:fs';
import path from 'node:path';

export const isMissingFile = (error) => error.code === 'ENOENT';

const invalidatePycache = (filePath) => {
  if (!filePath.endsWith('.py')) return;
  const pycacheDir = path.join(path.dirname(filePath), '__pycache__');
  const prefix = `${path.basename(filePath, '.py')}.`;
  let entries;
  try {
    entries = fs.readdirSync(pycacheDir);
  } catch {
    return;
  }
  for (const name of entries) {
    if (name.startsWith(prefix) && name.endsWith('.pyc')) {
      try {
        fs.unlinkSync(path.join(pycacheDir, name));
      } catch {
        // ignore races
      }
    }
  }
};

export const mkdirAndWriteIfChanged = (dir) => (filePath) => (contents) => () => {
  fs.mkdirSync(dir, { recursive: true });
  const next = Buffer.from(contents, 'utf8');
  try {
    const prev = fs.readFileSync(filePath);
    if (prev.equals(next)) return;
  } catch (err) {
    if (err && err.code !== 'ENOENT') throw err;
  }
  fs.writeFileSync(filePath, next);
  invalidatePycache(filePath);
};
