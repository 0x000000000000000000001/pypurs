#!/usr/bin/env node
/**
 * End-to-end test for `examples/task-list-api` across modular, `--bundle-only`,
 * and `--dev` builds on Python 3.12+.
 */
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { detectPythons, linkSpagoCache, PYPURS_BIN, ROOT } from '../../tools/test/spago-helper.mjs';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const py = detectPythons()[0].bin;

async function startServer(entry, dbPath) {
  return new Promise((resolve, reject) => {
    const child = spawn(py, ['-u', entry], {
      env: { ...process.env, PORT: '0', DB_PATH: dbPath },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stderr = '';
    child.stderr.on('data', (d) => {
      stderr += d.toString();
    });
    const timer = setTimeout(() => {
      child.kill('SIGKILL');
      reject(new Error(`Server timed out waiting for READY (${stderr})`));
    }, 10000);
    child.stdout.on('data', (d) => {
      const m = /READY:(\d+)/.exec(d.toString());
      if (m) {
        clearTimeout(timer);
        resolve({ child, port: Number(m[1]) });
      }
    });
    child.on('exit', (code) => {
      clearTimeout(timer);
      reject(new Error(`Server exited early (${code}): ${stderr}`));
    });
  });
}

async function exerciseCrud(baseUrl) {
  let r = await fetch(`${baseUrl}/health`);
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { ok: true });

  r = await fetch(`${baseUrl}/tasks`);
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), []);

  r = await fetch(`${baseUrl}/tasks`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ title: 'Ship pypurs v1.0.0' }),
  });
  assert.equal(r.status, 201);
  const created = await r.json();
  assert.equal(created.title, 'Ship pypurs v1.0.0');
  assert.equal(created.done, false);

  r = await fetch(`${baseUrl}/tasks/${created.id}`, { method: 'PATCH' });
  assert.equal(r.status, 200);
  const toggled = await r.json();
  assert.equal(toggled.done, true);

  r = await fetch(`${baseUrl}/tasks/${created.id}`, { method: 'DELETE' });
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { deleted: true });

  r = await fetch(`${baseUrl}/tasks`);
  assert.deepEqual(await r.json(), []);
}

async function runMode(label, args, entryRel) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), `pypurs-task-api-${label}-`));
  try {
    fs.cpSync(__dirname, tmp, {
      recursive: true,
      filter: (src) => !src.includes('output') && !src.includes('.spago'),
    });
    // Rewrite relative extraPackages paths to absolute paths.
    const spagoPath = path.join(tmp, 'spago.yaml');
    const spago = fs
      .readFileSync(spagoPath, 'utf8')
      .replaceAll('../../../pypurs-', `${path.resolve(ROOT, '..')}/pypurs-`);
    fs.writeFileSync(spagoPath, spago);
    linkSpagoCache(tmp);
    execFileSync('npx', ['spago', 'fetch'], {
      cwd: tmp,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(ROOT, 'node_modules/.bin')}:${process.env.PATH}` },
    });
    execFileSync(PYPURS_BIN, ['--spago', '--main', 'Main', ...args], {
      cwd: tmp,
      stdio: 'pipe',
    });
    const dbPath = path.join(tmp, 'tasks.sqlite');
    const { child, port } = await startServer(path.join(tmp, entryRel), dbPath);
    try {
      await exerciseCrud(`http://127.0.0.1:${port}`);
    } finally {
      child.kill('SIGTERM');
      await new Promise((res) => child.on('exit', res));
    }
    console.log(`  PASS  task-list-api [${label}] on ${py} (port ${port})`);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
}

await runMode('modular', [], 'output/Main/main.py');
await runMode('bundle-only', ['--bundle-only'], 'output/Main/main.bundle.py');
await runMode('dev', ['--dev'], 'output/Main/main.py');
console.log('All task-list-api modes passed!');
