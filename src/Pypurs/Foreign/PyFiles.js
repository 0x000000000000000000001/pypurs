import fs from 'node:fs';

export const readFirstExistingPyImpl = (candidates) => () => {
  for (const filePath of candidates) {
    if (!filePath) continue;
    try {
      if (fs.existsSync(filePath) && fs.statSync(filePath).isFile()) {
        return { found: true, source: fs.readFileSync(filePath, 'utf8'), error: '' };
      }
    } catch (err) {
      return { found: false, source: '', error: String(err?.message ?? err) };
    }
  }
  return { found: false, source: '', error: '' };
};
