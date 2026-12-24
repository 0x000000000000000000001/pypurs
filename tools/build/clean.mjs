// Remove build outputs and local compiler caches.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));
for (const rel of ['output', '.pypurs-cache', '.mu-cache', 'bin/pypurs.js', 'bin/pypurs-native']) {
  fs.rmSync(path.join(root, rel), { recursive: true, force: true });
}
console.log('Cleaned pypurs build artifacts.');
