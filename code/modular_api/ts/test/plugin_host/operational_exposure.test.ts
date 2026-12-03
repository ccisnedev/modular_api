// Exposure of /docs, /openapi.json, /openapi.yaml and the detail of /health (issue #90, ADR-0007).
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { afterEach, describe, expect, it, vi } from 'vitest';

import { HealthCheck, HealthCheckResult, ModularApi, type ModularApiOptions } from '../../src';

/** Sends the path byte for byte: no client-side normalization of `//`, case or percent-encoding. */
function rawRequest(server: http.Server, method: string, path: string): Promise<{ status: number; body: string }> {
  const { port } = server.address() as AddressInfo;
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, method, path }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => (body += chunk));
      res.on('end', () => resolve({ status: res.statusCode ?? 0, body }));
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
  run: (server: http.Server) => Promise<void>,
  setup?: (api: ModularApi) => void,
): Promise<void> {
  const api = new ModularApi({ basePath: '/api', title: 'Exposure', version: '1.2.3', ...options });
  setup?.(api);
  const server = await api.serve({ port: 0, host: '127.0.0.1' });
  try {
    await run(server);
  } finally {
    await close(server);
  }
}

function quiet(): { log: ReturnType<typeof vi.spyOn>; warn: ReturnType<typeof vi.spyOn> } {
  return {
    log: vi.spyOn(console, 'log').mockImplementation(() => {}),
    warn: vi.spyOn(console, 'warn').mockImplementation(() => {}),
  };
}

/**
 * True when the body carries documentation content: the docs page or an OpenAPI document.
 * The markers are content only those endpoints produce; a 404 page echoes the requested path,
 * so the path itself (e.g. `swagger-ui.css`) is not a marker.
 */
function isDocumentation(body: string): boolean {
  return body.includes('DocsUI.init') || body.includes('"openapi":"3') || body.includes('openapi: 3');
}

class FailingCheck extends HealthCheck {
  readonly name = 'database';
  async check(): Promise<HealthCheckResult> {
    return new HealthCheckResult('fail', { output: 'connect ECONNREFUSED db-internal.example:5432' });
  }
}

const DOC_PATH_VARIANTS = [
  '/api/docs',
  '/api/docs/',
  '/api/DOCS',
  '/api/Docs',
  '/api//docs',
  '//api/docs',
  '/api/docs/index.html',
  '/api/docs/swagger-ui.css',
  '/api/docs?x=1',
  '/api/openapi.json',
  '/api/openapi.json/',
  '/api/OPENAPI.JSON',
  '/api//openapi.json',
  '/api/openapi.yaml',
  '/api/openapi.yaml/',
  '/api/OpenAPI.yaml',
  '/api%2Fdocs',
  '/api/%2Fdocs',
  '/api%2Fopenapi.json',
  '/api%252Fdocs',
  '/api/%252Fopenapi.json',
  '/docs',
  '/openapi.json',
];

afterEach(() => {
  vi.restoreAllMocks();
});

// Every test starts a real server and the path-variant tests send ~90 raw requests each. On a loaded
// Windows full-suite run that can exceed the default 5 s timeout although the work is trivial (#89).
const SLOW = { timeout: 30_000 };

describe('docs: false', SLOW, () => {
  for (const strictRouting of [true, false]) {
    it(`never serves documentation on any path variant (strictRouting: ${strictRouting})`, async () => {
      quiet();
      await withServer({ docs: false, health: { details: 'never' }, strictRouting }, async (server) => {
        for (const method of ['GET', 'HEAD']) {
          for (const path of DOC_PATH_VARIANTS) {
            const res = await rawRequest(server, method, path);
            expect({ method, path, status: res.status }).toEqual({ method, path, status: 404 });
            expect(isDocumentation(res.body), `${method} ${path}`).toBe(false);
          }
        }
      });
    });
  }

  it('still serves the business API and /health', async () => {
    quiet();
    await withServer({ docs: false, health: { details: 'never' } }, async (server) => {
      const health = await rawRequest(server, 'GET', '/api/health');
      expect(health.status).toBe(200);
    });
  });
});

describe('docs: public', SLOW, () => {
  it('serves the UI, the JSON and the YAML', async () => {
    quiet();
    await withServer({ docs: { access: 'public' }, health: { details: 'never' } }, async (server) => {
      const docs = await rawRequest(server, 'GET', '/api/docs');
      expect(docs.status).toBe(200);
      expect(docs.body).toContain('/api/openapi.json');
      expect((await rawRequest(server, 'GET', '/api/openapi.json')).status).toBe(200);
      expect((await rawRequest(server, 'GET', '/api/openapi.yaml')).status).toBe(200);
    });
  });

  it('with ui: false serves the JSON and the YAML but not the UI', async () => {
    quiet();
    await withServer({ docs: { access: 'public', ui: false }, health: { details: 'never' } }, async (server) => {
      const docs = await rawRequest(server, 'GET', '/api/docs');
      expect(docs.status).toBe(404);
      expect(isDocumentation(docs.body)).toBe(false);
      const json = await rawRequest(server, 'GET', '/api/openapi.json');
      expect(json.status).toBe(200);
      expect(JSON.parse(json.body).openapi).toBe('3.0.0');
      expect((await rawRequest(server, 'GET', '/api/openapi.yaml')).body).toContain('openapi: 3.0.0');
    });
  });
});

