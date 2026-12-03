// Liveness and readiness probes: /health/live and /health/ready (issue #92).
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { HealthCheck, HealthCheckResult, ModularApi, type ModularApiOptions, type OperationalGuard } from '../../src';

interface RawResponse {
  status: number;
  headers: http.IncomingHttpHeaders;
  body: string;
}

function get(server: http.Server, path: string, headers: Record<string, string> = {}): Promise<RawResponse> {
  const { port } = server.address() as AddressInfo;
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, method: 'GET', path, headers }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => (body += chunk));
      res.on('end', () => resolve({ status: res.statusCode ?? 0, headers: res.headers, body }));
    });
    req.on('error', reject);
    req.end();
  });
}

function close(server: http.Server): Promise<void> {
  return new Promise((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())));
}

async function withServer(
  options: ModularApiOptions,
  checks: HealthCheck[],
  run: (server: http.Server) => Promise<void>,
): Promise<void> {
  const api = new ModularApi({ basePath: '/api', title: 'Probes', version: '3.0.0', ...options });
  for (const check of checks) {
    api.addHealthCheck(check);
  }
  const server = await api.serve({ port: 0, host: '127.0.0.1' });
  try {
    await run(server);
  } finally {
    await close(server);
  }
}

class FixedCheck extends HealthCheck {
  calls = 0;
  constructor(
    readonly name: string,
    private readonly status: 'pass' | 'warn' | 'fail',
  ) {
    super();
  }
  async check(): Promise<HealthCheckResult> {
    this.calls += 1;
    return new HealthCheckResult(this.status, { output: `${this.name} output` });
  }
}

/** A dependency that never answers: only its timeout ends the evaluation. */
class HangingCheck extends HealthCheck {
  readonly name = 'hanging';
  calls = 0;
  get timeout(): number {
    return 10_000;
  }
  check(): Promise<HealthCheckResult> {
    this.calls += 1;
    return new Promise(() => {});
  }
}

const SLOW = { timeout: 30_000 };

afterEach(() => {
  vi.restoreAllMocks();
});

describe('health.probes', SLOW, () => {
  it('registers neither route by default', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    await withServer({}, [], async (server) => {
      expect((await get(server, '/api/health/live')).status).toBe(404);
      expect((await get(server, '/api/health/ready')).status).toBe(404);
      expect((await get(server, '/api/health')).status).toBe(200);
    });
  });

  it('/health/live never runs the checks: 200 while a check fails or hangs', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const failing = new FixedCheck('database', 'fail');
    const hanging = new HangingCheck();
    await withServer({ health: { probes: true } }, [failing, hanging], async (server) => {
      const started = Date.now();
      const live = await get(server, '/api/health/live');
      expect(Date.now() - started).toBeLessThan(2_000);
      expect(live.status).toBe(200);
      expect(live.headers['content-type']).toContain('application/health+json');
      expect(JSON.parse(live.body)).toEqual({ status: 'pass' });
      expect(failing.calls).toBe(0);
      expect(hanging.calls).toBe(0);
    });
  });

  it('/health/ready answers 503 when a check fails and 200 otherwise, like /health', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    await withServer({ health: { probes: true } }, [new FixedCheck('database', 'fail')], async (server) => {
      const ready = await get(server, '/api/health/ready');
      expect(ready.status).toBe(503);
      expect(JSON.parse(ready.body)).toEqual({ status: 'fail' });
      expect((await get(server, '/api/health')).status).toBe(503);
    });
    await withServer({ health: { probes: true } }, [new FixedCheck('cache', 'warn')], async (server) => {
      const ready = await get(server, '/api/health/ready');
      expect(ready.status).toBe(200);
      expect(JSON.parse(ready.body)).toEqual({ status: 'warn' });
    });
  });

  it("follows details: 'always' (live without checks, ready with the full document)", async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    await withServer(
      { health: { probes: true, details: 'always' } },
      [new FixedCheck('database', 'fail')],
      async (server) => {
        const live = JSON.parse((await get(server, '/api/health/live')).body);
        expect(live).toEqual({ status: 'pass', version: '3.0.0', releaseId: '3.0.0-debug' });
        const ready = JSON.parse((await get(server, '/api/health/ready')).body);
        expect(ready.version).toBe('3.0.0');
        expect(ready.checks.database.output).toBe('database output');
      },
    );
  });

  it("follows details: 'never' (status only, no check name or output)", async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    await withServer(
      { health: { probes: true, details: 'never' } },
      [new FixedCheck('database', 'fail')],
      async (server) => {
        const ready = await get(server, '/api/health/ready');
        expect(ready.body).not.toContain('database');
        expect(ready.body).not.toContain('3.0.0');
        expect((await get(server, '/api/health/live')).body).not.toContain('3.0.0');
      },
    );
  });

  it('with protected details, probes stay public and the guard only decides the detail', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const authorize: OperationalGuard = (req) =>
      req.headers.get('x-ops-key') === 'k' ? { result: 'allow' } : { result: 'forbidden' };
    await withServer(
      { health: { probes: true, details: { access: 'protected', authorize } } },
      [new FixedCheck('database', 'pass')],
      async (server) => {
        for (const path of ['/api/health/live', '/api/health/ready']) {
          const anonymous = await get(server, path);
          expect(anonymous.status).toBe(200);
          expect(JSON.parse(anonymous.body)).toEqual({ status: 'pass' });
          expect(anonymous.headers['cache-control']).toBe('no-store');

          const allowed = await get(server, path, { 'x-ops-key': 'k' });
          expect(allowed.status).toBe(200);
          expect(JSON.parse(allowed.body).version).toBe('3.0.0');
          expect(allowed.headers['cache-control']).toBe('no-store');
        }
      },
    );
  });

  it('prints the probe URLs at startup and keeps them out of the HTTP metrics', async () => {
    const log = vi.spyOn(console, 'log').mockImplementation(() => {});
    await withServer({ health: { probes: true }, metrics: { access: 'public' } }, [], async (server) => {
      await get(server, '/api/health/live');
      await get(server, '/api/health/ready');
      const metrics = await get(server, '/api/metrics');
      expect(metrics.body).not.toContain('/health/live');
      expect(metrics.body).not.toContain('/health/ready');
    });
    const output = log.mock.calls.map((call: unknown[]) => call.join(' ')).join('\n');
    expect(output).toContain('/api/health/live');
    expect(output).toContain('/api/health/ready');
  });

  it('rejects a non-boolean probes option at construction', () => {
    expect(() => new ModularApi({ health: { probes: 'yes' as unknown as boolean } })).toThrow(
      /\[modular_api\] Invalid `health.probes` option/,
    );
  });
});
