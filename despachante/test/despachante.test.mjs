import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import {
  createServer, computers, computerSpec, computerTokenFor, personOf, listenAddresses, pinImage,
  configFromEnv, bridgeName, resolvConfSource, UserError, LIMITS, LABEL, imageBuilder, bootImage,
} from '../despachante.mjs';
import { docker } from '../docker.mjs';

const ANA = 'a'.repeat(16);
const BIA = 'b'.repeat(16);
const people = ['1', '2', '3', '4', '5'].map((c) => c.repeat(16));

// A fake Docker Engine on a Unix socket: containers, volumes, networks and
// images in memory, every request recorded. POST /build records the
// archive and answers Docker's JSON-lines stream: the new image's id, or
// state.buildError; state.holdBuilds() keeps the answer until released.
async function fakeDocker() {
  if (saida) saida.close();
  saida = await fakeSaida();
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'docker-'));
  const socketPath = path.join(dir, 'docker.sock');
  const state = {
    containers: new Map(), volumes: new Map(), networks: new Map(), requests: [],
    images: new Map([['supernova-computador:latest', 'sha256:abc']]),
    builds: [], buildError: null, held: false, buildForgets: false,
  };
  const releases = [];
  state.holdBuilds = () => { state.held = true; };
  state.releaseBuilds = () => { state.held = false; releases.splice(0).forEach((r) => r()); };
  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', async () => {
      const raw = Buffer.concat(chunks);
      const json = (req.headers['content-type'] || '').startsWith('application/json');
      const text = json ? raw.toString('utf8') : '';
      const body = text ? JSON.parse(text) : null;
      state.requests.push({ method: req.method, url: req.url, body });
      const reply = (status, json) => {
        res.writeHead(status, { 'content-type': 'application/json' });
        res.end(json === undefined ? '' : JSON.stringify(json));
      };
      const url = new URL(req.url, 'http://docker');
      let m;
      if (req.method === 'POST' && url.pathname === '/build') {
        state.builds.push({ url: req.url, type: req.headers['content-type'], tar: raw });
        if (state.held) await new Promise((r) => releases.push(r));
        res.writeHead(200, { 'content-type': 'application/json' });
        res.write(`${JSON.stringify({ stream: 'Step 1/2 : FROM playwright\n' })}\r\n`);
        if (state.buildError) {
          res.write(JSON.stringify({ errorDetail: { message: state.buildError }, error: state.buildError }));
          return res.end('\r\n');
        }
        const id = `sha256:built${state.builds.length}`;
        if (!state.buildForgets) state.images.set(url.searchParams.get('t'), id);
        res.write(`${JSON.stringify({ aux: { ID: id } })}\r\n`);
        return res.end(`${JSON.stringify({ stream: `Successfully built ${id.slice(7, 19)}\n` })}\n`);
      }
      if (req.method === 'POST' && url.pathname === '/containers/create') {
        const name = url.searchParams.get('name');
        if (![...state.images.values()].includes(body.Image)) {
          return reply(404, { message: `No such image: ${body.Image}` });
        }
        if (state.containers.has(name)) return reply(409, { message: 'conflict' });
        state.containers.set(name, { spec: body, running: false });
        return reply(201, { Id: name });
      }
      if (req.method === 'POST' && (url.pathname === '/volumes/create' || url.pathname === '/networks/create')) {
        const store = url.pathname.startsWith('/volumes') ? state.volumes : state.networks;
        if (store.has(body.Name)) {
          return url.pathname.startsWith('/networks') ? reply(409, {}) : reply(201, { Name: body.Name });
        }
        const n = store.size + 20;
        store.set(body.Name, {
          Labels: body.Labels || {}, Options: body.Options || {}, Internal: !!body.Internal,
          subnet: `172.${n}.0.0/16`, members: new Map(),
        });
        return reply(201, { Name: body.Name });
      }
      if ((m = url.pathname.match(/^\/networks\/([^/]+)\/(connect|disconnect)$/))) {
        const n = state.networks.get(m[1]);
        if (!n) return reply(404, {});
        if (m[2] === 'connect') {
          if (n.members.has(body.Container)) return reply(403, {});
          n.members.set(body.Container, body.EndpointConfig && body.EndpointConfig.IPAMConfig && body.EndpointConfig.IPAMConfig.IPv4Address);
        } else n.members.delete(body.Container);
        return reply(200);
      }
      if ((m = url.pathname.match(/^\/(volumes|networks)\/([^/]+)$/))) {
        const store = m[1] === 'volumes' ? state.volumes : state.networks;
        if (req.method === 'GET') {
          if (!store.has(m[2])) return reply(404, {});
          const found = store.get(m[2]);
          return reply(200, { Name: m[2], Labels: found.Labels, IPAM: { Config: [{ Subnet: found.subnet }] } });
        }
        if (req.method === 'DELETE') return reply(store.delete(m[2]) ? 204 : 404, {});
      }
      if ((m = url.pathname.match(/^\/containers\/([^/]+)\/json$/))) {
        if (m[1] === 'eu') {
          return reply(200, { Mounts: [{ Destination: '/etc/computador/resolv.conf', Source: '/srv/supernova/computador/resolv.conf' }], NetworkSettings: { Networks: {
            [`computador-${ANA}`]: { IPAddress: '172.30.0.2' },
            supernova_computador: { IPAddress: '172.29.0.2' },
            supernova_default: { IPAddress: '172.18.0.5' },
          } } });
        }
        const c = state.containers.get(m[1]);
        if (!c) return reply(404, { message: 'no such container' });
        return reply(200, { Config: { Labels: c.spec.Labels }, State: { Running: c.running } });
      }
      if ((m = url.pathname.match(/^\/containers\/([^/]+)\/(start|stop)$/))) {
        const c = state.containers.get(m[1]);
        if (!c) return reply(404, {});
        const on = m[2] === 'start';
        if (c.running === on) return reply(304);
        c.running = on;
        return reply(204);
      }
      if (req.method === 'DELETE' && (m = url.pathname.match(/^\/containers\/([^/]+)$/))) {
        return reply(state.containers.delete(m[1]) ? 204 : 404, {});
      }
      if (url.pathname === '/containers/json') {
        const filters = JSON.parse(url.searchParams.get('filters') || '{}');
        const list = [...state.containers.entries()]
          .filter(([, c]) => c.spec.Labels && c.spec.Labels[LABEL] === '1')
          .filter(([, c]) => !(filters.status || []).includes('running') || c.running)
          .map(([name, c]) => ({ Names: [`/${name}`], Labels: c.spec.Labels, State: c.running ? 'running' : 'exited' }));
        return reply(200, list);
      }
      if ((m = url.pathname.match(/^\/images\/(.+)\/json$/))) {
        const id = state.images.get(decodeURIComponent(m[1]));
        if (id) return reply(200, { Id: id });
        return reply(404, { message: 'no such image' });
      }
      reply(404, { message: `unknown ${req.method} ${req.url}` });
    });
  });
  server.listen(socketPath);
  await once(server, 'listening');
  return { socketPath, state, close: () => server.close() };
}

