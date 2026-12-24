// Byte-for-byte golden Python output verification runner.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));
const update = process.argv.includes('--update');
const jsBin = path.join(root, 'bin', 'pypurs.js');
const casesDir = path.join(root, 'tests', 'golden', 'cases');

if (!fs.existsSync(casesDir)) {
  console.log('0 golden cases checked.');
  process.exit(0);
}

const caseNames = fs
  .readdirSync(casesDir, { withFileTypes: true })
  .filter((d) => d.isDirectory())
  .map((d) => d.name)
  .sort();

let checked = 0;
for (const name of caseNames) {
  const caseDir = path.join(casesDir, name);
  const expectedDir = path.join(caseDir, 'expected');
  const tmpOut = fs.mkdtempSync(path.join(os.tmpdir(), `pypurs-golden-${name}-`));
  try {
    execFileSync('node', [jsBin, '--output', tmpOut, '--no-cache', '--quiet'], {
      cwd: caseDir,
      stdio: 'inherit',
    });
    const generated = path.join(tmpOut, '_ps', 'm_Main.py');
    const actual = fs.readFileSync(generated, 'utf8');
    const expectedPath = path.join(expectedDir, 'm_Main.py');
    if (update) {
      fs.mkdirSync(expectedDir, { recursive: true });
      fs.writeFileSync(expectedPath, actual, 'utf8');
      console.log(`Updated golden: ${name}`);
    } else {
      assert.ok(fs.existsSync(expectedPath), `Missing golden snapshot: ${expectedPath}`);
      const expected = fs.readFileSync(expectedPath, 'utf8');
      assert.equal(actual, expected, `Golden mismatch in ${name}`);
    }
    checked += 1;
  } finally {
    fs.rmSync(tmpOut, { recursive: true, force: true });
  }
}

console.log(`${checked} golden case(s) ${update ? 'updated' : 'verified'}.`);
