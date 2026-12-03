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
  /** Default today: 'always' with a deprecation warning. From 0.9.0: 'never'. */
  details?: HealthDetails;
}

/** Exposure of the Prometheus endpoint. `path` is relative to `basePath`. Default path: '/metrics' */
export type MetricsExposure = (PublicAccess | ProtectedAccess) & { path?: string };

/** `false` (the default) does not register `/metrics` nor collect HTTP metrics. */
export type MetricsOption = false | MetricsExposure;

/** The access actually applied to a registered endpoint. */
export type ResolvedAccess = { readonly access: 'public' } | { readonly access: 'protected'; readonly authorize: OperationalGuard };

/** The exposure actually applied, after defaults. */
export interface OperationalExposure {
  /** `false` when the documentation routes are not registered. */
  readonly docs: false | { readonly ui: boolean; readonly access: ResolvedAccess };
  readonly healthDetails: 'never' | 'always' | { readonly access: 'protected'; readonly authorize: OperationalGuard };
  /** `false` when `/metrics` is not registered. */
  readonly metrics: false | { readonly path: string; readonly access: ResolvedAccess };
  /** Default `WWW-Authenticate` challenge for a guard that answers `unauthenticated` without one. */
  readonly challenge?: string;
  /** Warnings to log at startup because an option was left unset. */
  readonly warnings: readonly string[];
}

export interface OperationalExposureInput {
  docs?: unknown;
  health?: unknown;
  metrics?: unknown;
  metricsEnabled?: unknown;
  metricsPath?: unknown;
  operationalChallenge?: unknown;
}

export const DOCS_DEFAULT_WARNING =
  '[modular_api] `docs` is not set, so /docs, /openapi.json and /openapi.yaml are public. ' +
  'From 0.9.0 the default is `docs: false`. Set `docs` explicitly to keep the current behavior (issue #90).';

export const HEALTH_DETAILS_DEFAULT_WARNING =
  '[modular_api] `health.details` is not set, so /health returns the version, the release id and every check ' +
  "with its output. From 0.9.0 the default is 'never'. Set `health.details` explicitly to keep the current " +
  'behavior (issue #90).';

const DEFAULT_METRICS_PATH = '/metrics';

/**
 * Validates the options and applies today's defaults. Anything that is not a supported value throws,
 * so a typo or an option from a later release never falls back to public exposure.
 */
export function resolveOperationalExposure(input: OperationalExposureInput): OperationalExposure {
  const warnings: string[] = [];

  let docs: OperationalExposure['docs'];
  if (input.docs === undefined) {
    docs = { ui: true, access: { access: 'public' } };
    warnings.push(DOCS_DEFAULT_WARNING);
  } else if (input.docs === false) {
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
        "Use { details: 'never' | 'always' | { access: 'protected', authorize } }.",
    );
  }
  const details = input.health?.details;
  let healthDetails: OperationalExposure['healthDetails'];
  if (details === undefined) {
    healthDetails = 'always';
    warnings.push(HEALTH_DETAILS_DEFAULT_WARNING);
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

  return { docs, healthDetails, metrics, challenge, warnings };
}

/** One line for the startup log, e.g. `docs=protected health.details=never metrics=off`. */
export function describeOperationalExposure(exposure: OperationalExposure): string {
  const docs =
    exposure.docs === false ? 'off' : `${exposure.docs.access.access}${exposure.docs.ui ? '' : '(spec only)'}`;
  const health = typeof exposure.healthDetails === 'string' ? exposure.healthDetails : 'protected';
  const metrics = exposure.metrics === false ? 'off' : exposure.metrics.access.access;
  return `docs=${docs} health.details=${health} metrics=${metrics}`;
}

/** A challenge is put in a response header as is: it must be a non-empty single line. */
export function isValidChallenge(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== '' && !/[\r\n\0]/.test(value);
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
