// Protected operational endpoints: the guard, its status codes and the OperationalRequest it receives
// (issue #90 phase B, ADR-0007).
import http from 'node:http';
import net from 'node:net';
import type { AddressInfo } from 'node:net';
import { afterEach, describe, expect, it, vi } from 'vitest';

import {
  HealthCheck,
  HealthCheckResult,
  ModularApi,
  type GuardResult,
  type ModularApiOptions,
  type OperationalGuard,
  type OperationalRequest,
} from '../../src';
import { headersFromRaw } from '../../src/core/operational_guard';

interface RawResponse {
  status: number;
  headers: http.IncomingHttpHeaders;
  body: string;
}

function request(
  server: http.Server,
  method: string,
  path: string,
  headers: Record<string, string> = {},
): Promise<RawResponse> {
  const { port } = server.address() as AddressInfo;
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, method, path, headers }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => (body += chunk));
      res.on('end', () => resolve({ status: res.statusCode ?? 0, headers: res.headers, body }));
    });
    req.on('error', reject);
    req.end();
  });
}

/** Writes the request line and headers byte for byte, so a header can be repeated. */
function rawSocketRequest(server: http.Server, lines: string[]): Promise<string> {
  const { port } = server.address() as AddressInfo;
  return new Promise((resolve, reject) => {
    const socket = net.connect(port, '127.0.0.1', () => {
      socket.write(`${lines.join('\r\n')}\r\nConnection: close\r\n\r\n`);
    });
    let data = '';
    socket.setEncoding('utf8');
    socket.on('data', (chunk) => (data += chunk));
    socket.on('end', () => resolve(data));
    socket.on('error', reject);
  });
}

function close(server: http.Server): Promise<void> {
  return new Promise((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())));
}

async function withServer(
  options: ModularApiOptions,
  run: (server: http.Server) => Promise<void>,
  setup?: (api: ModularApi) => void,
): Promise<void> {
  const api = new ModularApi({ basePath: '/api', title: 'Guarded', version: '1.2.3', ...options });
  setup?.(api);
  const server = await api.serve({ port: 0, host: '127.0.0.1' });
  try {
    await run(server);
  } finally {
    await close(server);
  }
}

function quiet(): { log: ReturnType<typeof vi.spyOn> } {
  vi.spyOn(console, 'warn').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
  return { log: vi.spyOn(console, 'log').mockImplementation(() => {}) };
}

function isDocumentation(body: string): boolean {
  return body.includes('DocsUI.init') || body.includes('"openapi":"3') || body.includes('openapi: 3');
}

function always(result: GuardResult): OperationalGuard {
  return () => result;
}

/** Allows only `X-Api-Key: secret`; anything else is unauthenticated with a challenge. */
const apiKeyGuard: OperationalGuard = (req) =>
  req.headers.get('x-api-key') === 'secret'
    ? { result: 'allow' }
    : { result: 'unauthenticated', challenge: 'ApiKey realm="ops"' };

const DOC_PATHS = ['/api/docs', '/api/openapi.json', '/api/openapi.yaml'];

class FailingCheck extends HealthCheck {
  readonly name = 'database';
  async check(): Promise<HealthCheckResult> {
    return new HealthCheckResult('fail', { output: 'connect ECONNREFUSED db-internal.example:5432' });
  }
}

afterEach(() => {
  vi.restoreAllMocks();
});

const SLOW = { timeout: 30_000 };
const NO_DETAILS = { health: { details: 'never' as const } };

