// A build context for Docker, as a ustar archive, in plain Node: the
// dispatcher has no dependencies. Regular files and directories only, in a
// fixed order (names sorted byte by byte, each directory before what it
// holds), named from the context's root.
//
// .dockerignore is not supported: a context that has one is refused, so the
// archive never carries what someone meant to leave out. Nothing else is
// skipped.

import fs from 'node:fs';
import path from 'node:path';

const BLOCK = 512;
// The computer's context is a few hundred kilobytes; the archive is built
// in memory, in a container with 128 MB.
export const MAX_CONTEXT_BYTES = 64 * 1024 * 1024;

function octal(value, length) {
  // length - 1 octal digits, then NUL.
  const digits = value.toString(8);
  if (digits.length > length - 1) throw new Error(`tar: ${value} does not fit in ${length} bytes`);
  return digits.padStart(length - 1, '0') + '\0';
}

/// The name and prefix fields for a path: the name alone if it fits in 100
/// bytes, else split at a slash so the prefix fits in 155.
function splitName(name) {
  if (Buffer.byteLength(name) <= 100) return { name, prefix: '' };
  for (let at = name.indexOf('/'); at >= 0; at = name.indexOf('/', at + 1)) {
    const prefix = name.slice(0, at);
    const rest = name.slice(at + 1);
    if (Buffer.byteLength(prefix) > 155) break;
    if (rest !== '' && Buffer.byteLength(rest) <= 100) return { name: rest, prefix };
  }
  throw new Error(`tar: the name is too long for a ustar header: ${name}`);
}

function header({ name, mode, size, mtime, type }) {
  const block = Buffer.alloc(BLOCK);
  const split = splitName(name);
  block.write(split.name, 0, 100, 'utf8');
  block.write(octal(mode & 0o7777, 8), 100, 8, 'ascii');
  block.write(octal(0, 8), 108, 8, 'ascii');
  block.write(octal(0, 8), 116, 8, 'ascii');
  block.write(octal(size, 12), 124, 12, 'ascii');
  block.write(octal(mtime, 12), 136, 12, 'ascii');
  block.write(' '.repeat(8), 148, 8, 'ascii');
  block.write(type, 156, 1, 'ascii');
  block.write('ustar\0', 257, 6, 'ascii');
  block.write('00', 263, 2, 'ascii');
  block.write(split.prefix, 345, 155, 'utf8');
  let sum = 0;
  for (const byte of block) sum += byte;
  block.write(`${sum.toString(8).padStart(6, '0')}\0 `, 148, 8, 'ascii');
  return block;
}

/// The directory `root` as a ustar archive, ready for Docker's POST /build.
export function tarDirectory(root) {
  if (fs.existsSync(path.join(root, '.dockerignore'))) {
    throw new Error(`${root}/.dockerignore: the dispatcher does not support .dockerignore; remove it or teach the dispatcher`);
  }
  const parts = [];
  let total = 0;
  const add = (buffer) => {
    total += buffer.length;
    if (total > MAX_CONTEXT_BYTES) throw new Error(`the build context ${root} is over ${MAX_CONTEXT_BYTES} bytes`);
    parts.push(buffer);
  };
  const walk = (dir, relative) => {
    const names = fs.readdirSync(dir).sort((a, b) => Buffer.compare(Buffer.from(a), Buffer.from(b)));
    for (const entry of names) {
      const full = path.join(dir, entry);
      const name = relative ? `${relative}/${entry}` : entry;
      const stat = fs.lstatSync(full);
      const mtime = Math.floor(stat.mtimeMs / 1000);
      if (stat.isDirectory()) {
        add(header({ name: `${name}/`, mode: stat.mode, size: 0, mtime, type: '5' }));
        walk(full, name);
      } else if (stat.isFile()) {
        const data = fs.readFileSync(full);
        add(header({ name, mode: stat.mode, size: data.length, mtime, type: '0' }));
        add(data);
        const pad = (BLOCK - (data.length % BLOCK)) % BLOCK;
        if (pad) add(Buffer.alloc(pad));
      } else {
        throw new Error(`tar: ${name} is not a regular file or a directory`);
      }
    }
  };
  walk(root, '');
  add(Buffer.alloc(BLOCK * 2));
  return Buffer.concat(parts);
}