describe('health.details', SLOW, () => {
  it("'never' returns only status, with 200 when healthy", async () => {
    quiet();
    await withServer({ docs: false, health: { details: 'never' } }, async (server) => {
      const res = await rawRequest(server, 'GET', '/api/health');
      expect(res.status).toBe(200);
      expect(JSON.parse(res.body)).toEqual({ status: 'pass' });
    });
  });

  it("'never' returns only status, with 503 and no check output when a check fails", async () => {
    quiet();
    await withServer(
      { docs: false, health: { details: 'never' } },
      async (server) => {
        const res = await rawRequest(server, 'GET', '/api/health');
        expect(res.status).toBe(503);
        expect(JSON.parse(res.body)).toEqual({ status: 'fail' });
        expect(res.body).not.toContain('ECONNREFUSED');
        expect(res.body).not.toContain('database');
        expect(res.body).not.toContain('1.2.3');
      },
      (api) => api.addHealthCheck(new FailingCheck()),
    );
  });

  it("'always' returns the full document", async () => {
    quiet();
    await withServer(
      { docs: false, health: { details: 'always' } },
      async (server) => {
        const res = await rawRequest(server, 'GET', '/api/health');
        expect(res.status).toBe(503);
        const body = JSON.parse(res.body);
        expect(body.version).toBe('1.2.3');
        expect(body.releaseId).toBeDefined();
        expect(body.checks.database.output).toContain('ECONNREFUSED');
      },
      (api) => api.addHealthCheck(new FailingCheck()),
    );
  });
});

describe('defaults since 0.9.0', SLOW, () => {
  it('expose nothing: no docs, /health with status only, no metrics, and no warning', async () => {
    const { warn, log } = quiet();
    await withServer({}, async (server) => {
      for (const path of ['/api/docs', '/api/openapi.json', '/api/openapi.yaml', '/api/metrics']) {
        const res = await rawRequest(server, 'GET', path);
        expect({ path, status: res.status }).toEqual({ path, status: 404 });
        expect(isDocumentation(res.body)).toBe(false);
      }
      const health = await rawRequest(server, 'GET', '/api/health');
      expect(health.status).toBe(200);
      expect(JSON.parse(health.body)).toEqual({ status: 'pass' });
    });
    const warned = warn.mock.calls.map((call: unknown[]) => call.join(' ')).join('\n');
    expect(warned).not.toContain('issue #90');
    const output = log.mock.calls.map((call: unknown[]) => call.join(' ')).join('\n');
    expect(output).toContain('Operational endpoints: docs=off health.details=never metrics=off');
  });

  it('restore the previous behavior with two explicit options', async () => {
    quiet();
    await withServer({ docs: { access: 'public' }, health: { details: 'always' } }, async (server) => {
      expect((await rawRequest(server, 'GET', '/api/docs')).status).toBe(200);
      expect((await rawRequest(server, 'GET', '/api/openapi.json')).status).toBe(200);
      expect(JSON.parse((await rawRequest(server, 'GET', '/api/health')).body).version).toBe('1.2.3');
    });
  });
});

describe('startup log', SLOW, () => {
  function logged(log: ReturnType<typeof vi.spyOn>): string {
    return log.mock.calls.map((call: unknown[]) => call.join(' ')).join('\n');
  }

  it('reports the effective exposure and prints no URL for unregistered endpoints', async () => {
    const { log } = quiet();
    await withServer({ docs: false, health: { details: 'never' } }, async () => {});
    const output = logged(log);
    expect(output).toContain('Operational endpoints: docs=off health.details=never metrics=off');
    expect(output).toContain('/api/health');
    expect(output).not.toContain('/api/docs');
    expect(output).not.toContain('/api/openapi.json');
    expect(output).not.toContain('/api/openapi.yaml');
  });

  it('reports spec-only docs and enabled metrics', async () => {
    const { log } = quiet();
    await withServer(
      { docs: { access: 'public', ui: false }, health: { details: 'always' }, metricsEnabled: true },
      async () => {},
    );
    const output = logged(log);
    expect(output).toContain('Operational endpoints: docs=public(spec only) health.details=always metrics=public');
    expect(output).not.toContain('/api/docs');
    expect(output).toContain('/api/openapi.json');
    expect(output).toContain('/api/metrics');
  });
});

describe('invalid options fail closed', SLOW, () => {
  const invalid: Array<[string, Partial<ModularApiOptions>]> = [
    ['docs: true', { docs: true as unknown as false }],
    ['docs protected without authorize', { docs: { access: 'protected' } as unknown as false }],
    ['docs public with authorize', { docs: { access: 'public', authorize: () => ({ result: 'allow' }) } as unknown as false }],
    ['health details protected without authorize', { health: { details: { access: 'protected' } as unknown as 'never' } }],
    ['health details public', { health: { details: { access: 'public' } as unknown as 'never' } }],
    ['metrics protected with a non-function authorize', { metrics: { access: 'protected', authorize: 'x' } as unknown as false }],
    ['metrics with an empty path', { metrics: { access: 'public', path: ' ' } }],
    ['metrics combined with metricsEnabled', { metrics: { access: 'public' }, metricsEnabled: true }],
    ['metrics combined with metricsPath', { metrics: false, metricsPath: '/m' }],
    ['operationalChallenge empty', { operationalChallenge: ' ' }],
    ['operationalChallenge with a line break', { operationalChallenge: 'Bearer\r\nSet-Cookie: x=1' }],
    ['docs without access', { docs: { ui: true } as unknown as false }],
    ['docs.ui not boolean', { docs: { access: 'public', ui: 'no' } as unknown as false }],
    ['health.details unknown', { health: { details: 'when-authorized' as 'never' } }],
    ['health not an object', { health: 'never' as unknown as { details: 'never' } }],
  ];

  for (const [name, options] of invalid) {
    it(`throws in the constructor: ${name}`, () => {
      expect(() => new ModularApi(options)).toThrow(/\[modular_api\] (Invalid|`access: 'protected'` requires|`metrics` cannot)/);
    });
  }
});
