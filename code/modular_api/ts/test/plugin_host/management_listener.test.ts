// Optional management listener for the operational endpoints (issue #93).
import http from 'node:http';
import net, { type AddressInfo } from 'node:net';
import { afterEach, describe, expect, it, vi } from 'vitest';

import {
  HealthCheck,
  HealthCheckResult,
  Input,
  ModularApi,
  Output,
  type ModularApiOptions,
  type OperationalGuard,
  type Plugin,
  type PluginHost,
  type UseCase,
} from '../../src';

interface RawResponse {
  status: number;
  headers: http.IncomingHttpHeaders;
  body: string;
}

function get(server: http.Server, path: string, headers: Record<string, string> = {}): Promise<RawResponse> {
  const { port } = server.address() as AddressInfo;
  return new Promise((resolve, reject) => {
    const req = http.request({ host: '127.0.0.1', port, method: 'GET', path, headers, agent: false }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => (body += chunk));
      res.on('end', () => resolve({ status: res.statusCode ?? 0, headers: res.headers, body }));
    });
    req.on('error', reject);
    req.end();
  });
}

function closed(server: http.Server): Promise<void> {
  return server.listening ? new Promise((resolve) => server.once('close', () => resolve())) : Promise.resolve();
}

function close(server: http.Server): Promise<void> {
  return new Promise((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())));
}

/** Resolves with a port nobody listens on. */
function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const probe = net.createServer();
    probe.once('error', reject);
    probe.listen(0, '127.0.0.1', () => {
      const { port } = probe.address() as AddressInfo;
      probe.close(() => resolve(port));
    });
  });
}

function canBind(port: number): Promise<boolean> {
  return new Promise((resolve) => {
    const probe = net.createServer();
    probe.once('error', () => resolve(false));
    probe.listen(port, '127.0.0.1', () => probe.close(() => resolve(true)));
  });
}

class Ping extends Input {
  static fromJson(): Ping {
    return new Ping();
  }
  override toJson(): Record<string, unknown> {
    return {};
  }
  override toSchema(): Record<string, unknown> {
    return { type: 'object', properties: {} };
  }
}

class Pong extends Output {
  override get statusCode(): number {
    return 200;
  }
  override toJson(): Record<string, unknown> {
    return { ok: true };
  }
  override toSchema(): Record<string, unknown> {
    return { type: 'object', properties: { ok: { type: 'boolean' } } };
  }
}

class PingUseCase implements UseCase<Ping, Pong> {
  logger = undefined;
  constructor(readonly input: Ping) {}
  validate(): string | null {
    return null;
  }
  async execute(): Promise<Pong> {
    return new Pong();
  }
}

class FixedCheck extends HealthCheck {
  readonly name = 'database';
  constructor(private readonly status: 'pass' | 'fail' = 'pass') {
    super();
  }
  async check(): Promise<HealthCheckResult> {
    return new HealthCheckResult(this.status, { output: 'db output' });
  }
}

/** Counts its own shutdowns and serves one business route. */
class CountingPlugin implements Plugin {
  readonly manifest = {
    id: 'acme.counting',
    displayName: 'Counting',
    version: '1.0.0',
    hostApiVersion: '>=0.1.0 <0.2.0',
  };
  shutdowns = 0;
  setup(host: PluginHost): void {
    host.registerRoute({
      id: 'acme.hello',
      method: 'GET',
      path: '/hello',
      visibility: 'custom',
      handler: () => ({ status: 200, body: { hello: 'world' } }),
    });
  }
  shutdown(): void {
    this.shutdowns += 1;
  }
}

const OPS = { management: { port: 0 } } as const;

function build(options: ModularApiOptions = {}, plugin?: CountingPlugin): ModularApi {
  const api = new ModularApi({ basePath: '/api', title: 'Management', version: '4.0.0', ...options });
  api.addHealthCheck(new FixedCheck());
  api.module('demo', (m) => {
    m.usecase('ping', () => new PingUseCase(new Ping()), { inputClass: Ping, outputClass: Pong, method: 'GET' });
  });
  if (plugin) api.plugin(plugin);
  return api;
}

async function start(options: ModularApiOptions = {}, plugin?: CountingPlugin) {
  const api = build(options, plugin);
  const main = await api.serve({ port: 0, host: '127.0.0.1' });
  return { api, main, mgmt: api.managementServer as http.Server };
}