// Fake computers: one HTTP service per person, answering /health and
// echoing calls.
async function fakeComputers() {
  const servers = new Map();
  const calls = [];
  const release = [];
  let hold = false;
  async function urlFor(person) {
    if (!servers.has(person)) {
      const server = http.createServer((req, res) => {
        const chunks = [];
        req.on('data', (c) => chunks.push(c));
        req.on('end', async () => {
          if (req.url === '/health') { res.end('{"ok":true}'); return; }
          calls.push({ person, url: req.url, auth: req.headers.authorization, body: Buffer.concat(chunks).toString('utf8') });
          if (hold) await new Promise((r) => release.push(r));
          res.writeHead(200, { 'content-type': 'application/json' });
          const body = calls[calls.length - 1].body;
          if (body.includes('tela_abrir')) return res.end(JSON.stringify({ ok: true, senha: 'senha123', aberta: true }));
          res.end(JSON.stringify({ ok: true, pessoa: person }));
        });
      });
      server.listen(0, '127.0.0.1');
      await once(server, 'listening');
      servers.set(person, server);
    }
    return `http://127.0.0.1:${servers.get(person).address().port}`;
  }
  for (const p of [ANA, BIA, ...people]) await urlFor(p);
  return {
    url: (person) => `http://127.0.0.1:${servers.get(person).address().port}`,
    calls,
    holdCalls: () => { hold = true; },
    releaseCalls: () => { hold = false; release.splice(0).forEach((r) => r()); },
    close: () => servers.forEach((s) => s.close()),
  };
}

// A fake proxy admin door: what the dispatcher told it.
async function fakeSaida() {
  const told = new Map();
  const calls = [];
  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      calls.push({ method: req.method, url: req.url, auth: req.headers.authorization });
      const person = req.url.split('/').pop();
      if (req.method === 'PUT') told.set(person, JSON.parse(Buffer.concat(chunks).toString('utf8')));
      if (req.method === 'DELETE') told.delete(person);
      res.end('{"ok":true}');
    });
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return { url: `http://127.0.0.1:${server.address().port}`, told, calls, close: () => server.close() };
}

let saida;
after(() => { if (saida) saida.close(); });

function setup(fake, pcs, extra = {}) {
  let now = 1_000_000;
  const cfg = {
    token: 'segredo',
    computerToken: 'do-computador',
    image: 'sha256:abc',
    imageName: 'supernova-computador:latest',
    context: '',
    runtime: 'runsc',
    docker: docker(fake.socketPath),
    computerUrl: pcs.url,
    self: 'eu',
    clock: () => now,
    saida: { container: 'saida', admin: saida.url, token: 'adm', master: 'mestre' },
    pollMs: 5,
    waitMs: 300,
    ...extra,
  };
  return { cfg, advance: (ms) => { now += ms; } };
}

async function serve(cfg, machines) {
  const server = createServer(cfg, machines);
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (method, url, body, headers = {}) => {
    const res = await fetch(base + url, {
      method,
      headers: { authorization: 'Bearer segredo', 'content-type': 'application/json', ...headers },
      body: body === undefined ? undefined : (typeof body === 'string' ? body : JSON.stringify(body)),
    });
    return { status: res.status, body: await res.json() };
  };
  return { call, close: () => server.close() };
}

