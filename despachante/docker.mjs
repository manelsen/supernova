// The smallest Docker Engine API client the dispatcher needs: JSON over the
// Unix socket, and the one streamed call it makes, POST /build. Nothing else
// in Supernova speaks to Docker.

import http from 'node:http';

// A build of the computer image starts from the Playwright image and runs
// apt, npm and playwright install: many minutes on a slow host or network.
export const BUILD_MS = 30 * 60_000;

export function docker(socketPath) {
  function request(method, path, body) {
    return new Promise((resolve, reject) => {
      const payload = body === undefined ? undefined : Buffer.from(JSON.stringify(body));
      const req = http.request({
        socketPath,
        method,
        path,
        headers: payload
          ? { 'content-type': 'application/json', 'content-length': payload.length }
          : {},
      }, (res) => {
        const chunks = [];
        res.on('data', (c) => chunks.push(c));
        res.on('end', () => {
          const text = Buffer.concat(chunks).toString('utf8');
          let json = null;
          try { json = text ? JSON.parse(text) : null; } catch { json = null; }
          resolve({ status: res.statusCode, body: json, text });
        });
      });
      req.on('error', reject);
      req.setTimeout(60_000, () => req.destroy(new Error('docker did not answer')));
      if (payload) req.write(payload);
      req.end();
    });
  }

  /// A request with a raw body whose answer is a stream of JSON objects, one
  /// per line (POST /build). Each object goes to onJson as it arrives; lines
  /// that are not JSON are skipped. A 2xx answer resolves with its status
  /// when the stream ends; any other with its status and text. The whole
  /// call has timeoutMs, not an idle timeout: a build step may print
  /// nothing for minutes.
  function stream(method, path, raw, { contentType, timeoutMs = BUILD_MS, onJson = () => {} } = {}) {
    return new Promise((resolve, reject) => {
      const req = http.request({
        socketPath,
        method,
        path,
        headers: { 'content-type': contentType, 'content-length': raw.length },
      }, (res) => {
        const ok = res.statusCode >= 200 && res.statusCode < 300;
        const chunks = [];
        let pending = '';
        const line = (text) => {
          const trimmed = text.trim();
          if (!trimmed) return;
          let json;
          try { json = JSON.parse(trimmed); } catch { return; }
          onJson(json);
        };
        res.setEncoding('utf8');
        res.on('data', (c) => {
          if (!ok) { chunks.push(c); return; }
          pending += c;
          const lines = pending.split('\n');
          pending = lines.pop();
          lines.forEach(line);
        });
        res.on('end', () => {
          clearTimeout(timer);
          if (ok) line(pending);
          resolve({ status: res.statusCode, text: chunks.join('') });
        });
        res.on('error', reject);
      });
      const timer = setTimeout(() => req.destroy(new Error(`docker did not finish in ${timeoutMs / 60_000} minutes`)), timeoutMs);
      req.on('error', (e) => { clearTimeout(timer); reject(e); });
      req.end(raw);
    });
  }

  return { request, stream };
}
