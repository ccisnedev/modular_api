# modular-api

Use-case centric toolkit for building modular APIs with Express.  
Define `UseCase` classes (input → validate → execute → output), connect them to HTTP routes, and get automatic Swagger/OpenAPI documentation.

> Also available in **Dart**: [modular_api](https://pub.dev/packages/modular_api) · **Python**: [macss-modular-api](https://pypi.org/project/macss-modular-api/)

---

## Quick start

```ts
import { ModularApi, ModuleBuilder } from '@macss/modular-api';

// ─── Module builder (separate file in real projects) ──────────
function buildGreetingsModule(m: ModuleBuilder): void {
  m.usecase('hello', HelloWorld.fromJson);
}

// ─── Server ───────────────────────────────────────────────────
const api = new ModularApi({ basePath: '/api' });

api.module('greetings', buildGreetingsModule);

api.serve({ port: 8080 });
```

```bash
curl -X POST http://localhost:8080/api/greetings/hello \
  -H "Content-Type: application/json" \
  -d '{"name":"World"}'
```

```json
{ "message": "Hello, World!" }
```

**Docs** → `http://localhost:8080/api/docs` _(when `docs` is enabled)_
**Health** → `http://localhost:8080/api/health`
**OpenAPI JSON** → `http://localhost:8080/api/openapi.json` _(also /api/openapi.yaml; when `docs` is enabled)_
**Metrics** → `http://localhost:8080/api/metrics` _(opt-in)_

See `example/example.ts` for the full implementation including Input, Output, UseCase with `validate()`, and the builder.

### JSON body limit

Set `jsonBodyLimit` in `ModularApiOptions` to configure the JSON parser installed by
`serve()`. It accepts a size string such as `'1mb'` or a number of bytes:

```ts
const api = new ModularApi({
  basePath: '/api',
  jsonBodyLimit: '1mb', // Equivalent to 1_048_576 bytes.
});
api.module('greetings', buildGreetingsModule);
await api.serve({ port: 8080 });
```

Omitting the option or passing `undefined` keeps the default `'100kb'` (102,400
bytes). The limit measures UTF-8 body bytes, applies only to bodies handled by the
JSON parser, and is independent for each `ModularApi` instance. A use case can
declare its own limit, which overrides the instance value for that use case only:

```ts
m.usecase('verify', Verify.fromJson, {
  inputClass: VerifyInput,
  outputClass: VerifyOutput,
  jsonBodyLimit: '2mb',
});
```

Oversized bodies are answered `413 {"error":"Request body too large"}`. See
[Request body size limit](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/modules-usecases-dtos.md#request-body-size-limit).

### Strict routing (since 0.8.0)

A use case is reachable only through its canonical path, as in the Dart and Python
SDKs:

- A different case (`/API/Payments/Execute`) does not resolve: 404.
- Repeated slashes (`/api/payments//execute`) and a trailing slash
  (`/api/payments/execute/`, except `/`) are answered `404 {"error":"Not found"}`
  right after the `preRouting` plugin slot, before any middleware registered with
  `use()`, the `preHandler` slot and the routes. Like logging and tracing,
  `preRouting` sees every request, so metrics count those 404s.

Before 0.8.0 Express resolved those variants to the use case, so a middleware that
compared `req.path` exactly (an auth check, for example) could be bypassed (issue #47).

**Migration:** clients must call the exact path shown in the OpenAPI document. If you
need time to fix them, `new ModularApi({ strictRouting: false })` restores the 0.7.x
behaviour and logs a deprecation warning at startup; the option will be removed in a
future minor.

### Operational endpoint exposure (since 0.8.4)

Decide explicitly whether the API serves its documentation and the detail of `/health`
(issue #90, [ADR-0007](https://github.com/ccisnedev/modular_api/blob/main/docs/adr/0007-secure-by-default-operational-endpoints.md)):

```ts
const api = new ModularApi({
  basePath: '/api',
  docs: config.isDevelopment ? { access: 'public' } : false,
  health: { details: 'never' }, // /health returns only {"status": ...}
});
```

- `docs: false` does not register `/docs`, `/openapi.json` or `/openapi.yaml`.
  `{ access: 'public', ui: false }` serves the spec without Swagger UI.
- `health.details: 'never'` keeps `/health` public for probes but hides the version,
  the release id and every check's output. `'always'` returns the full document.
- Since 0.9.2, `health: { probes: true }` adds `/health/live` (never runs the checks, so a
  dependency outage does not restart every replica) and `/health/ready` (runs them, 200/503).
  See [Liveness and readiness probes](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#liveness-and-readiness-probes-since-092).
- **Since 0.9.0 the defaults are `docs: false` and `health.details: 'never'`**: an API
  exposes no documentation and no health detail unless configured to. See the
  [migration guide](https://github.com/ccisnedev/modular_api/blob/main/docs/migration/0.8-to-0.9.md).
- Since 0.8.5, `docs`, `health.details` and `metrics` accept
  `{ access: 'protected', authorize }`. The guard receives an `OperationalRequest`
  (method, path, case-insensitive headers, direct-peer `remoteAddress`) and returns
  `allow`, `unauthenticated` (401 with a `WWW-Authenticate` challenge), `forbidden` (403)
  or `notfound` (404). `metrics: { access, path? }` replaces the deprecated
  `metricsEnabled` and `metricsPath`.
- Since 0.9.3, `management: { port, host = '127.0.0.1', docs = true }` serves `/metrics`, the detail
  of `/health` and the docs from a second listener (`api.managementServer`); the main listener keeps a
  status-only `/health`. A separate port is not a security control by itself: restrict it with network
  controls. See [Management listener](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#management-listener-since-093).

```ts
const opsKey: OperationalGuard = (req) =>
  req.headers.get('x-ops-key') === process.env.OPS_KEY
    ? { result: 'allow' }
    : { result: 'unauthenticated', challenge: 'ApiKey realm="ops"' };

new ModularApi({
  docs: { access: 'protected', ui: false, authorize: opsKey },
  health: { details: { access: 'protected', authorize: opsKey } },
  metrics: { access: 'protected', authorize: opsKey },
});
```

See [Exposure](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#exposure).

### Export the OpenAPI document (since 0.9.1)

`exportOpenApi()` returns the same document `/openapi.json` serves, plugin routes included,
without starting the server and without enabling `docs`. Use it to publish the contract as a
build artifact:

```ts
// scripts/export-openapi.ts — builds the same ModularApi as the server, without serve()
import { writeFile } from 'node:fs/promises';
import { buildApi } from '../src/api';

const api = buildApi();
await writeFile('openapi.json', await api.exportOpenApi());
await writeFile('openapi.yaml', await api.exportOpenApi({ format: 'yaml' }));
```

- Plugin `setup()` and `shutdown()` run; `validate()` does not, so no database is needed.
- `servers` comes from the option or the constructor. With neither, the document has no
  `servers` entry (the served one defaults to `http://localhost:<port>`).

---

## Features

- `UseCase<I, O>` — pure business logic, no HTTP concerns
- `Input` / `Output` — DTOs with automatic OpenAPI schema generation via `@Field` decorators
- `Output.statusCode` — custom HTTP status codes per response
- `UseCaseException` — structured error handling (status code, message, error code, details)
- `ModularApi` + `ModuleBuilder` — module registration and routing
- Constructor-based unit testing with fake dependency injection
- `cors()` middleware — built-in CORS support
- All public endpoints resolve under the configured `basePath`.
- Swagger UI at `/{basePath}/docs` — auto-generated from registered use cases (opt-in, see `docs`)
- OpenAPI spec at `/{basePath}/openapi.json` and `/{basePath}/openapi.yaml` — raw spec download (opt-in, see `docs`)
- Health check at `GET /{basePath}/health` — [IETF Health Check Response Format](doc/health_check_guide.md)
- Prometheus metrics at `GET /{basePath}/metrics` — [Prometheus exposition format](doc/metrics_guide.md)
- Structured JSON logging — Loki/Grafana compatible, [request-scoped with trace_id](doc/logger_guide.md)
- All endpoints default to `POST` (configurable per use case)
- Full TypeScript declarations (`.d.ts`) included

---

## Plugin host

The public plugin contract is available from the package exports and is already
used by the official health, metrics, OpenAPI, and docs plugins.

Current lifecycle behavior:

- `api.plugin(...)` registers a plugin instance without running setup yet
- `setup(host)` runs during `serve()` in dependency order
- `validate(host)` runs after registration freeze and can abort startup
- `shutdown()` runs in reverse setup order on normal shutdown and on partial
  startup rollback
- plugin routes always resolve under the configured `basePath`
- all three public middleware slots are active with deterministic ordering

```ts
import {
  ModularApi,
  type Plugin,
  type PluginHost,
  type PluginManifest,
} from '@macss/modular-api';

class HelloPlugin implements Plugin {
  readonly manifest: PluginManifest = {
    id: 'acme.hello',
    displayName: 'Hello Plugin',
    version: '0.1.0',
    hostApiVersion: '>=0.1.0 <0.2.0',
  };

  setup(host: PluginHost): void {
    host.registerRoute({
      id: 'hello-plugin',
      method: 'GET',
      path: '/hello-plugin',
      visibility: 'custom',
      // Optional OpenAPI Operation object — when present, the official
      // OpenApiPlugin merges the route into /openapi.json and /docs (ADR-0003).
      openapi: {
        summary: 'Hello from a plugin route',
        responses: { '200': { description: 'OK' } },
      },
      handler: () => ({
        status: 200,
        body: { ok: true, basePath: host.metadata().basePath },
      }),
    });
  }

  validate() {
    return [];
  }
}

const api = new ModularApi({ basePath: '/api' }).plugin(new HelloPlugin());
await api.serve({ port: 8080 });
```

---

## Installation

```bash
npm install @macss/modular-api
```

If you use `SqlServerMetadataReader` for SQL Server introspection, install `mssql` explicitly:

```bash
npm install @macss/modular-api mssql
```

---

## Error handling

```ts
async execute() {
  const user = await repository.findById(this.input.userId);
  if (!user) {
    throw new UseCaseException({
      statusCode: 404,
      message: 'User not found',
      errorCode: 'USER_NOT_FOUND',
    });
  }
  return new GetUserOutput(user);
}
```

```json
{ "error": "USER_NOT_FOUND", "message": "User not found" }
```

---

## Testing

Write true unit tests by injecting fake dependencies directly through the constructor.
No HTTP server or real infrastructure needed.

```ts
import { describe, it, expect, beforeEach } from 'vitest';
import { UseCaseException } from '@macss/modular-api';

// ─── Fake ────────────────────────────────────────────────────
class FakeGreetingRepository implements GreetingRepository {
  saved: string[] = [];

  async save(name: string): Promise<void> {
    this.saved.push(name);
  }
}

// ─── Tests ───────────────────────────────────────────────────
describe('SayHello', () => {
  let fakeRepo: FakeGreetingRepository;

  beforeEach(() => {
    fakeRepo = new FakeGreetingRepository();
  });

  it('greets correctly', async () => {
    const usecase = new SayHello(new SayHelloInput('World'), { repository: fakeRepo });

    expect(usecase.validate()).toBeNull();

    const output = await usecase.execute();

    expect(output.message).toBe('Hello, World!');
    expect(fakeRepo.saved).toContain('World');
  });

  it('rejects empty name', () => {
    const usecase = new SayHello(new SayHelloInput(''), { repository: fakeRepo });

    expect(usecase.validate()).not.toBeNull();
  });

  it('throws UseCaseException when repo fails', async () => {
    const failingRepo = {
      save: async () => {
        throw new Error('DB error');
      },
    };

    const usecase = new SayHello(new SayHelloInput('World'), { repository: failingRepo });

    await expect(usecase.execute()).rejects.toThrow(UseCaseException);
  });
});
```

For integration tests against real infrastructure, use `UseCase.fromJson()` directly
(no helper wrapper needed):

```ts
it('integration — end to end with real DB', async () => {
  const usecase = SayHello.fromJson({ name: 'World' });
  const output = await usecase.execute();
  expect(output.message).toBe('Hello, World!');
});
```

See [doc/testing_guide.md](doc/testing_guide.md) for the full guide.

---

## Architecture

```
HTTP Request → ModularApi → Module → UseCase → Business Logic → Output → HTTP Response
```

- **UseCase layer** — pure logic, independent of HTTP
- **HTTP adapter** — turns a UseCase into an Express RequestHandler
- **Middlewares** — cross-cutting concerns (CORS, logging)
- **Swagger UI** — documentation served automatically

---

## License

MIT © [ccisne.dev](https://ccisne.dev)