test('a person hash and nothing else', () => {
  assert.equal(personOf({ pessoa: ANA }), ANA);
  for (const bad of [
    {}, { pessoa: 'ana' }, { pessoa: ANA.toUpperCase() }, { pessoa: ANA + 'a' },
    { pessoa: '../etc/passwd/xx' }, { pessoa: ANA, imagem: 'alpine' },
    { pessoa: ANA, runtime: 'runc' }, [ANA], null, { pessoa: 7 },
  ]) {
    assert.throws(() => personOf(bad), UserError, JSON.stringify(bad));
  }
});

test('a computer is made with the fixed parameters only, on its own network', () => {
  const spec = computerSpec({
    image: 'sha256:abc', computerToken: 't', runtime: 'runsc', resolvConf: '/srv/r.conf',
    saida: { master: 'mestre' }, saidaAddress: '172.20.0.2',
  }, ANA);
  assert.equal(spec.Image, 'sha256:abc');
  assert.equal(spec.HostConfig.Runtime, 'runsc');
  assert.equal(spec.HostConfig.Memory, 1536 * 1024 * 1024);
  assert.deepEqual(spec.HostConfig.CapDrop, ['ALL']);
  assert.deepEqual(spec.HostConfig.SecurityOpt, ['no-new-privileges:true']);
  assert.equal(spec.HostConfig.NetworkMode, `computador-${ANA}`);
  // The person's volume, and the resolver list, read-only. Nothing else of
  // the host.
  assert.deepEqual(spec.HostConfig.Mounts, [
    { Type: 'volume', Source: `computador-${ANA}`, Target: '/home/pwuser' },
    { Type: 'bind', Source: '/srv/r.conf', Target: '/etc/resolv.conf', ReadOnly: true },
  ]);
  assert.equal(spec.HostConfig.Binds, undefined);
  assert.equal(spec.HostConfig.Privileged, undefined);
  assert.equal(spec.Labels[LABEL], '1');
  // The computer gets its own token, never the master one.
  assert.ok(spec.Env.includes(`COMPUTADOR_TOKEN=${computerTokenFor('t', ANA)}`));
  assert.ok(!spec.Env.includes('COMPUTADOR_TOKEN=t'));
  assert.ok(bridgeName(ANA).length <= 15);
  assert.ok(bridgeName(ANA).startsWith('brc-'));
});

