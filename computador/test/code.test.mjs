import assert from 'node:assert/strict';
import { once } from 'node:events';
import fs from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { run, UserError } from '../agent.mjs';
import { shellEnv } from '../lancador.mjs';
import * as shell from '../shell.mjs';

test('run_code refuses missing isolation, bad language, empty or excessive source', async (t) => {
  const saved = process.env.COMPUTADOR_SHELL_SOCK;
  delete process.env.COMPUTADOR_SHELL_SOCK;
  t.after(() => {
    if (saved !== undefined) process.env.COMPUTADOR_SHELL_SOCK = saved;
  });
  const req = { op: 'run_code', language: 'python', code: 'print(42)' };
  await assert.rejects(run(req), /isolated launcher/);
  for (const fields of [
    { language: 'other' }, { code: ' ' }, { code: 'á'.repeat(32769) },
    { code: 9 }, { command: 'echo test' }, { language: 'constructor' },
  ]) {
    await assert.rejects(run({ ...req, ...fields }), UserError);
  }
});

test('the service forwards code as data over the launcher socket', async (t) => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'supernova-code-sock-'));
  const sock = path.join(dir, 'launcher.sock');
  let received;
  const server = net.createServer({ allowHalfOpen: true }, (socket) => {
    let raw = '';
    socket.setEncoding('utf8');
    socket.on('data', chunk => { raw += chunk; });
    socket.on('end', () => {
      received = JSON.parse(raw);
      socket.end(JSON.stringify({ exit_code: 0, stdout: '42' }));
    });
  });
  const saved = process.env.COMPUTADOR_SHELL_SOCK;
  t.after(async () => {
    if (saved === undefined) delete process.env.COMPUTADOR_SHELL_SOCK;
    else process.env.COMPUTADOR_SHELL_SOCK = saved;
    server.close();
    await once(server, 'close');
    await fs.rmdir(dir);
  });
  server.listen(sock);
  await once(server, 'listening');
  process.env.COMPUTADOR_SHELL_SOCK = sock;
  const request = { op: 'run_code', language: 'python', code: 'print("olá")\n', timeout_s: 9 };
  assert.equal((await run({ ...request, cwd: '/ignored' })).stdout, '42');
  assert.deepEqual(received, request);
});

test('the launcher accepts only two interpreters, keeping input out of command arguments', async t => {
  const cwd = await fs.mkdtemp(path.join(os.tmpdir(), 'supernova-code-'));
  t.after(() => fs.rmdir(cwd));
  const env = shellEnv({});
  const execute = (language, code) => shell.runRequest({ op: 'run_code', language, code, timeout_s: 5 }, { cwd, env });
  const py = await execute('python', 'print("olá $HOME")\nprint(7 * 6)');
  assert.equal(py.exit_code, 0);
  assert.equal(py.stdout, 'olá $HOME\n42\n');
  const js = await execute('javascript', 'console.error("aviso"); console.log(7 * 6); process.exitCode = 3;');
  assert.equal(js.exit_code, 3);
  assert.equal(js.stdout, '42\n');
  assert.equal(js.stderr, 'aviso\n');
  assert.equal((await execute('unknown', '42')).exit_code, -1);
  assert.equal((await execute('python', ' ')).exit_code, -1);
});

test('long output retains the diagnostic at the end and caps both streams', async t => {
  const cwd = await fs.mkdtemp(path.join(os.tmpdir(), 'supernova-output-'));
  t.after(() => fs.rmdir(cwd));
  const result = await shell.runRequest({
    op: 'run_code', language: 'javascript', timeout_s: 5,
    code: 'const x = "início" + "á".repeat(90000) + "fim"; console.log(x); console.error(x);',
  }, { cwd, env: shellEnv({}) });
  assert.equal(result.exit_code, 0);
  assert.equal(result.truncated, true);
  for (const text of [result.stdout, result.stderr]) {
    assert.ok(text.startsWith('início'));
    assert.ok(text.endsWith('fim\n'));
    assert.ok(text.length <= shell.SHELL_LIMITS.outputChars);
  }
});

test('managed commands belong to one launcher and return bounded output', async () => {
  const jobs = shell.processManager();
  const options = { cwd: os.tmpdir(), env: { PATH: '/usr/bin:/bin' } };
  const start = jobs.request({ op: 'process_start', command: 'printf ola' }, options);
  assert.equal(start.status, 'running');
  const ask = { op: 'process_poll', process_id: start.process_id };
  assert.equal(shell.processManager().request(ask).status, 'unknown');
  await jobs.wait(start.process_id);
  assert.equal(jobs.request(ask).result.stdout, 'ola');
  assert.equal(jobs.request({ ...ask, op: 'process_stop' }).status, 'finished');
  assert.equal(jobs.request({ op: 'process_list' }).processes.length, 1);
  assert.equal(jobs.request({ op: 'process_stop', process_id: 1 }).status, 'unknown');
});

test('managed commands cannot run without the launcher', async (t) => {
  const saved = process.env.COMPUTADOR_SHELL_SOCK;
  delete process.env.COMPUTADOR_SHELL_SOCK;
  t.after(() => {
    if (saved !== undefined) process.env.COMPUTADOR_SHELL_SOCK = saved;
  });
  await assert.rejects(run({ op: 'process_start', command: 'printf ola' }), /isolated launcher/);
});

test('only jobs in the launcher can be stopped and the active set is bounded', async (t) => {
  const signal = t.mock.method(process, 'kill', () => true);
  const jobs = shell.processManager();
  const options = { cwd: os.tmpdir(), env: { PATH: '/usr/bin:/bin' } };
  const start = () => jobs.request({ op: 'process_start', command: 'printf ok' }, options);
  const ids = Array.from({ length: 4 }, () => start().process_id);
  assert.equal(start().status, 'busy');
  jobs.request({ op: 'process_stop', process_id: 'unknown' });
  assert.equal(signal.mock.callCount(), 0);
  assert.equal(jobs.request({ op: 'process_stop', process_id: ids[0] }).status, 'stopping');
  assert.equal(signal.mock.callCount(), 1);
  await Promise.all(ids.map(jobs.wait));
});