describe('docs: protected', SLOW, () => {
  it('serves the UI, the JSON and the YAML when the guard allows, with Cache-Control: no-store', async () => {
    quiet();
    await withServer({ docs: { access: 'protected', authorize: apiKeyGuard }, ...NO_DETAILS }, async (server) => {
      for (const path of DOC_PATHS) {
        const res = await request(server, 'GET', path, { 'X-Api-Key': 'secret' });
        expect({ path, status: res.status }).toEqual({ path, status: 200 });
        expect(isDocumentation(res.body), path).toBe(true);
        expect(res.headers['cache-control']).toBe('no-store');
      }
    });
  });

  it("answers 'unauthenticated' with 401 and the guard's challenge, and no content", async () => {
    quiet();
    await withServer({ docs: { access: 'protected', authorize: apiKeyGuard }, ...NO_DETAILS }, async (server) => {
      for (const method of ['GET', 'HEAD']) {
        for (const path of DOC_PATHS) {
          const res = await request(server, method, path, { 'X-Api-Key': 'wrong' });
          expect({ method, path, status: res.status }).toEqual({ method, path, status: 401 });
          expect(res.headers['www-authenticate']).toBe('ApiKey realm="ops"');
          expect(res.headers['cache-control']).toBe('no-store');
          expect(isDocumentation(res.body)).toBe(false);
        }
      }
    });
  });

  it('uses operationalChallenge when the guard gives no challenge', async () => {
    quiet();
    await withServer(
      {
        docs: { access: 'protected', authorize: always({ result: 'unauthenticated' }) },
        operationalChallenge: 'Bearer realm="ops"',
        ...NO_DETAILS,
      },
      async (server) => {
        const res = await request(server, 'GET', '/api/openapi.json');
        expect(res.status).toBe(401);
        expect(res.headers['www-authenticate']).toBe('Bearer realm="ops"');
      },
    );
  });

  it("prefers the guard's challenge over operationalChallenge", async () => {
    quiet();
    await withServer(
      {
        docs: { access: 'protected', authorize: always({ result: 'unauthenticated', challenge: 'Basic realm="docs"' }) },
        operationalChallenge: 'Bearer realm="ops"',
        ...NO_DETAILS,
      },
      async (server) => {
        expect((await request(server, 'GET', '/api/docs')).headers['www-authenticate']).toBe('Basic realm="docs"');
      },
    );
  });

  it('never sends a 401 without WWW-Authenticate: no challenge anywhere gives 500 and no content', async () => {
    quiet();
    for (const result of [
      { result: 'unauthenticated' },
      { result: 'unauthenticated', challenge: '' },
      { result: 'unauthenticated', challenge: 'Bearer\r\nX-Injected: 1' },
    ] as GuardResult[]) {
      await withServer({ docs: { access: 'protected', authorize: always(result) }, ...NO_DETAILS }, async (server) => {
        for (const path of DOC_PATHS) {
          const res = await request(server, 'GET', path);
          expect({ path, status: res.status }).toEqual({ path, status: 500 });
          expect(res.headers['www-authenticate']).toBeUndefined();
          expect(res.headers['x-injected']).toBeUndefined();
          expect(isDocumentation(res.body)).toBe(false);
        }
      });
    }
  });

  it("answers 'forbidden' with 403 and no WWW-Authenticate", async () => {
    quiet();
    await withServer(
      { docs: { access: 'protected', authorize: always({ result: 'forbidden' }) }, ...NO_DETAILS },
      async (server) => {
        for (const path of DOC_PATHS) {
          const res = await request(server, 'GET', path);
          expect({ path, status: res.status }).toEqual({ path, status: 403 });
          expect(res.headers['www-authenticate']).toBeUndefined();
          expect(isDocumentation(res.body)).toBe(false);
        }
      },
    );
  });

  it("answers 'notfound' exactly like docs: false", async () => {
    quiet();
    const unregistered = new Map<string, RawResponse>();
    await withServer({ docs: false, ...NO_DETAILS }, async (server) => {
      for (const path of DOC_PATHS) {
        unregistered.set(path, await request(server, 'GET', path));
      }
    });
    await withServer(
      { docs: { access: 'protected', authorize: always({ result: 'notfound' }) }, ...NO_DETAILS },
      async (server) => {
        for (const path of DOC_PATHS) {
          const res = await request(server, 'GET', path);
          const expected = unregistered.get(path)!;
          expect({ path, status: res.status, body: res.body }).toEqual({ path, status: 404, body: expected.body });
          expect(res.headers['content-type']).toBe(expected.headers['content-type']);
          expect(res.headers['cache-control']).toBe(expected.headers['cache-control']);
        }
      },
    );
  });

  it('answers 500 with no content when the guard throws or returns something that is not a GuardResult', async () => {
    quiet();
    const broken: OperationalGuard[] = [
      () => {
        throw new Error('token service down');
      },
      async () => Promise.reject(new Error('token service down')),
      () => undefined as unknown as GuardResult,
      () => ({ result: 'yes' }) as unknown as GuardResult,
      () => true as unknown as GuardResult,
      () => ({ result: 'unauthenticated', challenge: 42 }) as unknown as GuardResult,
    ];
    for (const authorize of broken) {
      await withServer({ docs: { access: 'protected', authorize }, ...NO_DETAILS }, async (server) => {
        for (const path of DOC_PATHS) {
          const res = await request(server, 'GET', path);
          expect({ path, status: res.status }).toEqual({ path, status: 500 });
          expect(isDocumentation(res.body)).toBe(false);
          expect(res.body).not.toContain('token service down');
        }
      });
    }
  });

  for (const strictRouting of [true, false]) {
    it(`guards every path variant that reaches a docs route (strictRouting: ${strictRouting})`, async () => {
      quiet();
      const variants = [
        '/api/docs', '/api/docs/', '/api/DOCS', '/api//docs', '//api/docs', '/api/docs?x=1',
        '/api/openapi.json', '/api/OPENAPI.JSON', '/api/openapi.json/', '/api/openapi.yaml', '/api/OpenAPI.yaml',
        '/api%2Fdocs', '/api/%2Fdocs', '/api%252Fdocs', '/docs', '/openapi.json',
      ];
      await withServer(
        { docs: { access: 'protected', authorize: always({ result: 'forbidden' }) }, strictRouting, ...NO_DETAILS },
        async (server) => {
          for (const method of ['GET', 'HEAD']) {
            for (const path of variants) {
              const res = await request(server, method, path);
              expect([403, 404], `${method} ${path} -> ${res.status}`).toContain(res.status);
              expect(isDocumentation(res.body), `${method} ${path}`).toBe(false);
            }
          }
        },
      );
    });
  }

  it('with ui: false guards the JSON and the YAML and does not register /docs', async () => {
    quiet();
    await withServer(
      { docs: { access: 'protected', ui: false, authorize: apiKeyGuard }, ...NO_DETAILS },
      async (server) => {
        expect((await request(server, 'GET', '/api/docs', { 'X-Api-Key': 'secret' })).status).toBe(404);
        expect((await request(server, 'GET', '/api/openapi.json')).status).toBe(401);
        expect((await request(server, 'GET', '/api/openapi.json', { 'X-Api-Key': 'secret' })).status).toBe(200);
      },
    );
  });
});