test('two people, two computers, two volumes, two networks (K-I4)', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    assert.deepEqual((await api.call('POST', `/v1/pessoas/${ANA}/run`, { op: 'exec' })).body, { ok: true, pessoa: ANA });
    assert.deepEqual((await api.call('POST', `/v1/pessoas/${BIA}/mcp`, { acao: 'abrir' })).body, { ok: true, pessoa: BIA });
    assert.deepEqual(pcs.calls.map((c) => [c.person, c.url]), [[ANA, '/v1/run'], [BIA, '/v1/mcp']]);
    // Each computer's own token, which Supernova does not have: a computer
    // that leaks its token opens no other computer.
    const tokenOf = (person) => computerTokenFor('do-computador', person);
    assert.ok(pcs.calls.every((c) => c.auth === `Bearer ${tokenOf(c.person)}`));
    assert.notEqual(tokenOf(ANA), tokenOf(BIA));
    assert.ok(!pcs.calls.some((c) => c.auth === 'Bearer do-computador'));
    // The proxy knows whose address is whose.
    assert.deepEqual([...saida.told.keys()].sort(), [ANA, BIA]);
    const ana = fake.state.containers.get(`computador-${ANA}`).spec;
    const proxyAt = saida.told.get(ANA).endereco;
    assert.ok(ana.Env.includes(`SAIDA_URL=http://${proxyAt}:3128`));
    assert.ok(ana.Env.includes(`SAIDA_USUARIO=${ANA}`));
    assert.ok(ana.Env.some((e) => e.startsWith('SAIDA_SENHA=') && e.length > 30));
    assert.deepEqual(ana.HostConfig.CapAdd, ['CHOWN', 'SETUID', 'SETGID', 'KILL']);
    assert.ok(saida.calls.every((c) => c.auth === 'Bearer adm'));
    assert.deepEqual([...fake.state.volumes.keys()].sort(), [`computador-${ANA}`, `computador-${BIA}`]);
    assert.deepEqual([...fake.state.networks.keys()].sort(), [`computador-${ANA}`, `computador-${BIA}`]);
    for (const [name, n] of fake.state.networks) {
      // Each network: internal (no way out but the proxy), with the proxy
      // at .2 and the dispatcher at .3; nothing else joined.
      assert.equal(n.Internal, true);
      const base = n.subnet.split('.').slice(0, 2).join('.');
      assert.deepEqual([...n.members.entries()], [['saida', `${base}.0.2`], ['eu', `${base}.0.3`]]);
      assert.equal(n.Labels[LABEL], '1');
      assert.ok(n.Options['com.docker.network.bridge.name'].startsWith('brc-'), name);
      const owner = name.slice('computador-'.length);
      assert.equal(fake.state.containers.get(`computador-${owner}`).spec.HostConfig.NetworkMode, name);
      const network = `/networks/${name}`;
      assert.deepEqual({
        inspections: fake.state.requests.filter((r) => r.method === 'GET' && r.url === network).length,
        connections: fake.state.requests.filter((r) => r.method === 'POST' && r.url === `${network}/connect`).length,
        registrations: saida.calls.filter((r) => r.method === 'PUT' && r.url === `/v1/pessoas/${owner}`).length,
      }, { inspections: 1, connections: 2, registrations: 1 });
    }
    // A second call does not make anything new.
    await api.call('POST', `/v1/pessoas/${ANA}/run`, { op: 'exec' });
    assert.equal(fake.state.requests.filter((r) => r.url.startsWith('/containers/create')).length, 2);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('calls at once for one person start one computer', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    const answers = await Promise.all([1, 2, 3].map(() => api.call('POST', `/v1/pessoas/${ANA}/run`, {})));
    assert.ok(answers.every((a) => a.status === 200));
    assert.equal(fake.state.requests.filter((r) => r.url.startsWith('/containers/create')).length, 1);
    assert.equal(fake.state.requests.filter((r) => r.url.endsWith('/start')).length, 1);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('idle 15 minutes, turned off; the next call turns it on again with its files', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg, advance } = setup(fake, pcs);
  const machines = computers(cfg);
  const api = await serve(cfg, machines);
  try {
    await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    advance(LIMITS.idleMs - 1000);
    assert.deepEqual(await machines.reap(), []);
    advance(1000);
    assert.deepEqual(await machines.reap(), [ANA]);
    assert.equal(fake.state.containers.get(`computador-${ANA}`).running, false);
    // Same container, same volume: the files are where they were.
    await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.equal(fake.state.containers.get(`computador-${ANA}`).running, true);
    assert.equal(fake.state.requests.filter((r) => r.url.startsWith('/containers/create')).length, 1);
    assert.ok(fake.state.volumes.has(`computador-${ANA}`));
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('a computer with a call in flight is never turned off', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg, advance } = setup(fake, pcs);
  const machines = computers(cfg);
  const api = await serve(cfg, machines);
  try {
    pcs.holdCalls();
    const pending = api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    while (pcs.calls.length === 0) await new Promise((r) => setTimeout(r, 5));
    advance(LIMITS.idleMs * 2);
    assert.deepEqual(await machines.reap(), []);
    pcs.releaseCalls();
    assert.equal((await pending).status, 200);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('four on: a fifth takes the place of one idle, or waits for a place', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg, advance } = setup(fake, pcs);
  const machines = computers(cfg);
  const api = await serve(cfg, machines);
  try {
    for (const p of people.slice(0, 4)) await api.call('POST', `/v1/pessoas/${p}/run`, {});
    assert.equal(machines.live.size, 4);

    // All four busy: the fifth waits, then gives up (503).
    pcs.holdCalls();
    const busy = people.slice(0, 4).map((p) => api.call('POST', `/v1/pessoas/${p}/run`, {}));
    while (pcs.calls.length < 8) await new Promise((r) => setTimeout(r, 5));
    const fifth = await api.call('POST', `/v1/pessoas/${people[4]}/run`, {});
    assert.equal(fifth.status, 503);
    // Who gave up left the queue.
    assert.equal(machines.waiting.length, 0);
    pcs.releaseCalls();
    await Promise.all(busy);

    // Recently used: still no place (a minute of grace).
    assert.equal((await api.call('POST', `/v1/pessoas/${people[4]}/run`, {})).status, 503);

    // One idle a while: the fifth takes its place; that one is off.
    advance(LIMITS.evictAfterMs);
    await api.call('POST', `/v1/pessoas/${people[1]}/run`, {});
    const answer = await api.call('POST', `/v1/pessoas/${people[4]}/run`, {});
    assert.equal(answer.status, 200);
    assert.equal(machines.live.size, 4);
    assert.equal(machines.live.has(people[4]), true);
    assert.equal(machines.live.has(people[1]), true);
    const off = people.slice(0, 4).filter((p) => !machines.live.has(p));
    assert.equal(off.length, 1);
    assert.equal(fake.state.containers.get(`computador-${off[0]}`).running, false);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('a fifth waiting gets the place as soon as one is turned off', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs, { waitMs: 5000 });
  const machines = computers(cfg);
  const api = await serve(cfg, machines);
  try {
    for (const p of people.slice(0, 4)) await api.call('POST', `/v1/pessoas/${p}/run`, {});
    const fifth = api.call('POST', `/v1/pessoas/${people[4]}/run`, {});
    await new Promise((r) => setTimeout(r, 50));
    await api.call('POST', '/v1/desligar', { pessoa: people[0] });
    assert.equal((await fifth).status, 200);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('delete: container, volume and network go; the others stay', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    await api.call('POST', `/v1/pessoas/${BIA}/run`, {});
    assert.deepEqual((await api.call('POST', '/v1/apagar', { pessoa: ANA })).body, { ok: true, pessoa: ANA, apagado: true });
    assert.equal(fake.state.containers.has(`computador-${ANA}`), false);
    assert.equal(fake.state.volumes.has(`computador-${ANA}`), false);
    assert.equal(fake.state.networks.has(`computador-${ANA}`), false);
    assert.equal(saida.told.has(ANA), false);
    assert.equal(fake.state.containers.has(`computador-${BIA}`), true);
    assert.equal((await api.call('POST', '/v1/apagar', { pessoa: ANA })).status, 200);
    const estado = (await api.call('GET', '/v1/estado')).body;
    assert.deepEqual(estado.computadores.map((c) => c.pessoa), [BIA]);
    assert.equal(estado.vagas, 3);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('the API refuses extra parameters, bad names, no token and browsers', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    assert.equal((await api.call('POST', '/v1/ligar', { pessoa: ANA, imagem: 'alpine' })).status, 400);
    assert.equal((await api.call('POST', '/v1/ligar', { pessoa: 'ana' })).status, 400);
    assert.equal((await api.call('POST', '/v1/ligar', 'not json')).status, 400);
    assert.equal((await api.call('POST', '/v1/pessoas/ana/run', {})).status, 400);
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/../../x`, {})).status, 404);
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/run`, {}, { authorization: 'Bearer do-computador' })).status, 401);
    assert.equal((await api.call('POST', '/v1/ligar', { pessoa: ANA }, { origin: 'https://evil.example' })).status, 403);
    assert.equal((await api.call('POST', '/v1/run', {})).status, 404);
    assert.equal((await api.call('GET', '/v1/ligar')).status, 405);
    assert.equal(fake.state.requests.length, 0);
    assert.equal(pcs.calls.length, 0);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('an empty token refuses everything', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs, { token: '' });
  const api = await serve(cfg);
  try {
    assert.equal((await api.call('GET', '/v1/estado', undefined, { authorization: 'Bearer ' })).status, 401);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('what has the name but is not ours is never touched', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    fake.state.containers.set(`computador-${ANA}`, { spec: { Labels: {} }, running: true });
    assert.equal((await api.call('POST', '/v1/apagar', { pessoa: ANA })).status, 502);
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/run`, {})).status, 502);
    assert.equal(fake.state.containers.has(`computador-${ANA}`), true);
    fake.state.volumes.set(`computador-${BIA}`, { Labels: {}, members: new Set() });
    assert.equal((await api.call('POST', '/v1/apagar', { pessoa: BIA })).status, 502);
    assert.equal(fake.state.volumes.has(`computador-${BIA}`), true);
    assert.equal(fake.state.requests.some((r) => r.method === 'DELETE'), false);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('at boot, running computers are adopted and their networks joined', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  try {
    const first = computers(cfg);
    await first.ligar(ANA);
    fake.state.networks.get(`computador-${ANA}`).members.clear();
    saida.told.clear();
    const after = computers(cfg);
    await after.adopt();
    assert.equal(after.live.has(ANA), true);
    assert.equal(saida.told.has(ANA), true);
    assert.deepEqual([...fake.state.networks.get(`computador-${ANA}`).members.keys()], ['saida', 'eu']);
    // Not used since the restart: it may give its place at once, so more
    // than four on after a restart never blocks the queue.
    for (const p of people.slice(0, 3)) await after.ligar(p);
    await after.ligar(people[3]);
    assert.equal(after.live.has(ANA), false);
    assert.equal(after.live.size, 4);
  } finally { pcs.close(); fake.close(); }
});

// Homologação, 27/11/2026: the dispatcher restarted, adopted a running
// computer, and its container was removed by hand. The next call must make
// the computer again, not fail with "did not answer" forever.
test('a computer whose container is gone is made again on the next call', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  try {
    const first = computers(cfg);
    await first.ligar(ANA);
    const after = computers(cfg);
    await after.adopt();
    fake.state.containers.delete(`computador-${ANA}`);
    let calls = 0;
    const answer = await after.use(ANA, async () => {
      calls += 1;
      if (calls === 1) throw new Error('the computer did not answer');
      return 'ok';
    });
    assert.equal(answer, 'ok');
    assert.equal(calls, 2);
    assert.equal(fake.state.containers.has(`computador-${ANA}`), true);
    // A failure with the container there is a real failure: no retry.
    await assert.rejects(after.use(ANA, async () => { throw new Error('boom'); }), /boom/);
  } finally { pcs.close(); fake.close(); }
});

test('it listens only off the computers\' networks', async () => {
  const fake = await fakeDocker();
  try {
    assert.deepEqual(await listenAddresses({ docker: docker(fake.socketPath), self: 'eu' }), ['172.18.0.5']);
  } finally { fake.close(); }
});

test('the computers\' resolv.conf is found where compose mounts it', async () => {
  const fake = await fakeDocker();
  try {
    assert.equal(await resolvConfSource({ docker: docker(fake.socketPath), self: 'eu' }), '/srv/supernova/computador/resolv.conf');
  } finally { fake.close(); }
});

test('the image is pinned by id at boot', async () => {
  const fake = await fakeDocker();
  try {
    assert.equal(await pinImage(docker(fake.socketPath), 'supernova-computador:latest'), 'sha256:abc');
    await assert.rejects(pinImage(docker(fake.socketPath), 'alpine'));
  } finally { fake.close(); }
});

test('the person\'s sites reach the proxy, plain hosts only', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    // Before the computer is on, kept for when it is.
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/sites`, { sites: ['Exemplo.com'] })).status, 200);
    assert.equal(saida.told.has(ANA), false);
    await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.deepEqual(saida.told.get(ANA).sites, ['exemplo.com']);
    await api.call('POST', `/v1/pessoas/${ANA}/sites`, { sites: ['exemplo.com', 'outro.org'] });
    assert.deepEqual(saida.told.get(ANA).sites, ['exemplo.com', 'outro.org']);
    for (const bad of [{ sites: ['10.0.0.1'] }, { sites: ['http://a.com'] }, { sites: 'a.com' }, { sites: [], x: 1 }]) {
      assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/sites`, bad)).status, 400, JSON.stringify(bad));
    }
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('configuration: tokens and image are required', () => {
  const env = {
    DESPACHANTE_TOKEN: 'a', COMPUTADOR_TOKEN: 'b', DESPACHANTE_IMAGEM: 'img',
    SAIDA_TOKEN: 'c', SAIDA_CREDENCIAL: 'd',
  };
  const cfg = configFromEnv(env);
  assert.equal(cfg.runtime, 'runsc');
  assert.equal(cfg.computerUrl(ANA), `http://computador-${ANA}:7070`);
  for (const key of Object.keys(env)) {
    assert.throws(() => configFromEnv({ ...env, [key]: ' ' }), new RegExp(key));
  }
});

test("a screen: opened in the person's computer, held on while open, closed on request", async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg, advance } = setup(fake, pcs, { screenBase: 'https://tela.exemplo.org/' });
  const machines = computers(cfg);
  const api = await serve(cfg, machines);
  try {
    const opened = await api.call('POST', `/v1/pessoas/${ANA}/tela`);
    assert.equal(opened.status, 200);
    assert.match(opened.body.url, /^https:\/\/tela\.exemplo\.org\/tela\/[A-Za-z0-9_-]{32}\/$/);
    assert.equal(opened.body.expira_ms, 15 * 60_000);
    // The password stays in the dispatcher.
    assert.equal(JSON.stringify(opened.body).includes('senha123'), false);
    // An open screen keeps the computer on.
    advance(LIMITS.idleMs * 2);
    assert.deepEqual(await machines.reap(), []);
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/tela/fechar`)).status, 200);
    await new Promise((r) => setTimeout(r, 50));
    assert.ok(pcs.calls.some((c) => c.person === ANA && c.body.includes('tela_fechar')));
    advance(LIMITS.idleMs);
    assert.deepEqual(await machines.reap(), [ANA]);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('no public address for screens: no screen', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/tela`)).status, 503);
  } finally { api.close(); pcs.close(); fake.close(); }
});

