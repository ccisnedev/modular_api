# 7. Operational Endpoints Are Exposed by Explicit Decision

Date: 2026-12-02

## Status

Accepted. Phase A (off/public with the old defaults) shipped in 0.8.4; phase B (protected access,
decisions 8 to 11) shipped in 0.8.5; the defaults switch in 0.9.0
([migration guide](../migration/0.8-to-0.9.md)). Tracked in issue
[#90](https://github.com/ccisnedev/modular_api/issues/90).

## Context

`modular_api` registers operational endpoints through official plugins (see
[operational-plugins.md](../concepts/operational-plugins.md)):

| Endpoint | Before this ADR |
|---|---|
| `{basePath}/docs`, `/openapi.json`, `/openapi.yaml` | Always registered, no way to turn them off |
| `{basePath}/health` | Always registered, always returns `version`, `releaseId` and every check with its `output` |
| `{basePath}/metrics` | Opt-in (`metricsEnabled`) |

Two facts make this a disclosure problem rather than a convenience question:

1. When a health check throws, its `output` is the error's string form. Driver errors routinely
   contain host names, database names and connection details, and `/health` must be reachable
   without credentials because probes and load balancers call it.
2. An application that wanted to hide the documentation had to write a middleware that rejects
   those paths, matching the framework's path handling exactly (case, trailing slash, `//`,
   percent-encoding). Every consumer wrote it again, and a mismatch is a bypass.

Established guidance points the same way:

- OWASP ASVS 5.0.0 V13.4.5: documentation and monitoring endpoints are "not exposed unless
  explicitly intended". V13.4.6: no "detailed version information of backend components".
- The health response format already used (`draft-inadarei-api-health-check`) requires only
  `status`; `version`, `releaseId` and `checks` are optional.
- Spring Boot Actuator exposes only `health` over HTTP by default, with details defaulting to
  `never`.
- The framework already has one secure-by-default switch: GraphQL introspection is off unless
  `introspectionEnabled` is set.

## Decision

1. **Documentation exposure is one option for three routes.** `docs` controls `/docs`,
   `/openapi.json` and `/openapi.yaml` together, so the UI cannot be off while the spec stays on.
   - `false` (TypeScript, Python) / `DocsExposure.off()` (Dart): the routes are **not registered**.
     Every path variant answers 404 because no handler exists; there is no path-matching filter to
     get wrong.
   - Public with `ui: true` (default): UI, JSON and YAML. Public with `ui: false`: JSON and YAML
     only.
   - The OpenAPI document is still built when docs are off, and still offered to other plugins
     through the `modular_api.openapi.spec` capability. Only the routes are omitted.
2. **Health detail is a separate option; `/health` itself is always registered and public.**
   `health.details: 'never'` returns only `{"status": ...}` with the same 200/503 mapping.
   `'always'` returns today's full document.
3. **Invalid options fail closed.** Anything other than a supported value (including `true`, an
   unknown `access`, or an option value from a later release) throws when `ModularApi` is
   constructed. A typo never falls back to public exposure.
4. **The startup log states the effective exposure** in one line, e.g.
   `Operational endpoints: docs=off health.details=never metrics=off`, and prints URLs only for
   endpoints that are registered.
5. **Defaults change in two steps.**
   - 0.8.x: an unset `docs` means public with UI, and an unset `health.details` means `'always'`,
     exactly as before. Each unset option logs a deprecation warning at startup.
   - 0.9.0: the defaults become `docs: false` and `health.details: 'never'`. Restoring the previous
     behavior is two explicit options.
   - The framework does not infer exposure from `NODE_ENV` or any other environment signal;
     inference is how documentation ends up in production. Applications enable docs from their own
     configuration, e.g. only in a development deployment.