describe('health.details: protected', SLOW, () => {
  const withFailingCheck = (api: ModularApi): void => {
    api.addHealthCheck(new FailingCheck());
  };

  it('returns the full document to an allowed caller', async () => {
    quiet();
    await withServer(
      { docs: false, health: { details: { access: 'protected', authorize: apiKeyGuard } } },
      async (server) => {
        const res = await request(server, 'GET', '/api/health', { 'X-Api-Key': 'secret' });
        expect(res.status).toBe(503);
        expect(res.headers['cache-control']).toBe('no-store');
        const body = JSON.parse(res.body);
        expect(body.version).toBe('1.2.3');
        expect(body.checks.database.output).toContain('ECONNREFUSED');
      },
      withFailingCheck,
    );
  });

  it('returns only the status, with the normal 200/503 and never 401/403/404, to anyone else', async () => {
    quiet();
    for (const decision of [
      { result: 'unauthenticated', challenge: 'Bearer' },
      { result: 'unauthenticated' },
      { result: 'forbidden' },
      { result: 'notfound' },
    ] as GuardResult[]) {
      await withServer(
        { docs: false, health: { details: { access: 'protected', authorize: always(decision) } } },
        async (server) => {
          const res = await request(server, 'GET', '/api/health');
          expect(res.status).toBe(503);
          expect(JSON.parse(res.body)).toEqual({ status: 'fail' });
          expect(res.headers['www-authenticate']).toBeUndefined();
          expect(res.headers['cache-control']).toBe('no-store');
        },
        withFailingCheck,
      );
      await withServer(
        { docs: false, health: { details: { access: 'protected', authorize: always(decision) } } },
        async (server) => {
          const res = await request(server, 'GET', '/api/health');
          expect(res.status).toBe(200);
          expect(JSON.parse(res.body)).toEqual({ status: 'pass' });
        },
      );
    }
  });

  it('returns only the status when the guard throws', async () => {
    quiet();
    await withServer(
      {
        docs: false,
        health: {
          details: {
            access: 'protected',
            authorize: () => {
              throw new Error('boom');
            },
          },
        },
      },
      async (server) => {
        const res = await request(server, 'GET', '/api/health');
        expect(res.status).toBe(503);
        expect(JSON.parse(res.body)).toEqual({ status: 'fail' });
      },
      withFailingCheck,
    );
  });
});

describe('metrics', SLOW, () => {
  it('protected: 401 without credentials, the exposition with them', async () => {
    quiet();
    await withServer(
      { docs: false, ...NO_DETAILS, metrics: { access: 'protected', authorize: apiKeyGuard } },
      async (server) => {
        const denied = await request(server, 'GET', '/api/metrics');
        expect(denied.status).toBe(401);
        expect(denied.body).not.toContain('http_requests_total');
        const allowed = await request(server, 'GET', '/api/metrics', { 'X-Api-Key': 'secret' });
        expect(allowed.status).toBe(200);
        expect(allowed.body).toContain('http_requests_total');
        expect(allowed.headers['cache-control']).toBe('no-store');
      },
    );
  });

  it('public with a custom path', async () => {
    quiet();
    await withServer({ docs: false, ...NO_DETAILS, metrics: { access: 'public', path: '/prom' } }, async (server) => {
      expect((await request(server, 'GET', '/api/prom')).body).toContain('http_requests_total');
      expect((await request(server, 'GET', '/api/metrics')).status).toBe(404);
    });
  });

  it('false registers nothing', async () => {
    quiet();
    await withServer({ docs: false, ...NO_DETAILS, metrics: false }, async (server) => {
      expect((await request(server, 'GET', '/api/metrics')).status).toBe(404);
    });
  });

  it('the deprecated metricsEnabled and metricsPath still work as public metrics', async () => {
    quiet();
    await withServer({ docs: false, ...NO_DETAILS, metricsEnabled: true, metricsPath: '/m' }, async (server) => {
      expect((await request(server, 'GET', '/api/m')).body).toContain('http_requests_total');
    });
  });
});

