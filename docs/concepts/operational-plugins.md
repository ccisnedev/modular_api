# Operational Plugins

Health, metrics, OpenAPI, and docs are provided by official plugins that use the
same public plugin contract as third-party plugins. All of them are mounted
**under the configured `basePath`** — there are no operational endpoints at the
server root.

| Endpoint | Method | Path (example with `basePath: '/api/v1'`) | Default |
|---|---|---|---|
| Health | GET | `/api/v1/health` | always on; detail controlled by `health.details` |
| Liveness / readiness | GET | `/api/v1/health/live`, `/api/v1/health/ready` | opt-in (`health.probes`) |
| Swagger UI / docs | GET | `/api/v1/docs` | on unless `docs` turns it off (off from 0.9.0) |
| OpenAPI JSON | GET | `/api/v1/openapi.json` | same as docs |
| OpenAPI YAML | GET | `/api/v1/openapi.yaml` | same as docs |
| Metrics | GET | `/api/v1/metrics` | opt-in (`metricsEnabled: true`) |

With [`management`](#management-listener-since-093) set, the metrics, the docs and the health details are
served by a second listener; the main one keeps a status-only `/health`.

Whether docs and health details are exposed is an explicit decision of each API; see
[Exposure](#exposure) below.

**Tracing is deliberately absent from this table.** It is the framework's third
observability signal, but it has no endpoint: spans leave through an exporter the
application configures, not over HTTP. It is also not a plugin — the server span
has to sit *outside* every plugin middleware slot, and a plugin registers *into* a
slot by definition. See [ADR-0005](../adr/0005-tracing-in-core-speaking-otlp.md)
amendment A7, and the
[observability guide](../guides/observability.md#distributed-tracing) for setup.

## Migration note (pre-0.4.7 consumers)

Early 0.4.x versions (up to 0.4.4) served these endpoints at the server root
(`/health`, `/docs`, `/metrics`). Since 0.4.7 they resolve under the `basePath`.
After upgrading:

- Point container/orchestrator healthchecks to `{basePath}/health`
  (e.g. `/api/v1/health`), not `/health`.
- Update Prometheus scrape configs to `{basePath}/metrics`.
- Update any bookmark or reverse-proxy rule for `/docs` and `/openapi.json`.

See also [migration/0.4-to-0.5.md](../migration/0.4-to-0.5.md) and
[pitfalls.md](../pitfalls.md).

## Exposure

Documentation and specifications are useful during development and for APIs published to third
parties. For a private API they disclose its full contract to anyone who can reach the port, and
`/health` details can disclose versions and dependency errors. Exposure is therefore configured
explicitly ([ADR-0007](../adr/0007-secure-by-default-operational-endpoints.md), issue #90).

```ts
// TypeScript
new ModularApi({
  docs: false,                                   // /docs, /openapi.json, /openapi.yaml not registered
  // docs: { access: 'public' },                 // UI + JSON + YAML
  // docs: { access: 'public', ui: false },      // JSON + YAML only
  health: { details: 'never' },                  // /health returns only {"status": ...}
  // health: { details: 'always' },              // version, releaseId and every check
});
```

```dart
// Dart
ModularApi(
  docs: const DocsExposure.off(),                // or DocsExposure.public(ui: false)
  health: const HealthOptions(details: HealthDetails.never),
);
```

```python
# Python
ModularApi(
    docs=False,                                  # or DocsExposure(ui=False)
    health=HealthOptions(details="never"),
)
```

- `docs` applies to the three documentation routes together. When it is off they are **not
  registered**, so every path variant (`/docs/`, `/DOCS`, `//docs`, `%2Fdocs`, ...) answers 404.
- `/health` is always registered and public, because probes and load balancers call it without
  credentials. With `details: 'never'` a failing check still answers 503, but its name and output
  are not in the body.
- An invalid value (for example `docs: true`) stops the API at construction; it never falls back
  to public.
- The startup log shows the effective exposure, e.g.
  `Operational endpoints: docs=off health.details=never metrics=off`.

**Defaults.** Since 0.9.0 the defaults are `docs: false` and `health.details: 'never'`, with no
warning. In 0.8.4 and 0.8.5 an unset option kept the docs public and the full health document and
logged a deprecation warning. To keep that behavior, set `docs: { access: 'public' }` and
`health: { details: 'always' }` (see the [migration guide](../migration/0.8-to-0.9.md)). To enable docs only in
development, set `docs` from your own configuration; the framework does not infer it from the
environment.

With docs off, the running service does not serve its contract. Export it at build time instead
(see [Exporting the document](#exporting-the-document-since-091)), or generate clients against a
development deployment with docs enabled.

### Protected access (since 0.8.5)

`docs`, `health.details` and `metrics` also accept `access: 'protected'` with an `authorize` guard
that the application supplies, so the framework does not impose an auth scheme:

```ts
// TypeScript
import type { OperationalGuard } from '@macss/modular-api';

const opsKey: OperationalGuard = (req) =>
  req.headers.get('x-ops-key') === process.env.OPS_KEY
    ? { result: 'allow' }
    : { result: 'unauthenticated', challenge: 'ApiKey realm="ops"' };

new ModularApi({
  docs: { access: 'protected', ui: false, authorize: opsKey },
  health: { details: { access: 'protected', authorize: opsKey } },
  metrics: { access: 'protected', authorize: scraperGuard },   // a credential for the scraper only
  operationalChallenge: 'Bearer realm="ops"',                  // used when a guard gives none
});
```

```dart
// Dart
ModularApi(
  docs: DocsExposure.protected(authorize: opsKey, ui: false),
  health: HealthOptions.protected(authorize: opsKey),
  metrics: MetricsExposure.protected(authorize: scraperGuard),
);
```

```python
# Python
ModularApi(
    docs=DocsExposure(access="protected", authorize=ops_key, ui=False),
    health=HealthOptions(details=ProtectedAccess(authorize=ops_key)),
    metrics=MetricsExposure(access="protected", authorize=scraper_guard),
)
```

| Guard result | Response |
|---|---|
| `allow` | The endpoint |
| `unauthenticated` | 401 with `WWW-Authenticate: <challenge>` (the guard's, else `operationalChallenge`; with neither, 500: a 401 is never sent without the header) |
| `forbidden` | 403, no `WWW-Authenticate`. Use it for protections that are not credentials, such as an IP allowlist |
| `notfound` | The same 404 as a path that does not exist |
| The guard throws or returns something else | 500, no content |

- Every answer of a protected endpoint carries `Cache-Control: no-store`.
- `/health` with protected details never answers 401/403/404: callers the guard does not allow get
  the `status`-only document with the normal 200/503, so probes need no credentials.
- The guard receives an `OperationalRequest`: `method`, `path` (no query string), `headers`
  (case-insensitive; `get` returns the first value, `getAll` every value) and `remoteAddress`.
  `remoteAddress` is the direct TCP peer and never comes from `X-Forwarded-For`: behind a proxy it
  is the proxy's address. In Python, `serve()` disables uvicorn's `proxy_headers`; if you run the
  app from `build()` under your own server, do the same before relying on `remoteAddress`.
- For mTLS, terminate it at a proxy that sets a verified identity header and strips any copy sent
  by the client; the guard checks that header and that `remoteAddress` is the proxy.
- Swagger UI fetches the spec from the browser, which sends cookies and Basic credentials but not
  custom headers. With a header token, use `ui: false` and fetch the spec with the token.
- `metricsEnabled` and `metricsPath` still work (public metrics) but are deprecated in favor of
  `metrics: { access, path }`; they cannot be combined with `metrics`.

## Health check endpoint

`GET {basePath}/health` returns an
[IETF Health Check Response](https://datatracker.ietf.org/doc/html/draft-inadarei-api-health-check)
with `Content-Type: application/health+json`.

With `health.details: 'always'` (the default until 0.9.0; since then `'never'`, which returns
only `{"status": "pass"}`) and no registered checks it responds 200 with:

```json
{ "status": "pass", "version": "1.0.0", "releaseId": "1.0.0-debug", "checks": {} }
```

`version` and `releaseId` come from the `ModularApi` constructor. The release id is
resolved in this order:

1. Explicit `releaseId` constructor option.
2. `RELEASE_ID` environment variable.
3. Fallback `${version}-debug`.

### Registering checks

Extend `HealthCheck` and call `addHealthCheck`:

```ts
import { ModularApi, HealthCheck, HealthCheckResult } from '@macss/modular-api';

class DatabaseHealthCheck extends HealthCheck {
  readonly name = 'database';

  async check(): Promise<HealthCheckResult> {
    await db.ping();
    return new HealthCheckResult('pass');
  }
}

const api = new ModularApi({ basePath: '/api/v1', version: '1.0.0' })
  .addHealthCheck(new DatabaseHealthCheck());
```

Each check provides:

| Member | Description |
|---|---|
| `name` | Key in the `checks` map (e.g. `"database"`) |
| `check()` | Async method returning a `HealthCheckResult` (`'pass'`, `'warn'`, `'fail'`, optional `output` message) |
| `timeout` | Optional getter, default 5000 ms |

`responseTime` is measured and injected by the framework.

### Aggregation

All checks run in parallel; the overall status is worst-status-wins:

| Check results | Overall status | HTTP code |
|---|---|---|
| All `pass` | `pass` | 200 |
| Any `warn`, none `fail` | `warn` | 200 |
| Any `fail` | `fail` | 503 |

A check that throws or exceeds its timeout is marked `fail`.

### Liveness and readiness probes (since 0.9.2)

Orchestrators ask two different questions. A failed **liveness** probe restarts the container; a
failed **readiness** probe only takes it out of the load balancer. If `/health` (which runs every
dependency check) is the liveness probe and a shared database goes down, every replica is restarted
in a loop, and restarting does not bring the database back (issue #92).

`health: { probes: true }` registers two more endpoints (default `false`: neither is registered):

| Endpoint | Runs the checks | Status |
|---|---|---|
| `{basePath}/health/live` | Never | Always 200 `{"status": "pass"}` while the process can answer |
| `{basePath}/health/ready` | Yes, like `/health` | 200 / 503, mapped like `/health` |

- `/health` keeps its behavior, so existing probe configurations do not change.
- Both endpoints are public and follow `health.details`: with `'never'` they return only `status`;
  with `'always'` (or a guard that allows the caller) `/health/live` adds `version` and
  `releaseId` and `/health/ready` returns the full document.
- They are excluded from HTTP metrics and request logging, like `/health`.

```yaml
# Kubernetes
livenessProbe:
  httpGet: { path: /api/v1/health/live, port: 8080 }
readinessProbe:
  httpGet: { path: /api/v1/health/ready, port: 8080 }
```

## Docs and OpenAPI endpoints

The docs UI (`{basePath}/docs`) renders the spec served at
`{basePath}/openapi.json` (also available as `.yaml`). The spec is generated from
the registered use cases plus, since 0.5.0, any plugin routes that declare an
`openapi` operation (visibility `custom` or `transport` — see
[plugin-host.md](plugin-host.md) and ADR-0003).

The `servers` constructor option controls the OpenAPI `servers` list (shown in the
"Try it out" dropdown); when omitted, `serve()` generates
`[{ url: 'http://localhost:{port}' }]`.

### Exporting the document (since 0.9.1)

The document can be produced without starting the server (issue #91), for example in a build or
release pipeline. Plugin routes are part of the contract (ADR-0003) and only exist after each
plugin's `setup()`, so calling the spec builder directly would miss them. The export runs the same
assembly as `serve()`, on a plugin host that never listens:

| SDK | Call |
|---|---|
| TypeScript | `await api.exportOpenApi({ format: 'json' \| 'yaml', servers? })` |
| Dart | `await api.exportOpenApi(format: OpenApiFormat.json \| OpenApiFormat.yaml, servers: ...)` |
| Python | `api.export_openapi(format="json" \| "yaml", servers=None)` (synchronous; a plugin with an async `shutdown` needs it called outside a running event loop) |

- The result is identical to what `/openapi.json` or `/openapi.yaml` serves for the same
  configuration, and operational routes are excluded the same way.
- It does not require `docs` to be enabled and opens no port.
- Plugin `setup()` and `shutdown()` run; `validate()` does not, so no database is needed.
- `servers` comes from the export option or the constructor. With neither, the document has no
  `servers` entry instead of a guessed `localhost` URL.

## Management listener (since 0.9.3)

By default every endpoint is served by the main listener. `management` serves the operational
endpoints from a second listener, so they can be bound to another interface or port than the business
API (issue #93). It is off by default: with `management: false` nothing changes.

```ts
new ModularApi({
  basePath: '/api',
  health: { details: 'always', probes: true },
  metrics: { access: 'public' },
  docs: { access: 'public' },
  management: {
    port: 9464,            // required; 0 asks the OS for a free port
    host: '127.0.0.1',     // default; any other interface is an explicit decision
    docs: true,            // default; false keeps /docs and the OpenAPI document on the main listener
  },
});
```

`serve()` still returns the main server. The management server is available afterwards as the
read-only `api.managementServer` (useful with `port: 0`: `api.managementServer.address()`).
Paths keep the `basePath` on both listeners, so moving an endpoint only changes the port. The access of
each endpoint (`public`, `protected` with a guard, `health.details`) applies unchanged on the management
listener.

| Endpoint | Main listener | Management listener |
|---|---|---|
| Business routes and plugin routes that are not operational | served | 404 |
| `/health` | status only: `{"status": ...}`, 200/503, whatever `health.details` says | follows `health.details` (full document, guards, no-store) |
| `/health/live`, `/health/ready` (with `health.probes`) | status only | follows `health.details` |
| `/metrics` | 404 | served, with its access |
| `/docs`, `/openapi.json`, `/openapi.yaml` | 404 with `management.docs: true` (default); served with `docs: false` | served with `management.docs: true`; 404 with `docs: false` |

Other plugin routes registered with `visibility: 'operational'` move to the management listener
together with the official ones.

A status-only `/health` stays on the main listener on purpose: a health check that only reaches the
management port can report `pass` while the main listener is stuck. The orchestrator keeps probing the
port that serves traffic.

### Kubernetes probes and Prometheus scraping

Probe the main port, scrape the management port:

```yaml
livenessProbe:
  httpGet: { path: /api/health/live, port: 8080 }
readinessProbe:
  httpGet: { path: /api/health/ready, port: 8080 }
```

```yaml
# Prometheus scrape config
scrape_configs:
  - job_name: my-api
    metrics_path: /api/metrics
    static_configs:
      - targets: ['my-api:9464']
```

Binding `management.host` to `0.0.0.0` is needed for Prometheus to reach a pod; do it only together
with the network controls below.

> **A separate port is not a security control by itself.** Anyone who can reach the management port
> can reach what is served there. Pair it with network controls: a Kubernetes `NetworkPolicy` that
> admits only the scraper, a firewall rule, or the default `127.0.0.1` binding. Use `access: 'protected'`
> when the endpoint must also check the caller.

### Lifecycle

- `management.port` equal to the main port (other than `0`) makes `serve()` reject before anything is
  bound.
- If the management port cannot be bound (for example `EADDRINUSE`), `serve()` rejects, the main
  listener is closed again and the plugins shut down once.
- Closing either server closes the other. Closing the main server stops it first and then closes the
  management listener; closing the management server closes the main one once it has drained.
  Plugin and tracing shutdown run exactly once.

### What runs on the management listener

Only the framework's own pipeline: request logging (operational routes are already excluded from the
logs, so only stray requests show up) and the operational routes.

- Middlewares registered with `use()` do **not** run there, nor do plugin middlewares and tracing. No
  application authentication, CORS or rate limiting applies: protect the endpoints with the exposure
  controls above and the network.
- The metrics middleware does not run there either, so management traffic is never counted. Business
  traffic on the main listener is still counted and is what `/metrics` reports.
- `exportOpenApi()` is unaffected: it opens no listener and the contract excludes operational routes.

### Dart and Python

The behavior is the same in the three SDKs; the option and the lifecycle surface follow each language.

```dart
// Dart
final api = ModularApi(
  basePath: '/api',
  metrics: const MetricsExposure.public(),
  management: const ManagementListener(port: 9464), // host '127.0.0.1', docs true
);
final main = await api.serve(port: 8080);
final management = api.managementServer; // HttpServer?, set once serve() completes
```

- Dart: `management: null` (the default) is off. Invalid values throw `ArgumentError` at construction,
  and so does a non-zero port equal to the main one at `serve()`. A bind failure rethrows the
  `SocketException` after closing the main server. Closing either returned server closes both, main
  first, and runs shutdown once.

```python
# Python
api = ModularApi(
    base_path="/api",
    metrics=MetricsExposure(),
    management=ManagementListener(port=9464),  # host "127.0.0.1", docs True
)
api.serve(port=8080)  # runs both listeners in one event loop

# Under your own ASGI server instead of serve():
app = api.build()                    # main app; plugins are set up once, here
management_app = api.build_management()  # run it on its own port, proxy headers disabled
```

- Python: `management=None` (the default) is off. Invalid values raise `ValueError` at construction.
  `serve()` raises `ValueError` for a non-zero port equal to the main one, before anything is bound,
  and `OSError` when a port cannot be bound; the main server is stopped and the plugins shut down once.
  Both uvicorn servers run with `proxy_headers=False`, and when either ends both stop, main first.
- `build_management()` returns the management app prepared by the latest `build()`. It raises
  `RuntimeError` when `management` is not set or `build()` has not run. Plugin shutdown belongs to the
  main app's lifespan; the management app has none, so stop it together with the main app.
- Neither Dart nor Python has the strict-routing option, so no canonical-path handling runs on their
  management listener.

## Metrics endpoint

`GET {basePath}/metrics` (opt-in via `metricsEnabled: true`) serves Prometheus
text exposition format. Operational routes (health, docs, openapi.json/yaml, and
the metrics path itself) are excluded from instrumentation and from request
logging by default. Details, built-in metrics, and custom metric registration are
in the [observability guide](../guides/observability.md).

## Related

- [Observability](../guides/observability.md)
- [Request lifecycle](request-lifecycle.md)
- [Deployment](../guides/deployment.md) — basePath conventions and healthchecks