6. **Accepted trade-off.** With docs off, the running service does not serve its contract. Clients
   are generated against a development deployment with docs enabled, and contract stability is
   protected by tests that pin it. Exporting the document without a server is tracked separately
   ([#91](https://github.com/ccisnedev/modular_api/issues/91)).
7. **Names per SDK** (same semantics, per ADR-0006):

   | | TypeScript | Dart | Python |
   |---|---|---|---|
   | Docs off | `docs: false` | `docs: DocsExposure.off()` | `docs=False` |
   | Docs public | `docs: { access: 'public', ui?: boolean }` | `docs: DocsExposure.public(ui: ...)` | `docs=DocsExposure(ui=...)` |
   | Health detail | `health: { details: 'never' \| 'always' }` | `health: HealthOptions(details: HealthDetails.never)` | `health=HealthOptions(details="never")` |
   | Docs protected | `docs: { access: 'protected', authorize, ui? }` | `docs: DocsExposure.protected(authorize: g, ui: ...)` | `docs=DocsExposure(access="protected", authorize=g)` |
   | Health detail protected | `health: { details: { access: 'protected', authorize } }` | `health: HealthOptions.protected(authorize: g)` | `health=HealthOptions(details=ProtectedAccess(authorize=g))` |
   | Metrics | `metrics: false \| { access, authorize?, path? }` | `metrics: MetricsExposure.off() / .public(path:) / .protected(authorize:, path:)` | `metrics=False \| MetricsExposure(access=..., authorize=..., path=...)` |
   | Default challenge | `operationalChallenge` | `operationalChallenge` | `operational_challenge` |
   | Guard result | `{ result: 'allow' }` ... | `GuardResult.allow()` ... | `GuardResult.allow()` ... |

   An absent option (`undefined` / `null` / `None`) means "not set": today's default plus the
   warning.

8. **Protected access delegates the decision to an application guard.** `access: 'protected'`
   takes `authorize`, a function that receives an `OperationalRequest` and returns a `GuardResult`:
   - `allow`: the endpoint is served.
   - `unauthenticated`: 401 with `WWW-Authenticate` set to the guard's `challenge`, else to the
     `operationalChallenge` option. RFC 9110 §15.5.2 requires the header on every 401, so with no
     challenge at all the request fails with 500 and the error is logged; a bare 401 is never sent.
     The framework never invents a scheme (API keys have no registered one) and never adds
     `error="invalid_token"`, which RFC 6750 §3 reserves for a presented token that failed.
   - `forbidden`: 403 without the header, for identified callers that are not allowed and for
     protections that are not credential-based (an IP allowlist), per RFC 9110 §15.5.4.
   - `notfound`: the same 404 as a path that does not exist (RFC 9110 §15.5.4 allows hiding a
     forbidden resource this way).

   A missing `authorize` stops the API at construction; `protected` never falls back to public. A
   guard that throws, or returns anything that is not a `GuardResult`, answers 500 with no endpoint
   content. Every answer of a protected endpoint carries `Cache-Control: no-store`, because it
   depends on the caller's credentials and a shared cache must not reuse it (RFC 9111 §5.2.2.5).
   Starting without `operationalChallenge` is allowed: a guard that only answers `forbidden` or
   `notfound` (an IP allowlist) never needs one.
9. **Protected health details never deny the probe.** With `health.details` protected, an allowed
   caller gets the full document and anyone else gets the `status`-only document with the normal
   200/503. A guard that fails also yields the `status`-only document (logged), because a 500 would
   read as the service being down.
10. **Metrics share the model.** `metrics: false | { access: 'public' | 'protected', path? }`
    replaces `metricsEnabled` and `metricsPath`, which remain as deprecated aliases for public
    metrics until the next minor release after 0.9.0 and cannot be combined with `metrics`. The
    default (off) does not change.
11. **The guard receives a framework type, identical in the three SDKs.** `OperationalRequest` has
    `method` (uppercase), `path` (no query string), `headers` (case-insensitive; `get` returns the
    first value, `getAll` every value of a repeated header, never split on commas) and
    `remoteAddress`, the direct TCP peer or null. There is no query, no body and no native request
    object: credentials travel in headers, and native objects would tie the public API to Express,
    shelf or Starlette.
    - `remoteAddress` is never derived from `X-Forwarded-For` or `Forwarded` (RFC 7239 §8.1). In
      TypeScript it is the socket's address, not `req.ip`, which follows Express's `trust proxy`.
      Python's `serve()` runs uvicorn with `proxy_headers=False`; an application that serves the
      ASGI app from `build()` under its own server must do the same if a guard relies on
      `remoteAddress`. An opt-in `trustedProxies` that exposes a separate `forwardedFor` is a later
      decision.
    - There is no client-certificate field: only Node exposes it. Terminate mTLS at a proxy that
      sets a verified identity header (and strips any client copy), and have the guard check that
      header together with a `remoteAddress` allowlist of the proxy.
    - Swagger UI loads the spec from the browser, which sends cookies and Basic credentials but not
      custom headers. Protecting the UI with a header token needs `ui: false`, or a scheme the
      browser sends by itself.

## Consequences

- Applications can turn off or limit the operational surface without writing path filters.
- The 0.9.0 default change breaks consumers that rely on public docs or on health details (for
  example a dashboard that reads `version` from `/health`). The warnings in 0.8.x announce it, and
  the fix is explicit configuration.
- Tests that count startup warnings must set `docs` and `health` explicitly.
- Protecting these endpoints needs no path filter either: the guard runs inside the route that
  serves them, so every path variant that reaches the route is guarded and every other variant
  answers 404.
- A separate listener for operational endpoints
  ([#93](https://github.com/ccisnedev/modular_api/issues/93)) and liveness/readiness probes
  ([#92](https://github.com/ccisnedev/modular_api/issues/92)) are separate decisions.
