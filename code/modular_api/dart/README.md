[![pub package](https://img.shields.io/pub/v/modular_api.svg)](https://pub.dev/packages/modular_api)

# modular_api

Use-case centric toolkit for building modular APIs with Shelf.  
Define `UseCase` classes (input → validate → execute → output), connect them to HTTP routes, and get automatic Swagger/OpenAPI documentation.

> Also available in **TypeScript**: [@macss/modular-api](https://www.npmjs.com/package/@macss/modular-api) · **Python**: [macss-modular-api](https://pypi.org/project/macss-modular-api/)

---

## Quick start

```dart
import 'package:modular_api/modular_api.dart';

// ─── Module builder (separate file in real projects) ──────────
void buildGreetingsModule(ModuleBuilder m) {
  m.usecase('hello', HelloWorld.fromJson);
}

// ─── Server ───────────────────────────────────────────────────
Future<void> main() async {
  final api = ModularApi(basePath: '/api');

  api.module('greetings', buildGreetingsModule);

  await api.serve(port: 8080);
}
```

```bash
curl -X POST http://localhost:8080/api/greetings/hello \
  -H "Content-Type: application/json" \
  -d '{"name":"World"}'
```

```json
{"message":"Hello, World!"}
```

**Docs** → `http://localhost:8080/api/docs` *(when `docs` is enabled)*
**Health** → `http://localhost:8080/api/health`
**OpenAPI JSON** → `http://localhost:8080/api/openapi.json` *(also /api/openapi.yaml; when `docs` is enabled)*
**Metrics** → `http://localhost:8080/api/metrics` *(opt-in)*

See `example/example.dart` for the full implementation including Input, Output, UseCase with `validate()`, and the builder.

### Operational endpoint exposure (since 0.8.4)

Decide explicitly whether the API serves its documentation and the detail of `/health`
(issue #90, [ADR-0007](https://github.com/ccisnedev/modular_api/blob/main/docs/adr/0007-secure-by-default-operational-endpoints.md)):

```dart
final api = ModularApi(
  basePath: '/api',
  docs: isDevelopment ? const DocsExposure.public() : const DocsExposure.off(),
  health: const HealthOptions(details: HealthDetails.never), // /health returns only {"status": ...}
);
```

- `DocsExposure.off()` does not register `/docs`, `/openapi.json` or `/openapi.yaml`.
  `DocsExposure.public(ui: false)` serves the spec without Swagger UI.
- `HealthDetails.never` keeps `/health` public for probes but hides the version,
  the release id and every check's output. `HealthDetails.always` returns the full document.
- Since 0.9.2, `HealthOptions(probes: true)` adds `/health/live` (never runs the checks, so a
  dependency outage does not restart every replica) and `/health/ready` (runs them, 200/503).
  See [Liveness and readiness probes](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#liveness-and-readiness-probes-since-092).
- Since 0.9.3, `management: ManagementListener(port: ..., host: '127.0.0.1', docs: true)` serves
  `/metrics`, the detail of `/health` and the docs from a second listener (`api.managementServer`);
  the main listener keeps a status-only `/health`. A separate port is not a security control by
  itself: restrict it with network controls. See
  [Management listener](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#management-listener-since-093).
- Since 0.9.0 the defaults are `DocsExposure.off()` and `HealthDetails.never`.
  See the [migration guide](https://github.com/ccisnedev/modular_api/blob/main/docs/migration/0.8-to-0.9.md).
- Since 0.8.5, `DocsExposure.protected`, `HealthOptions.protected` and
  `MetricsExposure.protected` take an `authorize` guard. It receives an
  `OperationalRequest` (method, path, case-insensitive headers, direct-peer
  `remoteAddress`) and returns `GuardResult.allow()`, `.unauthenticated(challenge:)`
  (401 with `WWW-Authenticate`), `.forbidden()` (403) or `.notFound()` (404).
  `metrics: MetricsExposure...` replaces the deprecated `metricsEnabled` and `metricsPath`.

```dart
GuardResult opsKey(OperationalRequest request) =>
    request.headers.get('x-ops-key') == Platform.environment['OPS_KEY']
        ? GuardResult.allow()
        : GuardResult.unauthenticated(challenge: 'ApiKey realm="ops"');

final api = ModularApi(
  docs: DocsExposure.protected(authorize: opsKey, ui: false),
  health: HealthOptions.protected(authorize: opsKey),
  metrics: MetricsExposure.protected(authorize: opsKey),
);
```

See [Exposure](https://github.com/ccisnedev/modular_api/blob/main/docs/concepts/operational-plugins.md#exposure).

### Export the OpenAPI document (since 0.9.1)

`exportOpenApi()` returns the same document `/openapi.json` serves, plugin routes included,
without starting the server and without enabling `docs`. Use it to publish the contract as a
build artifact:

```dart
// tool/export_openapi.dart — builds the same ModularApi as the server, without serve()
import 'dart:io';
import 'package:modular_api/modular_api.dart';
import '../lib/api.dart';

Future<void> main() async {
  final api = buildApi();
  File('openapi.json').writeAsStringSync(await api.exportOpenApi());
  File('openapi.yaml')
      .writeAsStringSync(await api.exportOpenApi(format: OpenApiFormat.yaml));
}
```

- Plugin `setup()` and `shutdown()` run; `validate()` does not, so no database is needed.
- `servers` comes from the option or the constructor. With neither, the document has no
  `servers` entry (the served one defaults to `http://localhost:<port>`).

---

## Features

- `UseCase<I, O>` — pure business logic, no HTTP concerns
- `Input` / `Output` — DTOs with automatic OpenAPI schema generation via `schemaFields`
- `Output.statusCode` — custom HTTP status codes per response
- `UseCaseException` — structured error handling (status code, message, error code, details)
- `ModularApi` + `ModuleBuilder` — module registration and routing
- `corsMiddleware()` — configurable CORS support
- All public endpoints resolve under the configured `basePath`.
- Swagger UI at `/{basePath}/docs` — auto-generated from registered use cases (see `docs`)
- OpenAPI spec at `/{basePath}/openapi.json` and `/{basePath}/openapi.yaml` — raw spec download (see `docs`)
- Health check at `GET /{basePath}/health` — [IETF Health Check Response Format](doc/health_check_guide.md)
- Prometheus metrics at `GET /{basePath}/metrics` — [Prometheus exposition format](doc/metrics_guide.md)
- Structured JSON logging — Loki/Grafana compatible, [request-scoped with trace_id](doc/logger_guide.md)
- All endpoints default to `POST` (configurable per use case)

---

## Plugin host

The public plugin contract is available from `package:modular_api/modular_api.dart`
and is already used by the official health, metrics, OpenAPI, and docs plugins.

Current lifecycle behavior:

- `api.plugin(...)` registers a plugin instance without running setup yet
- `setup(host)` runs during `serve()` in dependency order
- `ValidatingPlugin.validate(host)` runs after registration freeze and can abort startup
- `ShutdownAwarePlugin.shutdown()` runs in reverse setup order on normal shutdown and on partial startup rollback
- plugin routes always resolve under the configured `basePath`
- all three public middleware slots are active with deterministic ordering

```dart
import 'dart:convert';

import 'package:modular_api/modular_api.dart';

class HelloPlugin implements Plugin, ValidatingPlugin {
  @override
  final manifest = const PluginManifest(
    id: 'acme.hello',
    displayName: 'Hello Plugin',
    version: '0.1.0',
    hostApiVersion: '>=0.1.0 <0.2.0',
  );

  @override
  void setup(PluginHost host) {
    host.registerRoute(
      PluginRoute(
        id: 'hello-plugin',
        method: 'GET',
        path: '/hello-plugin',
        visibility: 'custom',
        // Optional OpenAPI Operation object — when present, the official
        // OpenApiPlugin merges the route into /openapi.json and /docs (ADR-0003).
        openapi: {
          'summary': 'Hello from a plugin route',
          'responses': {
            '200': {'description': 'OK'},
          },
        },
        handler: (_) => Response.ok(
          jsonEncode({'ok': true, 'basePath': host.metadata().basePath}),
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
  }

  @override
  List<PluginValidationResult> validate(PluginHost host) => const [];
}
```

---

## Installation

```bash
dart pub add modular_api
```

In a Flutter app, `flutter pub add modular_api` works the same.

---

## Error handling

```dart
@override
Future<GetUserOutput> execute() async {
  final user = await repository.findById(input.userId);
  if (user == null) {
    throw UseCaseException(
      statusCode: 404,
      message: 'User not found',
      errorCode: 'USER_NOT_FOUND',
    );
  }
  return GetUserOutput(user: user);
}
```

```json
{"error": "USER_NOT_FOUND", "message": "User not found"}
```

---

## Testing

```dart
import 'package:test/test.dart';

void main() {
  test('HelloWorld returns greeting', () async {
    final useCase = HelloWorld(HelloInput(name: 'World'));
    expect(useCase.validate(), isNull);
    final output = await useCase.execute();
    expect(output.message, 'Hello, World!');
  });
}
```

```bash
dart test
```

---

## Architecture

```
HTTP Request → ModularApi → Module → UseCase → Business Logic → Output → HTTP Response
```

- **UseCase layer** — pure logic, independent of HTTP
- **HTTP adapter** — turns a UseCase into a Shelf Handler
- **Middlewares** — cross-cutting concerns (CORS, logging)
- **Swagger UI** — documentation served automatically

---

## Documentation

- [AGENTS.md](AGENTS.md) — Framework guide (AI-optimized)
- [doc/INDEX.md](doc/INDEX.md) — Documentation index
- [doc/usecase_dto_guide.md](doc/usecase_dto_guide.md) — Creating Input/Output DTOs
- [doc/usecase_implementation.md](doc/usecase_implementation.md) — Implementing UseCases
- [doc/testing_guide.md](doc/testing_guide.md) — Testing guide
- [doc/health_check_guide.md](doc/health_check_guide.md) — Health check endpoint
- [doc/metrics_guide.md](doc/metrics_guide.md) — Prometheus metrics endpoint
- [doc/logger_guide.md](doc/logger_guide.md) — Structured JSON logger

---

## Compile to executable

```bash
dart compile exe bin/main.dart -o build/server
```

---

## License

MIT © [ccisne.dev](https://ccisne.dev)

```