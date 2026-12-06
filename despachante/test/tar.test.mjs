import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { tarDirectory } from '../tar.mjs';

// Reads back a ustar archive: every entry's full name, type, mode, size and
// contents, checking each header's checksum on the way.
function untar(buffer) {
  const entries = [];
  let at = 0;
  const field = (block, start, length) => {
    const raw = block.subarray(start, start + length);
    const end = raw.indexOf(0);
    return raw.subarray(0, end < 0 ? length : end).toString('utf8');
  };
  for (;;) {
    const block = buffer.subarray(at, at + 512);
    assert.equal(block.length, 512, 'the archive ends on a block');
    if (block.every((b) => b === 0)) break;
    const stored = parseInt(field(block, 148, 8).trim(), 8);
    let sum = 0;
    for (let i = 0; i < 512; i += 1) sum += i >= 148 && i < 156 ? 0x20 : block[i];
    assert.equal(stored, sum, 'checksum');
    assert.equal(field(block, 257, 6), 'ustar');
    const prefix = field(block, 345, 155);
    const name = field(block, 0, 100);
    const size = parseInt(field(block, 124, 12).trim(), 8);
    entries.push({
      name: prefix ? `${prefix}/${name}` : name,
      type: field(block, 156, 1),
      mode: parseInt(field(block, 100, 8).trim(), 8),
      size,
      data: buffer.subarray(at + 512, at + 512 + size).toString('utf8'),
    });
    at += 512 + Math.ceil(size / 512) * 512;
  }
  // Two zero blocks close it.
  assert.equal(buffer.length, at + 1024);
  return entries;
}

function context() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'contexto-'));
  fs.writeFileSync(path.join(dir, 'Dockerfile'), 'FROM scratch\n');
  fs.mkdirSync(path.join(dir, 'test'));
  fs.writeFileSync(path.join(dir, 'test', 'a.test.mjs'), 'x'.repeat(700));
  fs.writeFileSync(path.join(dir, 'lancador.mjs'), '#!/usr/bin/env node\n');
  fs.chmodSync(path.join(dir, 'lancador.mjs'), 0o755);
  return dir;
}

test('a directory becomes a ustar archive, in a fixed order, names from its root', () => {
  const dir = context();
  // A name over 100 bytes: it goes in the prefix field.
  const deep = path.join('fundo'.repeat(12), 'b'.repeat(60));
  fs.mkdirSync(path.join(dir, path.dirname(deep)), { recursive: true });
  fs.writeFileSync(path.join(dir, deep), 'lá no fundo');
  try {
    const entries = untar(tarDirectory(dir));
    assert.deepEqual(entries.map((e) => [e.name, e.type]), [
      ['Dockerfile', '0'],
      [`${'fundo'.repeat(12)}/`, '5'],
      [deep, '0'],
      ['lancador.mjs', '0'],
      ['test/', '5'],
      ['test/a.test.mjs', '0'],
    ]);
    const by = Object.fromEntries(entries.map((e) => [e.name, e]));
    assert.equal(by.Dockerfile.data, 'FROM scratch\n');
    assert.equal(by['test/a.test.mjs'].size, 700);
    assert.equal(by['test/a.test.mjs'].data, 'x'.repeat(700));
    assert.equal(by[deep].data, 'lá no fundo');
    assert.equal(by[deep].size, Buffer.byteLength('lá no fundo'));
    assert.equal(by['lancador.mjs'].mode & 0o777, 0o755);
    // The same directory, the same bytes.
    assert.deepEqual(tarDirectory(dir), tarDirectory(dir));
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('a name that fits no ustar header is refused, not cut', () => {
  const dir = context();
  fs.writeFileSync(path.join(dir, 'c'.repeat(120)), '');
  try {
    assert.throws(() => tarDirectory(dir), /too long/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('a .dockerignore is refused rather than ignored', () => {
  const dir = context();
  fs.writeFileSync(path.join(dir, '.dockerignore'), 'node_modules\n');
  try {
    assert.throws(() => tarDirectory(dir), /\.dockerignore/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});

test('anything but files and directories is refused', () => {
  const dir = context();
  fs.symlinkSync('Dockerfile', path.join(dir, 'atalho'));
  try {
    assert.throws(() => tarDirectory(dir), /atalho/);
  } finally { fs.rmSync(dir, { recursive: true, force: true }); }
});
