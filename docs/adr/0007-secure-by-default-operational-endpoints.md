# 7. Operational Endpoints Are Exposed by Explicit Decision

Date: 2026-12-02

## Status

Accepted. Phase A (this ADR's options with today's defaults) ships in 0.8.x; the defaults switch in
0.9.0. Tracked in issue [#90](https://github.com/ccisnedev/modular_api/issues/90).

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

   An absent option (`undefined` / `null` / `None`) means "not set": today's default plus the
   warning.

## Consequences

- Applications can turn off or limit the operational surface without writing path filters.
- The 0.9.0 default change breaks consumers that rely on public docs or on health details (for
  example a dashboard that reads `version` from `/health`). The warnings in 0.8.x announce it, and
  the fix is explicit configuration.
- Tests that count startup warnings must set `docs` and `health` explicitly.
- Protecting these endpoints with an application-supplied guard (401 with a challenge, 403, 404)
  is phase B of #90 and extends the same options with `access: 'protected'`. It is not part of
  this decision's first release; `access: 'protected'` is rejected until then.
- A separate listener for operational endpoints
  ([#93](https://github.com/ccisnedev/modular_api/issues/93)) and liveness/readiness probes
  ([#92](https://github.com/ccisnedev/modular_api/issues/92)) are separate decisions.