// PRD-W, W14: the installer sets the places from the host's memory.
test('places come from DESPACHANTE_VAGAS, 1 to 4; 4 without it', () => {
  const env = {
    DESPACHANTE_TOKEN: 'a', COMPUTADOR_TOKEN: 'b', DESPACHANTE_IMAGEM: 'img',
    SAIDA_TOKEN: 'c', SAIDA_CREDENCIAL: 'd',
  };
  assert.equal(configFromEnv(env).maxOn, LIMITS.maxOn);
  assert.equal(configFromEnv({ ...env, DESPACHANTE_VAGAS: '2' }).maxOn, 2);
  for (const bad of ['0', '5', 'x', '2.5', '-1']) {
    assert.throws(() => configFromEnv({ ...env, DESPACHANTE_VAGAS: bad }), /DESPACHANTE_VAGAS/);
  }
});

test('with two places, the third person waits and the state says so', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs, { maxOn: 2, waitMs: 50 });
  const api = await serve(cfg);
  try {
    await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.equal((await api.call('GET', '/v1/estado')).body.vagas, 1);
    await api.call('POST', `/v1/pessoas/${BIA}/run`, {});
    assert.equal((await api.call('GET', '/v1/estado')).body.vagas, 0);
    // Both busy a moment ago: no one to evict, so the third gets no place.
    const third = await api.call('POST', `/v1/pessoas/${people[0]}/run`, {});
    assert.equal(third.status, 503);
  } finally { api.close(); pcs.close(); fake.close(); }
});

