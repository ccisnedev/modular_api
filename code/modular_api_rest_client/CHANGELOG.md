# Changelog

## [0.7.4](https://github.com/ccisnedev/modular_api/compare/modular_api_rest_client-v0.7.3...modular_api_rest_client-v0.7.4) (2026-11-28)


### Bug Fixes

* translate remaining Spanish comments, identifiers and test data to English ([#87](https://github.com/ccisnedev/modular_api/issues/87)) ([acf33e0](https://github.com/ccisnedev/modular_api/commit/acf33e094296faea70ac829a7be04b76bc093401))

## [0.7.3](https://github.com/ccisnedev/modular_api/compare/modular_api_rest_client-v0.7.2...modular_api_rest_client-v0.7.3) (2026-11-28)


### Bug Fixes

* remove references to private projects from code comments, tests and docs ([#85](https://github.com/ccisnedev/modular_api/issues/85)) ([23e5acc](https://github.com/ccisnedev/modular_api/commit/23e5acc52f28aa657e5e618d2ff11d0518b3f36b))

## [0.7.2](https://github.com/ccisnedev/modular_api/compare/modular_api_rest_client-v0.7.1...modular_api_rest_client-v0.7.2) (2026-11-26)


### Miscellaneous Chores

* **release:** release modular_api and modular_api_rest_client as 0.7.2 ([#55](https://github.com/ccisnedev/modular_api/issues/55)) ([77b357e](https://github.com/ccisnedev/modular_api/commit/77b357ef6ded03defda15e96ea34b2d7fa448778))

## [0.7.1 and earlier] Before release-please

Until 0.7.1 each language kept its own changelog. They are reproduced below unchanged, one
subsection per language, with their headings moved down two levels. From 0.7.2 on,
this file is written by release-please and covers the three languages at once
([ADR-0006](https://github.com/ccisnedev/modular_api/blob/main/docs/adr/0006-per-project-versioning-across-the-three-sdks.md)).

### Dart (pub.dev)

#### 0.7.1

- Version bump for cross-SDK parity (ADR-0002); no functional changes.

#### 0.7.0

- **`trace_id` changes shape when tracing is configured.** Without `tracing` it stays a dashed UUID
  v4, exactly as before; with `tracing` it becomes the 32-hex W3C trace id of the server span, which
  is what a trace backend can join on. The change is **gated on adopting tracing** so that consumers
  who do not ask for it are unaffected. Check any query, dashboard or alert that assumes the dashed
  form — see [the observability guide](../../../docs/guides/observability.md#the-trace_id-shape-change). This package does not emit that field itself; the note is here because a synchronized release moves all packages together
- add a client span per outbound call, named `{METHOD} {operationId}`, recording `server.address`,
  `server.port` and `url.path` — never the full URL, which can carry identifiers in its path or query
- **zero configuration**: nothing was added to `ServiceClientConfig`. The parent is the ambient
  server span, the tracer is the global provider, and injection goes through the global propagator,
  so enabling tracing on `ModularApi` is enough to get client spans
- trace context is injected from the **client** span, not the server span, so a downstream hop
  attaches to the call rather than to its parent
- a 4xx sets the client span to error, unlike a server span where a 4xx is the caller's mistake. Here
  it means *our* outbound call failed
- a transport failure — timeout, DNS, refused connection — ends the span with error status and **no**
  status code, because there was no response to read one from
- forward an inbound `X-Request-ID` on outbound calls, **whether or not tracing is enabled**, so log
  correlation survives a hop into a service that does not trace. Forwarded, never invented
- declares the OpenTelemetry **API** directly: this package does not depend on the framework, so it
  cannot inherit it (ADR-0005 amendment A1/A2). Still no SDK, exporter, gRPC or protobuf, enforced by
  a test

#### 0.6.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.5.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.4.8

- replace `dart:io` `HttpClient` with `package:http` for full Flutter web (dart2js) compatibility
- `HttpServiceClient` now works on all Flutter platforms: web, mobile, desktop, and server

#### 0.4.7

- bootstrap `modular_api_rest_client` for Dart
- add the first REST client slice with normalized results and failures
- add tests for happy path, decode failures, auth injection, timeout, and HTTP non-2xx normalization

### TypeScript (npm)

#### 0.7.1

- Version bump for cross-SDK parity (ADR-0002); no functional changes.

#### 0.7.0

- **`trace_id` changes shape when tracing is configured.** Without `tracing` it stays a dashed UUID
  v4, exactly as before; with `tracing` it becomes the 32-hex W3C trace id of the server span, which
  is what a trace backend can join on. The change is **gated on adopting tracing** so that consumers
  who do not ask for it are unaffected. Check any query, dashboard or alert that assumes the dashed
  form — see [the observability guide](../../../docs/guides/observability.md#the-trace_id-shape-change). This package does not emit that field itself; the note is here because a synchronized release moves all packages together
- add a client span per outbound call, named `{METHOD} {operationId}`, recording `server.address`,
  `server.port` and `url.path` — never the full URL, which can carry identifiers in its path or query
- **zero configuration**: nothing was added to `ServiceClientConfig`. The parent is the ambient
  server span, the tracer is the global provider, and injection goes through the global propagator,
  so enabling tracing on `ModularApi` is enough to get client spans
- trace context is injected from the **client** span, not the server span, so a downstream hop
  attaches to the call rather than to its parent
- a 4xx sets the client span to error, unlike a server span where a 4xx is the caller's mistake. Here
  it means *our* outbound call failed
- a transport failure — timeout, DNS, refused connection — ends the span with error status and **no**
  status code, because there was no response to read one from
- forward an inbound `X-Request-ID` on outbound calls, **whether or not tracing is enabled**, so log
  correlation survives a hop into a service that does not trace. Forwarded, never invented
- declares the OpenTelemetry **API** directly: this package does not depend on the framework, so it
  cannot inherit it (ADR-0005 amendment A1/A2). Still no SDK, exporter, gRPC or protobuf, enforced by
  a test

#### 0.6.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.5.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.4.7

- bootstrap `@macss/modular-api-rest-client`
- add the first REST client slice with normalized results and failures
- add tests for happy path, decode failures, auth injection, timeout, and HTTP non-2xx normalization

### Python (PyPI)

#### 0.7.1

- Version bump for cross-SDK parity (ADR-0002); no functional changes.

#### 0.7.0

- **`trace_id` changes shape when tracing is configured.** Without `tracing` it stays a dashed UUID
  v4, exactly as before; with `tracing` it becomes the 32-hex W3C trace id of the server span, which
  is what a trace backend can join on. The change is **gated on adopting tracing** so that consumers
  who do not ask for it are unaffected. Check any query, dashboard or alert that assumes the dashed
  form — see [the observability guide](../../../docs/guides/observability.md#the-trace_id-shape-change). This package does not emit that field itself; the note is here because a synchronized release moves all packages together
- add a client span per outbound call, named `{METHOD} {operationId}`, recording `server.address`,
  `server.port` and `url.path` — never the full URL, which can carry identifiers in its path or query
- **zero configuration**: nothing was added to `ServiceClientConfig`. The parent is the ambient
  server span, the tracer is the global provider, and injection goes through the global propagator,
  so enabling tracing on `ModularApi` is enough to get client spans
- trace context is injected from the **client** span, not the server span, so a downstream hop
  attaches to the call rather than to its parent
- a 4xx sets the client span to error, unlike a server span where a 4xx is the caller's mistake. Here
  it means *our* outbound call failed
- a transport failure — timeout, DNS, refused connection — ends the span with error status and **no**
  status code, because there was no response to read one from
- forward an inbound `X-Request-ID` on outbound calls, **whether or not tracing is enabled**, so log
  correlation survives a hop into a service that does not trace. Forwarded, never invented
- declares the OpenTelemetry **API** directly: this package does not depend on the framework, so it
  cannot inherit it (ADR-0005 amendment A1/A2). Still no SDK, exporter, gRPC or protobuf, enforced by
  a test

#### 0.6.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.5.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.4.7

- Bootstrap package root for the first REST client slice.
