// Running a shell command and collecting what it says, with a time limit
// that kills its whole process group. Used by the launcher (as user sh) and,
// outside the image, by the service itself.

import { randomUUID } from 'node:crypto';
import { spawn } from 'node:child_process';

export const SHELL_LIMITS = {
  outputChars: 20_000,
  sourceBytes: 64 * 1024,
  execDefaultS: 60,
  execMaxS: 300,
};

export function clip(text, max) {
  if (text.length <= max) return { text, truncated: false };
  return { text: text.slice(0, max), truncated: true };
}

const LIMITS = SHELL_LIMITS;

export function validCode(request) {
  const { language, code } = request;
  return (language === 'python' || language === 'javascript')
    && typeof code === 'string' && code.trim() !== '' && !code.includes('\0')
    && Buffer.byteLength(code, 'utf8') <= LIMITS.sourceBytes
    && !Object.hasOwn(request, 'command');
}

// Checked at both ends of the socket. Only the launcher supplies cwd, env
// and the uid/gid of sh. Source is never part of a command line.
export async function runRequest(request, options, jobs) {
  if (jobs && processOps.includes(request?.op)) return jobs.request(request, options);
  if (request?.op === 'run_code' && validCode(request)) {
    const [executable, args] = request.language === 'python'
      ? ['/usr/bin/python3', ['-B', '-']]
      : [process.execPath, ['--input-type=module', '-']];
    return runProcess(executable, args, request.code, request.timeout_s, options);
  }
  if (request && (!request.op || request.op === 'exec') &&
      typeof request.command === 'string' && !request.command.includes('\0')) {
    return runAs(request.command, request.timeout_s, options);
  }
  return { exit_code: -1, signal: null, timed_out: false, stdout: '', stderr: 'bad request', truncated: false };
}

// A diagnostic often comes at the end. Bound memory while the command
// runs, keeping both ends even if it writes many megabytes.
function capture(stream) {
  const max = LIMITS.outputChars;
  const note = '\n[…]\n';
  const head = Math.floor((max - note.length) / 2);
  const tail = max - head - note.length;
  let text = '';
  let truncated = false;
  stream.setEncoding('utf8');
  stream.on('data', chunk => {
    text += chunk;
    if (text.length > max) {
      truncated = true;
      text = text.slice(0, head) + note + text.slice(-tail);
    }
  });
  return () => ({ text, truncated });
}

export function runAs(command, timeoutS, options) {
  return runProcess('bash', ['-lc', command], null, timeoutS, options);
}

function runProcess(executable, args, input, timeoutS, { cwd, env, uid, gid }, job) {
  const limit = Math.min(Math.max(Number(timeoutS) || LIMITS.execDefaultS, 1), LIMITS.execMaxS);
  return new Promise((resolve) => {
    const child = spawn(executable, args, {
      cwd,
      env,
      uid,
      gid,
      detached: true,
      stdio: [input === null ? 'ignore' : 'pipe', 'pipe', 'pipe'],
    });
    const stdout = capture(child.stdout);
    const stderr = capture(child.stderr);
    if (input !== null) {
      // An interpreter can exit on a syntax error before consuming stdin.
      child.stdin.on('error', () => {});
      child.stdin.end(input, 'utf8');
    }
    let timedOut = false;
    const stop = () => {
      if (!child.pid || child.exitCode !== null || child.signalCode !== null) return false;
      try { return process.kill(-child.pid, 'SIGKILL'); } catch { return false; }
    };
    if (job) {
      job.stop = stop;
      job.snapshot = () => ({ stdout: stdout().text, stderr: stderr().text });
    }
    const timer = setTimeout(() => {
      timedOut = stop();
    }, limit * 1000);
    // Resolve when the command itself ends, not when every process that
    // inherited its output does: a server started in the background
    // (`nohup ... &`) keeps running and must not hold the answer.
    let settled = false;
    const finish = (code, signal) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      child.stdout.destroy();
      child.stderr.destroy();
      const out = stdout();
      const err = stderr();
      resolve({
        exit_code: code === null ? -1 : code,
        signal: signal || null,
        timed_out: timedOut,
        stdout: out.text,
        stderr: err.text,
        truncated: out.truncated || err.truncated,
      });
    };
    child.on('exit', (code, signal) => setTimeout(() => finish(code, signal), 100));
    child.on('close', (code, signal) => finish(code, signal));
    child.on('error', (e) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({ exit_code: -1, signal: null, timed_out: false, stdout: '', stderr: String(e.message), truncated: false });
    });
  });
}


export const processOps = ['process_start', 'process_list', 'process_poll', 'process_stop'];

// One registry per launcher. Never accept a PID or send a signal after exit.
export function processManager() {
  const jobs = new Map();
  function request({ op, process_id, command, timeout_s }, options) {
    if (op === 'process_list') {
      return { processes: Array.from(jobs, ([process_id, job]) => ({ process_id, status: job.status })) };
    }
    if (op === 'process_start') {
      if (typeof command !== 'string' || !command.trim() || command.includes('\0')
          || Buffer.byteLength(command) > LIMITS.sourceBytes) return { status: 'invalid' };
      const finished = [...jobs].filter(([, job]) => job.result);
      if (jobs.size - finished.length >= 4) return { status: 'busy' };
      if (jobs.size >= 16) jobs.delete(finished[0][0]);
      const id = randomUUID();
      const job = { status: 'running' };
      jobs.set(id, job);
      job.completion = runProcess('bash', ['-lc', command], null, timeout_s, options, job)
        .catch(() => ({ exit_code: -1, stderr: 'launcher failed' }))
        .then(result => {
          job.result = result;
          job.status = 'finished';
          delete job.stop;
          delete job.snapshot;
        });
      return { process_id: id, status: job.status };
    }
    const job = jobs.get(process_id);
    if (!job) return { status: 'unknown' };
    if (op === 'process_stop' && job.status === 'running' && job.stop?.()) job.status = 'stopping';
    return { process_id, status: job.status, result: job.result ?? job.snapshot?.() };
  }
  return { request, wait: id => jobs.get(id)?.completion };
}
