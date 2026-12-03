# modular-api

Use-case-centric toolkit for building modular APIs with Starlette.  
Define `UseCase` classes (input → validate → execute → output), connect them to HTTP routes, and get automatic OpenAPI documentation.

> Also available in **Dart**: [modular_api](https://pub.dev/packages/modular_api) · **TypeScript**: [@macss/modular-api](https://www.npmjs.com/package/@macss/modular-api)

---

## Quick start

```python
from modular_api import ModularApi, ModuleBuilder

# ─── Module builder (separate file in real projects) ──────────
def build_greetings_module(m: ModuleBuilder) -> None:
    m.usecase("hello", HelloWorld)

# ─── Server ───────────────────────────────────────────────────
api = ModularApi(base_path="/api")

api.module("greetings", build_greetings_module)

api.serve(port=8080)
```

```bash
curl -X POST http://localhost:8080/api/greetings/hello \
  -H "Content-Type: application/json" \
  -d '{"name":"World"}'
```

```json
{ "message": "Hello, World!" }
```

**Docs** → `http://localhost:8080/api/docs` *(when `docs` is enabled)*
**Health** → `http://localhost:8080/api/health`
**OpenAPI JSON** → `http://localhost:8080/api/openapi.json` *(also /api/openapi.yaml; when `docs` is enabled)*
**Metrics** → `http://localhost:8080/api/metrics` *(opt-in)*

See `example/example.py` for the full implementation including Input, Output, UseCase with `validate()`, and the builder.

---

### Operational endpoint exposure

Since 0.9.0 the defaults are `docs=False` and `details="never"`: nothing is exposed unless you ask for it.
See the [migration guide](https://github.com/ccisnedev/modular_api/blob/main/docs/migration/0.8-to-0.9.md).
Decide whether the API serves its documentation and the detail of `/health`
(issue #90, [ADR-0007](https://github.com/ccisnedev/modular_api/blob/main/docs/adr/0007-secure-by-default-operational-endpoints.md)):

```python
from modular_api import DocsExposure, HealthOptions, ModularApi

api = ModularApi(
    base_path="/api",
    docs=DocsExposure() if config.is_development else False,
    health=HealthOptions(details="never"),  # /health returns only {"status": ...}
)
```

- `docs=False` does not register `/docs`, `/openapi.json` or `/openapi.yaml`.
  `DocsExposure(ui=False)` serves the spec without Swagger UI.
- `HealthOptions(details="never")` keeps `/health` public for probes but hides the version,
  the release id and every check's output. `"always"` returns the full document.
- Since 0.9.2, `HealthOptions(probes=True)` adds `/health/live` (never runs the checks, so a
  dependency outage does not restart every replica) and `/health/ready` (runs them, 200/503).
  See [Liveness and readiness probes](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#liveness-and-readiness-probes-since-092).
- Since 0.9.3, `management=ManagementListener(port, host="127.0.0.1", docs=True)` serves `/metrics`, the
  detail of `/health` and the docs from a second listener; the main listener keeps a status-only
  `/health`. `serve()` runs both in one event loop. An app that runs `build()` under its own server
  gets the management ASGI app from `build_management()` (call it after `build()`; it raises
  otherwise). A separate port is not a security control by itself: restrict it with network controls.
  See [Management listener](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#management-listener-since-093).
- Invalid values (for example `docs=True` or a dict) raise `ValueError` at construction.
- Leaving either option unset means the defaults above (`docs=False`, `details="never"`).
  To restore the 0.8.x behavior, set `docs=DocsExposure()` and `health=HealthOptions(details="always")`.
- `serve()` prints the effective exposure, e.g.
  `Operational endpoints: docs=off health.details=never metrics=off`, and URLs only for the
  endpoints that are registered.

#### Protected access

`DocsExposure(access="protected", authorize=guard)`, `HealthOptions(details=ProtectedAccess(authorize=guard))`
and `MetricsExposure(access="protected", authorize=guard)` run a guard on every request. The guard
(sync or async) receives an `OperationalRequest` (`method`, `path`, `headers`, `remote_address`) and
returns `GuardResult.allow()`, `.unauthenticated(challenge)` (401), `.forbidden()` (403) or
`.not_found()` (the same 404 as an unregistered path). A guard that raises or returns anything else
makes the request fail with 500 and serves no content. `/health` never answers 401/403/404: without
`allow` it returns only `{"status": ...}`. Set `operational_challenge` to give a default
`WWW-Authenticate` for guards that answer `unauthenticated()` without one; a 401 is never sent
without it. `metrics_enabled` and `metrics_path` are deprecated aliases for public metrics.

`remote_address` is the direct TCP peer, never read from `X-Forwarded-For`. `serve()` runs uvicorn
with `proxy_headers=False` for this reason. **If you run `build()` under your own server, disable
proxy header handling there too** (for example `uvicorn --no-proxy-headers`), or a client could
choose the address the guard sees.

See [Exposure](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#exposure).

### Export the OpenAPI document (since 0.9.1)

`export_openapi()` returns the same document `/openapi.json` serves, plugin routes included,
without starting the server and without enabling `docs`. Use it to publish the contract as a
build artifact:

```python
# scripts/export_openapi.py - builds the same ModularApi as the server, without serve()
from pathlib import Path

from myapp.api import build_api

api = build_api()
Path("openapi.json").write_text(api.export_openapi(), encoding="utf-8")
Path("openapi.yaml").write_text(api.export_openapi("yaml"), encoding="utf-8")
```

- Plugin `setup()` and `shutdown()` run; `validate()` does not, so no database is needed.
- `servers` comes from the argument (`export_openapi(servers=[...])`) or the constructor. With
  neither, the document has no `servers` entry (the served one defaults to `http://localhost:<port>`).
- It is synchronous, like `build()`. Call it from plain code, not from a running event loop, if a
  plugin registers an async shutdown callback.

---

## Features

- `UseCase[I, O]` — pure business logic, no HTTP concerns
- `Input` / `Output` — DTOs with automatic OpenAPI schema generation via Pydantic `Field()`
- `Output.status_code` — custom HTTP status codes per response
- `UseCaseException` — structured error handling (status_code, message, error_code, details)
- `ModularApi` + `ModuleBuilder` — module registration and routing
- Constructor-based unit testing with fake dependency injection
- `cors_middleware` — built-in CORS support
- All public endpoints resolve under the configured `base_path`.
- Swagger UI at `/{basePath}/docs` — auto-generated from registered use cases (see `docs`)
- OpenAPI spec at `/{basePath}/openapi.json` and `/{basePath}/openapi.yaml` — raw spec download (see `docs`)
- Health check at `GET /{basePath}/health` — [IETF Health Check Response Format](doc/health_check_guide.md)
- Prometheus metrics at `GET /{basePath}/metrics` — [Prometheus exposition format](doc/metrics_guide.md)
- Structured JSON logging — Loki/Grafana compatible, [request-scoped with trace_id](doc/logger_guide.md)
- All endpoints default to `POST` (configurable per use case)
- Full type annotations with `py.typed` marker (PEP 561)

---

## Plugin host

The public plugin contract is available from the package exports and is already
used by the official health, metrics, OpenAPI, and docs plugins.

Current lifecycle behavior:

- `api.plugin(...)` registers a plugin instance without running setup yet
- `setup(host)` runs during `build()` in dependency order
- `validate(host)` runs after registration freeze and can abort startup
- `shutdown()` runs in reverse setup order on normal shutdown and on partial
  startup rollback
- plugin routes always resolve under the configured `base_path`
- all three public middleware slots are active with deterministic ordering

```python
from modular_api import ModularApi, Plugin, PluginHost, PluginManifest, PluginRoute


class HelloPlugin(Plugin):
    manifest = PluginManifest(
        id="acme.hello",
        display_name="Hello Plugin",
        version="0.1.0",
        host_api_version=">=0.1.0 <0.2.0",
    )

    def setup(self, host: PluginHost) -> None:
        host.register_route(
            PluginRoute(
                id="hello-plugin",
                method="GET",
                path="/hello-plugin",
                visibility="custom",
                # Optional OpenAPI Operation object — when present, the official
                # OpenApiPlugin merges the route into /openapi.json and /docs (ADR-0003).
                openapi={
                    "summary": "Hello from a plugin route",
                    "responses": {"200": {"description": "OK"}},
                },
                handler=lambda _: {
                    "status": 200,
                    "body": {"ok": True, "basePath": host.metadata().base_path},
                },
            )
        )

    def validate(self, host: PluginHost):
        return []


api = ModularApi(base_path="/api")
api.plugin(HelloPlugin())
app = api.build()
```

---

## Installation

```bash
pip install macss-modular-api
```

With Uvicorn for `api.serve()`:

```bash
pip install macss-modular-api[serve]
```

---

## Error handling

```python
async def execute(self) -> FoundUserOutput:
    user = await repository.find_by_id(self.input.user_id)
    if not user:
        raise UseCaseException(
            status_code=404,
            message="User not found",
            error_code="USER_NOT_FOUND",
        )
    return FoundUserOutput(name=user.name)
```

---

## Testing

```python
async def test_hello_world():
    usecase = HelloWorld(HelloInput(name="World"))
    error = usecase.validate()
    assert error is None

    output = await usecase.execute()
    assert output.message == "Hello, World!"
```

See [doc/testing_guide.md](doc/testing_guide.md) for the full testing guide.

---

## License

MIT — see [LICENSE](LICENSE).