describe('OperationalRequest', SLOW, () => {
  async function capture(lines: string[]): Promise<OperationalRequest> {
    let seen: OperationalRequest | undefined;
    const authorize: OperationalGuard = (req) => {
      seen = req;
      return { result: 'allow' };
    };
    await withServer({ docs: { access: 'protected', authorize }, ...NO_DETAILS }, async (server) => {
      const response = await rawSocketRequest(server, lines);
      expect(response.startsWith('HTTP/1.1 200')).toBe(true);
    });
    expect(seen).toBeDefined();
    return seen!;
  }

  it('carries the method, the path without the query, and case-insensitive multi-valued headers', async () => {
    quiet();
    const req = await capture([
      'GET /api/openapi.json?token=leak HTTP/1.1',
      'Host: localhost',
      'X-Api-Key: first',
      'x-api-key: second',
      'X-Client-Identity: CN=scraper, O=ops',
    ]);
    expect(req.method).toBe('GET');
    expect(req.path).toBe('/api/openapi.json');
    expect(req.headers.get('X-API-KEY')).toBe('first');
    expect(req.headers.getAll('x-Api-Key')).toEqual(['first', 'second']);
    // A comma inside one header line stays one value.
    expect(req.headers.getAll('x-client-identity')).toEqual(['CN=scraper, O=ops']);
    expect(req.headers.get('authorization')).toBeNull();
    expect(req.headers.getAll('authorization')).toEqual([]);
    expect(Object.keys(req)).not.toContain('query');
    expect(Object.keys(req)).not.toContain('body');
  });

  it('reports HEAD as the method', async () => {
    quiet();
    const req = await capture(['HEAD /api/openapi.json HTTP/1.1', 'Host: localhost']);
    expect(req.method).toBe('HEAD');
  });

  it('remoteAddress is the direct peer and ignores X-Forwarded-For and Forwarded', async () => {
    quiet();
    const req = await capture([
      'GET /api/openapi.json HTTP/1.1',
      'Host: localhost',
      'X-Forwarded-For: 10.9.8.7',
      'Forwarded: for=10.9.8.7',
      'X-Real-IP: 10.9.8.7',
    ]);
    expect(['127.0.0.1', '::ffff:127.0.0.1']).toContain(req.remoteAddress);
  });

  it('remoteAddress ignores X-Forwarded-For even when Express trusts proxies', async () => {
    quiet();
    let seen: OperationalRequest | undefined;
    await withServer(
      {
        docs: {
          access: 'protected',
          authorize: (req) => {
            seen = req;
            return { result: 'allow' };
          },
        },
        ...NO_DETAILS,
      },
      async (server) => {
        await rawSocketRequest(server, ['GET /api/openapi.json HTTP/1.1', 'Host: localhost', 'X-Forwarded-For: 10.9.8.7']);
      },
      (api) => api.use((req, _res, next) => {
        req.app.set('trust proxy', true);
        next();
      }),
    );
    expect(['127.0.0.1', '::ffff:127.0.0.1']).toContain(seen!.remoteAddress);
  });

  it('headersFromRaw returns copies, so a guard cannot change what another guard sees', () => {
    const headers = headersFromRaw(['A', '1', 'a', '2']);
    headers.getAll('a').push('3');
    expect(headers.getAll('A')).toEqual(['1', '2']);
  });
});

describe('startup log', SLOW, () => {
  it('reports protected endpoints', async () => {
    const { log } = quiet();
    await withServer(
      {
        docs: { access: 'protected', ui: false, authorize: apiKeyGuard },
        health: { details: { access: 'protected', authorize: apiKeyGuard } },
        metrics: { access: 'protected', authorize: apiKeyGuard },
      },
      async () => {},
    );
    const output = log.mock.calls.map((call: unknown[]) => call.join(' ')).join('\n');
    expect(output).toContain(
      'Operational endpoints: docs=protected(spec only) health.details=protected metrics=protected',
    );
  });
});
