// ============================================================
// core/operational_exposure.ts
// Exposure of the operational endpoints: /docs, /openapi.json, /openapi.yaml, /metrics and the detail
// of /health (issue #90, ADR-0007). Mirror of operational_exposure in Dart and Python.
// ============================================================

import { isOperationalGuard, type OperationalGuard } from './operational_guard';

/** Served to anyone who can reach the port. */
export interface PublicAccess {
  access: 'public';
}

/**
 * Served only when `authorize` returns `{ result: 'allow' }`. The guard decides every other answer:
 * 401 with a challenge, 403 or 404 (see {@link GuardResult}).
 */
export interface ProtectedAccess {
  access: 'protected';
  authorize: OperationalGuard;
}

/** Exposure of the API documentation. */
export type DocsExposure = (PublicAccess | ProtectedAccess) & {
  /** Serve the Swagger UI at `/docs`. `false` serves only `/openapi.json` and `/openapi.yaml`. Default: true */
  ui?: boolean;
};

/**
 * Exposure of `/docs`, `/openapi.json` and `/openapi.yaml`, which always share it.
 * `false` does not register the routes at all, so every path variant answers 404.
 */
export type DocsOption = false | DocsExposure;

/**
 * What `/health` returns besides `status`.
 * - `'never'`: only `{"status": ...}`. No version, release id, check names or check output.
 * - `'always'`: the full document (version, releaseId and every check with its output).
 * - protected: the full document when the guard allows the caller; the `status`-only document
 *   otherwise, with the same 200/503, so probes keep working without credentials.
 */
export type HealthDetails = 'never' | 'always' | ProtectedAccess;

export interface HealthOptions {
  /** Default: 'never'. */
  details?: HealthDetails;
  /**
   * Registers `/health/live` and `/health/ready` for orchestrator probes (issue #92). Liveness never
   * runs the registered checks; readiness runs them like `/health`. Both are public and follow
   * `details`. Default: false.
   */
  probes?: boolean;
}

/** Exposure of the Prometheus endpoint. `path` is relative to `basePath`. Default path: '/metrics' */
export type MetricsExposure = (PublicAccess | ProtectedAccess) & { path?: string };

/** `false` (the default) does not register `/metrics` nor collect HTTP metrics. */
export type MetricsOption = false | MetricsExposure;

/**
 * A second listener for the operational endpoints (issue #93). `port` is required: `0` asks the OS for
 * a free port. `host` defaults to `'127.0.0.1'`: exposing the listener on other interfaces is an explicit
 * decision. `docs` (default true) moves `/docs`, `/openapi.json` and `/openapi.yaml` to it as well.
 */
export interface ManagementListenerOptions {
  port: number;
  host?: string;
  docs?: boolean;
}

/** `false` (the default) keeps every endpoint on the main listener. */
export type ManagementOption = false | ManagementListenerOptions;

/** The access actually applied to a registered endpoint. */
export type ResolvedAccess = { readonly access: 'public' } | { readonly access: 'protected'; readonly authorize: OperationalGuard };

/** The exposure actually applied, after defaults. */
export interface OperationalExposure {
  /** `false` when the documentation routes are not registered. */
  readonly docs: false | { readonly ui: boolean; readonly access: ResolvedAccess };
  readonly healthDetails: 'never' | 'always' | { readonly access: 'protected'; readonly authorize: OperationalGuard };
  /** Whether `/health/live` and `/health/ready` are registered. */
  readonly healthProbes: boolean;
  /** `false` when `/metrics` is not registered. */
  readonly metrics: false | { readonly path: string; readonly access: ResolvedAccess };
  /** Default `WWW-Authenticate` challenge for a guard that answers `unauthenticated` without one. */
  readonly challenge?: string;
  /** `false` when every endpoint stays on the main listener (issue #93). */
  readonly management: false | { readonly port: number; readonly host: string; readonly docs: boolean };
}