afterEach(() => {
  vi.restoreAllMocks();
});

const SLOW = { timeout: 30_000 };

describe('management listener', SLOW, () => {
  it('is off by default: nothing moves and there is no management server', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { api, main } = await start({ docs: { access: 'public' }, metrics: { access: 'public' }, health: { details: 'always' } });
    try {
      expect(api.managementServer).toBeUndefined();
      expect((await get(main, '/api/metrics')).status).toBe(200);
      expect((await get(main, '/api/docs')).status).toBe(200);
      expect(JSON.parse((await get(main, '/api/health')).body).version).toBe('4.0.0');
    } finally {
      await close(main);
    }
  });

  it('moves /metrics and the health details to the management listener', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start({ ...OPS, metrics: { access: 'public' }, health: { details: 'always' } });
    try {
      expect((await get(main, '/api/metrics')).status).toBe(404);
      const mainHealth = await get(main, '/api/health');
      expect(mainHealth.status).toBe(200);
      expect(JSON.parse(mainHealth.body)).toEqual({ status: 'pass' });
      const mgmtHealth = JSON.parse((await get(mgmt, '/api/health')).body);
      expect(mgmtHealth.version).toBe('4.0.0');
      expect(mgmtHealth.checks).toBeDefined();
      const metrics = await get(mgmt, '/api/metrics');
      expect(metrics.status).toBe(200);
      expect(metrics.body).toContain('http_requests_total');
    } finally {
      await close(main);
    }
  });

  it('keeps the 503 on the main /health when a check fails', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const api = new ModularApi({ basePath: '/api', ...OPS, health: { details: 'always' } });
    api.addHealthCheck(new FixedCheck('fail'));
    const main = await api.serve({ port: 0, host: '127.0.0.1' });
    try {
      const res = await get(main, '/api/health');
      expect(res.status).toBe(503);
      expect(JSON.parse(res.body)).toEqual({ status: 'fail' });
      expect((await get(api.managementServer!, '/api/health')).status).toBe(503);
    } finally {
      await close(main);
    }
  });

  it('moves the docs to the management listener by default', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start({ ...OPS, docs: { access: 'public' } });
    try {
      for (const path of ['/api/docs', '/api/openapi.json', '/api/openapi.yaml']) {
        expect((await get(main, path)).status).toBe(404);
        expect((await get(mgmt, path)).status).toBe(200);
      }
    } finally {
      await close(main);
    }
  });

  it('keeps the docs on the main listener with management.docs: false', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start({
      management: { port: 0, docs: false },
      docs: { access: 'public' },
      metrics: { access: 'public' },
    });
    try {
      for (const path of ['/api/docs', '/api/openapi.json', '/api/openapi.yaml']) {
        expect((await get(main, path)).status).toBe(200);
        expect((await get(mgmt, path)).status).toBe(404);
      }
      expect((await get(mgmt, '/api/metrics')).status).toBe(200);
    } finally {
      await close(main);
    }
  });

  it('serves business routes only on the main listener', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start(OPS, new CountingPlugin());
    try {
      expect((await get(main, '/api/demo/ping')).status).toBe(200);
      expect((await get(main, '/api/hello')).status).toBe(200);
      expect((await get(mgmt, '/api/demo/ping')).status).toBe(404);
      expect((await get(mgmt, '/api/hello')).status).toBe(404);
      expect((await get(mgmt, '/')).status).toBe(404);
    } finally {
      await close(main);
    }
  });

  it('serves the probes on both listeners, status-only on main', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start({ ...OPS, health: { details: 'always', probes: true } });
    try {
      for (const path of ['/api/health/live', '/api/health/ready']) {
        const onMain = await get(main, path);
        expect(onMain.status).toBe(200);
        expect(JSON.parse(onMain.body)).toEqual({ status: 'pass' });
        const onManagement = JSON.parse((await get(mgmt, path)).body);
        expect(onManagement.status).toBe('pass');
        expect(Object.keys(onManagement).length).toBeGreaterThan(1);
      }
    } finally {
      await close(main);
    }
  });

  it('does not register the probes on either listener when they are off', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start(OPS);
    try {
      expect((await get(main, '/api/health/live')).status).toBe(404);
      expect((await get(mgmt, '/api/health/live')).status).toBe(404);
    } finally {
      await close(main);
    }
  });

  it('enforces protected guards on the management listener', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const authorize: OperationalGuard = (req) => {
      const key = req.headers.get('x-api-key');
      if (key === undefined || key === null) return { result: 'unauthenticated', challenge: 'ApiKey realm="ops"' };
      return key === 'secret' ? { result: 'allow' } : { result: 'forbidden' };
    };
    const { main, mgmt } = await start({
      ...OPS,
      metrics: { access: 'protected', authorize },
      health: { details: { access: 'protected', authorize } },
    });
    try {
      const anonymous = await get(mgmt, '/api/metrics');
      expect(anonymous.status).toBe(401);
      expect(anonymous.headers['www-authenticate']).toBe('ApiKey realm="ops"');
      expect(anonymous.headers['cache-control']).toBe('no-store');
      expect((await get(mgmt, '/api/metrics', { 'x-api-key': 'nope' })).status).toBe(403);
      expect((await get(mgmt, '/api/metrics', { 'x-api-key': 'secret' })).status).toBe(200);

      const details = await get(mgmt, '/api/health', { 'x-api-key': 'secret' });
      expect(JSON.parse(details.body).version).toBe('4.0.0');
      expect(details.headers['cache-control']).toBe('no-store');
      expect(JSON.parse((await get(mgmt, '/api/health')).body)).toEqual({ status: 'pass' });
      // Main stays status-only, even for an allowed caller.
      expect(JSON.parse((await get(main, '/api/health', { 'x-api-key': 'secret' })).body)).toEqual({ status: 'pass' });
    } finally {
      await close(main);
    }
  });

  it('runs use() middlewares on main and not on management', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const seen: string[] = [];
    const api = build({ ...OPS, metrics: { access: 'public' } });
    api.use((req, _res, next) => {
      seen.push(req.path);
      next();
    });
    const main = await api.serve({ port: 0, host: '127.0.0.1' });
    try {
      await get(main, '/api/demo/ping');
      await get(api.managementServer!, '/api/metrics');
      await get(api.managementServer!, '/api/health');
      expect(seen).toEqual(['/api/demo/ping']);
    } finally {
      await close(main);
    }
  });

  it('still counts business traffic on main and never counts management traffic', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start({ ...OPS, metrics: { access: 'public' } });
    try {
      await get(main, '/api/demo/ping');
      await get(main, '/api/demo/ping');
      await get(mgmt, '/api/demo/ping'); // 404 on management: not counted
      const body = (await get(mgmt, '/api/metrics')).body;
      const lines = body.split('\n').filter((line) => line.startsWith('http_requests_total{'));
      expect(lines).toHaveLength(1);
      expect(lines[0]).toContain('route="/api/demo/ping"');
      expect(lines[0]).toMatch(/ 2$/);
      expect(body).not.toContain('route="/api/metrics"');
    } finally {
      await close(main);
    }
  });

  it('rejects before binding when the management port equals the main port', async () => {
    const port = await freePort();
    const api = build({ management: { port } });
    await expect(api.serve({ port, host: '127.0.0.1' })).rejects.toThrow(/management\.port .* must differ/);
    expect(await canBind(port)).toBe(true);
  });

  it('allows port 0 on both listeners', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const { main, mgmt } = await start(OPS);
    try {
      expect((mgmt.address() as AddressInfo).port).not.toBe((main.address() as AddressInfo).port);
    } finally {
      await close(main);
    }
  });

  it('rejects, frees the main port and shuts the plugins down when the management port is in use', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const blocker = net.createServer();
    await new Promise<void>((resolve) => blocker.listen(0, '127.0.0.1', resolve));
    const busy = (blocker.address() as AddressInfo).port;
    const mainPort = await freePort();
    const plugin = new CountingPlugin();
    const api = build({ management: { port: busy } }, plugin);
    try {
      await expect(api.serve({ port: mainPort, host: '127.0.0.1' })).rejects.toMatchObject({ code: 'EADDRINUSE' });
      expect(api.managementServer).toBeUndefined();
      expect(await canBind(mainPort)).toBe(true);
      expect(plugin.shutdowns).toBe(1);
    } finally {
      await new Promise((resolve) => blocker.close(resolve));
    }
  });

  it('closing the main server closes the management server, and shuts down once', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const plugin = new CountingPlugin();
    const { main, mgmt } = await start(OPS, plugin);
    const mgmtClosed = closed(mgmt);
    await close(main);
    await mgmtClosed;
    expect(mgmt.listening).toBe(false);
    await vi.waitFor(() => expect(plugin.shutdowns).toBe(1));
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(plugin.shutdowns).toBe(1);
  });

  it('closing the management server closes the main server, and shuts down once', async () => {
    vi.spyOn(console, 'log').mockImplementation(() => {});
    const plugin = new CountingPlugin();
    const { main, mgmt } = await start(OPS, plugin);
    const mainClosed = closed(main);
    await close(mgmt);
    await mainClosed;
    expect(main.listening).toBe(false);
    await vi.waitFor(() => expect(plugin.shutdowns).toBe(1));
    await new Promise((resolve) => setTimeout(resolve, 50));
    expect(plugin.shutdowns).toBe(1);
  });

  it.each([
    [{ port: -1 }, 'management.port'],
    [{ port: 65536 }, 'management.port'],
    [{ port: 1.5 }, 'management.port'],
    [{ port: '9464' }, 'management.port'],
    [{}, 'management.port'],
    [{ port: 9464, host: '' }, 'management.host'],
    [{ port: 9464, host: 7 }, 'management.host'],
    [{ port: 9464, docs: 'yes' }, 'management.docs'],
    ['9464', 'management'],
    [true, 'management'],
    [null, 'management'],
  ])('throws at construction for %j', (value, option) => {
    expect(() => new ModularApi({ management: value as never })).toThrow(
      new RegExp(`\\[modular_api\\] Invalid \`${option.replace('.', '\\.')}\` option`),
    );
  });

  it('prints the management address and where each endpoint is served', async () => {
    const lines: string[] = [];
    vi.spyOn(console, 'log').mockImplementation((line: unknown) => void lines.push(String(line)));
    const { main, mgmt } = await start({
      management: { port: 0 },
      docs: { access: 'public' },
      metrics: { access: 'public' },
      health: { probes: true },
    });
    try {
      const mainBase = `http://localhost:${(main.address() as AddressInfo).port}`;
      const mgmtBase = `http://127.0.0.1:${(mgmt.address() as AddressInfo).port}`;
      expect(lines).toContain(`Management listener → ${mgmtBase}`);
      expect(lines.some((l) => l.startsWith('Operational endpoints:') && l.endsWith('management=127.0.0.1:0'))).toBe(true);
      expect(lines).toContain(`Health → ${mainBase}/api/health (status only)`);
      expect(lines).toContain(`Readiness → ${mainBase}/api/health/ready (status only)`);
      expect(lines).toContain(`Health → ${mgmtBase}/api/health`);
      expect(lines).toContain(`Metrics → ${mgmtBase}/api/metrics`);
      expect(lines).toContain(`Docs  → ${mgmtBase}/api/docs`);
      expect(lines).toContain(`OpenAPI JSON → ${mgmtBase}/api/openapi.json`);
      expect(lines.filter((l) => l.includes(mainBase) && /Metrics|Docs|OpenAPI/.test(l))).toEqual([]);
    } finally {
      await close(main);
    }
  });

  it('prints the docs under the main address when management.docs is false', async () => {
    const lines: string[] = [];
    vi.spyOn(console, 'log').mockImplementation((line: unknown) => void lines.push(String(line)));
    const { main } = await start({ management: { port: 0, docs: false }, docs: { access: 'public' } });
    try {
      const mainBase = `http://localhost:${(main.address() as AddressInfo).port}`;
      expect(lines).toContain(`Docs  → ${mainBase}/api/docs`);
    } finally {
      await close(main);
    }
  });

  it('leaves the exported OpenAPI document unchanged', async () => {
    const plain = await build({ docs: { access: 'public' }, metrics: { access: 'public' } }, new CountingPlugin()).exportOpenApi();
    const managed = await build(
      { docs: { access: 'public' }, metrics: { access: 'public' }, management: { port: 9464 } },
      new CountingPlugin(),
    ).exportOpenApi();
    expect(managed).toBe(plain);
  });
});