// PRD-W, section 3.1: without a domain, the screens go through Cloudflare's
// temporary tunnel; its address is known only once cloudflared is up, so
// the dispatcher asks cloudflared's metrics server for it.
async function fakeQuickTunnel(hostname) {
  const server = http.createServer((req, res) => {
    if (req.url !== '/quicktunnel') { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ hostname }));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return { url: `http://127.0.0.1:${server.address().port}/quicktunnel`, close: () => server.close() };
}

test('the temporary tunnel: the link uses the address cloudflared has now', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const quick = await fakeQuickTunnel('nome-de-teste.trycloudflare.com');
  const { cfg } = setup(fake, pcs, { screenQuick: quick.url });
  const api = await serve(cfg);
  try {
    const opened = await api.call('POST', `/v1/pessoas/${ANA}/tela`);
    assert.equal(opened.status, 200);
    assert.match(opened.body.url, /^https:\/\/nome-de-teste\.trycloudflare\.com\/tela\/[A-Za-z0-9_-]{32}\/$/);
  } finally { api.close(); pcs.close(); fake.close(); quick.close(); }
});

test('the temporary tunnel not up, or with a strange address: no screen', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const odd = await fakeQuickTunnel('evil.example.org');
  try {
    for (const screenQuick of ['http://127.0.0.1:1/quicktunnel', odd.url]) {
      const { cfg } = setup(fake, pcs, { screenQuick });
      const api = await serve(cfg);
      try {
        assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/tela`)).status, 503);
      } finally { api.close(); }
    }
  } finally { pcs.close(); fake.close(); odd.close(); }
});

test('DESPACHANTE_TELA_TEMPORARIA turns on the temporary tunnel', () => {
  const env = {
    DESPACHANTE_TOKEN: 'a', COMPUTADOR_TOKEN: 'b', DESPACHANTE_IMAGEM: 'img',
    SAIDA_TOKEN: 'c', SAIDA_CREDENCIAL: 'd',
    DESPACHANTE_TELA_TEMPORARIA: 'http://cloudflared:2000/quicktunnel',
  };
  assert.equal(configFromEnv(env).screenQuick, 'http://cloudflared:2000/quicktunnel');
});

// Incident, 06/12/2026: `docker system prune -a` deleted the computer image,
// which no container was using; every create then failed with "No such
// image" (502 to Supernova) until the image was built and the dispatcher
// restarted by hand. Now the dispatcher builds it again from the context.
function buildContext() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'contexto-'));
  fs.writeFileSync(path.join(dir, 'Dockerfile'), 'FROM scratch\n');
  return dir;
}

const creates = (fake, person) => fake.state.requests.filter((r) => r.url === `/containers/create?name=computador-${person}`);

test('DESPACHANTE_CONTEXTO is where the computer image is built from; empty, it is not', () => {
  const env = {
    DESPACHANTE_TOKEN: 'a', COMPUTADOR_TOKEN: 'b', DESPACHANTE_IMAGEM: 'img',
    SAIDA_TOKEN: 'c', SAIDA_CREDENCIAL: 'd',
  };
  assert.equal(configFromEnv(env).context, '');
  assert.equal(configFromEnv({ ...env, DESPACHANTE_CONTEXTO: ' /contexto/computador ' }).context, '/contexto/computador');
});

test('at boot, no image and a context: it is built and its id pinned', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const context = buildContext();
  try {
    fake.state.images.clear();
    const { cfg } = setup(fake, pcs, { image: undefined, context });
    assert.equal(await bootImage(cfg, imageBuilder(cfg)), 'sha256:built1');
    assert.equal(cfg.image, 'sha256:built1');
    assert.equal(fake.state.builds.length, 1);
    const build = new URL(fake.state.builds[0].url, 'http://docker');
    assert.equal(build.searchParams.get('t'), 'supernova-computador:latest');
    assert.equal(build.searchParams.get('rm'), '1');
    assert.equal(build.searchParams.get('forcerm'), '1');
    assert.equal(fake.state.builds[0].type, 'application/x-tar');
    // The context's Dockerfile is the archive's first entry.
    assert.equal(fake.state.builds[0].tar.subarray(0, 10).toString(), 'Dockerfile');
    // With the image there, boot only pins it.
    assert.equal(await bootImage(cfg, imageBuilder(cfg)), 'sha256:built1');
    assert.equal(fake.state.builds.length, 1);
  } finally { pcs.close(); fake.close(); fs.rmSync(context, { recursive: true, force: true }); }
});

test('at boot, no image and no context: a clear error', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  try {
    fake.state.images.clear();
    const { cfg } = setup(fake, pcs, { image: undefined });
    await assert.rejects(bootImage(cfg, imageBuilder(cfg)), /computer image missing.*DESPACHANTE_CONTEXTO/);
    assert.equal(fake.state.builds.length, 0);
  } finally { pcs.close(); fake.close(); }
});

test('the pinned image vanished: built again once, the create retried, the computer runs the new id', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const context = buildContext();
  const { cfg } = setup(fake, pcs, { context });
  const api = await serve(cfg);
  try {
    assert.equal((await api.call('POST', `/v1/pessoas/${ANA}/run`, {})).status, 200);
    fake.state.images.clear();
    const answer = await api.call('POST', `/v1/pessoas/${BIA}/run`, {});
    assert.equal(answer.status, 200);
    assert.deepEqual(answer.body, { ok: true, pessoa: BIA });
    assert.equal(fake.state.builds.length, 1);
    assert.equal(cfg.image, 'sha256:built1');
    assert.deepEqual(creates(fake, BIA).map((r) => r.body.Image), ['sha256:abc', 'sha256:built1']);
    assert.equal(fake.state.containers.get(`computador-${BIA}`).spec.Image, 'sha256:built1');
  } finally { api.close(); pcs.close(); fake.close(); fs.rmSync(context, { recursive: true, force: true }); }
});

test('two calls that find the image missing wait for one build', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const context = buildContext();
  const { cfg } = setup(fake, pcs, { context });
  const api = await serve(cfg);
  try {
    fake.state.images.clear();
    fake.state.holdBuilds();
    const both = [ANA, BIA].map((p) => api.call('POST', `/v1/pessoas/${p}/run`, {}));
    // Both creates refused, and the build under way.
    while (creates(fake, ANA).length + creates(fake, BIA).length < 2 || fake.state.builds.length < 1) {
      await new Promise((r) => setTimeout(r, 5));
    }
    fake.state.releaseBuilds();
    const answers = await Promise.all(both);
    assert.deepEqual(answers.map((a) => a.status), [200, 200]);
    assert.equal(fake.state.builds.length, 1);
    assert.equal(fake.state.containers.get(`computador-${ANA}`).spec.Image, 'sha256:built1');
    assert.equal(fake.state.containers.get(`computador-${BIA}`).spec.Image, 'sha256:built1');
  } finally { api.close(); pcs.close(); fake.close(); fs.rmSync(context, { recursive: true, force: true }); }
});

test('a build that fails answers 503 with its error; the next call builds again', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const context = buildContext();
  const { cfg } = setup(fake, pcs, { context });
  const api = await serve(cfg);
  try {
    fake.state.images.clear();
    fake.state.buildError = 'apt-get update: no network';
    const failed = await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.equal(failed.status, 503);
    assert.match(failed.body.error, /^computer image missing: .*apt-get update: no network/);
    assert.equal(fake.state.builds.length, 1);
    fake.state.buildError = null;
    const answer = await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.equal(answer.status, 200);
    assert.equal(fake.state.builds.length, 2);
    assert.equal(cfg.image, 'sha256:built2');
  } finally { api.close(); pcs.close(); fake.close(); fs.rmSync(context, { recursive: true, force: true }); }
});

test('no context: a missing image answers 503 with a clear message, not 502', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const { cfg } = setup(fake, pcs);
  const api = await serve(cfg);
  try {
    fake.state.images.clear();
    const answer = await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.equal(answer.status, 503);
    assert.match(answer.body.error, /^computer image missing: .*supernova-computador:latest/);
    assert.equal(fake.state.builds.length, 0);
    // Other failures are not about the image: no build, still 502.
    fake.state.images.set('supernova-computador:latest', 'sha256:abc');
    fake.state.containers.set(`computador-${BIA}`, { spec: { Labels: {} }, running: false });
    assert.equal((await api.call('POST', `/v1/pessoas/${BIA}/run`, {})).status, 502);
    assert.equal(fake.state.builds.length, 0);
  } finally { api.close(); pcs.close(); fake.close(); }
});

test('the image still gone after a rebuild: 503, not 502, and no second retry', async () => {
  const fake = await fakeDocker();
  const pcs = await fakeComputers();
  const context = buildContext();
  const { cfg } = setup(fake, pcs, { context });
  const api = await serve(cfg);
  try {
    fake.state.images.clear();
    // The build says it made an image, but Docker has none: create answers
    // "No such image" twice.
    fake.state.buildForgets = true;
    const answer = await api.call('POST', `/v1/pessoas/${ANA}/run`, {});
    assert.equal(answer.status, 503);
    assert.equal(answer.body.error, 'computer image missing: supernova-computador:latest: still gone after rebuild');
    assert.equal(fake.state.builds.length, 1);
    assert.equal(creates(fake, ANA).length, 2);
  } finally { api.close(); pcs.close(); fake.close(); fs.rmSync(context, { recursive: true, force: true }); }
});

// A failed boot build ends the process with a logged line and exit 1, like
// a configuration error, never as an unhandled rejection.
test('a boot that cannot get the image logs why and exits 1', async () => {
  const fake = await fakeDocker();
  try {
    fake.state.images.clear();
    const script = new URL('../despachante.mjs', import.meta.url).pathname;
    const child = spawn(process.execPath, [script], {
      env: {
        PATH: process.env.PATH,
        DESPACHANTE_TOKEN: 'a', COMPUTADOR_TOKEN: 'b', DESPACHANTE_IMAGEM: 'supernova-computador:latest',
        SAIDA_TOKEN: 'c', SAIDA_CREDENCIAL: 'd', DOCKER_SOCKET: fake.socketPath,
      },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stderr = '';
    child.stderr.on('data', (c) => { stderr += c; });
    const [code] = await once(child, 'exit');
    assert.equal(code, 1);
    assert.deepEqual(stderr.trim().split('\n'), [
      'despachante: computer image missing: supernova-computador:latest: it is not there and no build context is set (DESPACHANTE_CONTEXTO)',
    ]);
  } finally { fake.close(); }
});