export interface OperationalExposureInput {
  docs?: unknown;
  health?: unknown;
  metrics?: unknown;
  metricsEnabled?: unknown;
  metricsPath?: unknown;
  operationalChallenge?: unknown;
  management?: unknown;
}

const DEFAULT_METRICS_PATH = '/metrics';
const DEFAULT_MANAGEMENT_HOST = '127.0.0.1';

/**
 * Validates the options and applies the defaults: nothing operational is exposed unless asked for
 * (`docs: false`, `health.details: 'never'`, metrics off). Anything that is not a supported value
 * throws, so a typo or an option from a later release never falls back to public exposure.
 */
export function resolveOperationalExposure(input: OperationalExposureInput): OperationalExposure {
  let docs: OperationalExposure['docs'];
  if (input.docs === undefined || input.docs === false) {
    docs = false;
  } else {
    const value = input.docs;
    const access = isRecord(value) ? resolveAccess(value) : undefined;
    if (!isRecord(value) || access === undefined || !(value.ui === undefined || typeof value.ui === 'boolean')) {
      throw new Error(
        `[modular_api] Invalid \`docs\` option: ${describe(value)}. Use false, { access: 'public', ui?: boolean } ` +
          "or { access: 'protected', authorize, ui?: boolean }.",
      );
    }
    docs = { ui: value.ui ?? true, access };
  }

  if (input.health !== undefined && !isRecord(input.health)) {
    throw new Error(
      `[modular_api] Invalid \`health\` option: ${describe(input.health)}. ` +
        "Use { details: 'never' | 'always' | { access: 'protected', authorize }, probes?: boolean }.",
    );
  }
  const details = input.health?.details;
  let healthDetails: OperationalExposure['healthDetails'];
  if (details === undefined) {
    healthDetails = 'never';
  } else if (details === 'never' || details === 'always') {
    healthDetails = details;
  } else {
    const access = isRecord(details) ? resolveAccess(details) : undefined;
    if (access?.access !== 'protected') {
      throw new Error(
        `[modular_api] Invalid \`health.details\` option: ${describe(details)}. ` +
          "Use 'never', 'always' or { access: 'protected', authorize }.",
      );
    }
    healthDetails = access;
  }

  const probes = input.health?.probes;
  if (probes !== undefined && typeof probes !== 'boolean') {
    throw new Error(`[modular_api] Invalid \`health.probes\` option: ${describe(probes)}. Use true or false.`);
  }
  const healthProbes = probes ?? false;

  const metrics = resolveMetrics(input);

  let challenge: string | undefined;
  if (input.operationalChallenge !== undefined) {
    if (!isValidChallenge(input.operationalChallenge)) {
      throw new Error(
        `[modular_api] Invalid \`operationalChallenge\`: ${describe(input.operationalChallenge)}. ` +
          'Use a non-empty WWW-Authenticate challenge, e.g. \'Bearer realm="ops"\'.',
      );
    }
    challenge = input.operationalChallenge;
  }

  return { docs, healthDetails, healthProbes, metrics, challenge, management: resolveManagement(input.management) };
}

/** One line for the startup log, e.g. `docs=protected health.details=never metrics=off`. */
export function describeOperationalExposure(exposure: OperationalExposure): string {
  const docs =
    exposure.docs === false ? 'off' : `${exposure.docs.access.access}${exposure.docs.ui ? '' : '(spec only)'}`;
  const health = typeof exposure.healthDetails === 'string' ? exposure.healthDetails : 'protected';
  const metrics = exposure.metrics === false ? 'off' : exposure.metrics.access.access;
  // Appended only when set, so the line of an API without a management listener does not change.
  const management =
    exposure.management === false ? '' : ` management=${exposure.management.host}:${exposure.management.port}`;
  return `docs=${docs} health.details=${health} metrics=${metrics}${management}`;
}

/** A challenge is put in a response header as is: it must be a non-empty single line. */
export function isValidChallenge(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== '' && !/[\r\n\0]/.test(value);
}

function resolveManagement(value: unknown): OperationalExposure['management'] {
  if (value === undefined || value === false) {
    return false;
  }
  if (!isRecord(value)) {
    throw new Error(
      `[modular_api] Invalid \`management\` option: ${describe(value)}. ` +
        'Use false or { port: number, host?: string, docs?: boolean }.',
    );
  }
  const { port, host, docs } = value;
  if (typeof port !== 'number' || !Number.isInteger(port) || port < 0 || port > 65535) {
    throw new Error(
      `[modular_api] Invalid \`management.port\` option: ${describe(port)}. Use an integer from 0 to 65535.`,
    );
  }
  if (host !== undefined && (typeof host !== 'string' || host.trim() === '')) {
    throw new Error(`[modular_api] Invalid \`management.host\` option: ${describe(host)}. Use a non-empty host.`);
  }
  if (docs !== undefined && typeof docs !== 'boolean') {
    throw new Error(`[modular_api] Invalid \`management.docs\` option: ${describe(docs)}. Use true or false.`);
  }
  return { port, host: host ?? DEFAULT_MANAGEMENT_HOST, docs: docs ?? true };
}

function resolveMetrics(input: OperationalExposureInput): OperationalExposure['metrics'] {
  if (input.metricsEnabled !== undefined && typeof input.metricsEnabled !== 'boolean') {
    throw new Error(`[modular_api] Invalid \`metricsEnabled\` option: ${describe(input.metricsEnabled)}. Use a boolean.`);
  }
  if (input.metricsPath !== undefined && (typeof input.metricsPath !== 'string' || input.metricsPath.trim() === '')) {
    throw new Error(`[modular_api] Invalid \`metricsPath\` option: ${describe(input.metricsPath)}. Use a path.`);
  }

  if (input.metrics === undefined) {
    // Deprecated aliases (issue #90): `metricsEnabled: true` is `metrics: { access: 'public' }`.
    return input.metricsEnabled === true
      ? { path: (input.metricsPath as string | undefined) ?? DEFAULT_METRICS_PATH, access: { access: 'public' } }
      : false;
  }

  if (input.metricsEnabled !== undefined || input.metricsPath !== undefined) {
    throw new Error(
      '[modular_api] `metrics` cannot be combined with the deprecated `metricsEnabled` or `metricsPath`. ' +
        'Use `metrics: { access, path? }` only.',
    );
  }
  if (input.metrics === false) {
    return false;
  }

  const value = input.metrics;
  const access = isRecord(value) ? resolveAccess(value) : undefined;
  const pathIsValid = isRecord(value) && (value.path === undefined || (typeof value.path === 'string' && value.path.trim() !== ''));
  if (!isRecord(value) || access === undefined || !pathIsValid) {
    throw new Error(
      `[modular_api] Invalid \`metrics\` option: ${describe(value)}. Use false, { access: 'public', path?: string } ` +
        "or { access: 'protected', authorize, path?: string }.",
    );
  }
  return { path: (value.path as string | undefined) ?? DEFAULT_METRICS_PATH, access };
}

/** `undefined` when the record is not a supported access: the caller throws with its own message. */
function resolveAccess(value: Record<string, unknown>): ResolvedAccess | undefined {
  if (value.access === 'public' && value.authorize === undefined) {
    return { access: 'public' };
  }
  if (value.access === 'protected') {
    if (!isOperationalGuard(value.authorize)) {
      // `protected` never falls back to public: without a guard the API does not start.
      throw new Error(
        "[modular_api] `access: 'protected'` requires `authorize`, a function that receives the request " +
          'and returns a GuardResult.',
      );
    }
    return { access: 'protected', authorize: value.authorize };
  }
  return undefined;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function describe(value: unknown): string {
  if (typeof value === 'function') {
    return 'a function';
  }
  try {
    return JSON.stringify(value) ?? String(value);
  } catch {
    return String(value);
  }
}
