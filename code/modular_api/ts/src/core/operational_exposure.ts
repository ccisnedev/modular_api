// ============================================================
// core/operational_exposure.ts
// Exposure of the operational endpoints: /docs, /openapi.json, /openapi.yaml and the detail of
// /health (issue #90, ADR-0007). Mirror of operational_exposure in Dart and Python.
// ============================================================

/** Public exposure of the API documentation. */
export interface DocsExposure {
  access: 'public';
  /** Serve the Swagger UI at `/docs`. `false` serves only `/openapi.json` and `/openapi.yaml`. Default: true */
  ui?: boolean;
}

/**
 * Exposure of `/docs`, `/openapi.json` and `/openapi.yaml`, which always share it.
 * `false` does not register the routes at all, so every path variant answers 404.
 */
export type DocsOption = false | DocsExposure;

/**
 * What `/health` returns besides `status`.
 * - `'never'`: only `{"status": ...}`. No version, release id, check names or check output.
 * - `'always'`: the full document (version, releaseId and every check with its output).
 */
export type HealthDetails = 'never' | 'always';

export interface HealthOptions {
  /** Default today: 'always' with a deprecation warning. From 0.9.0: 'never'. */
  details?: HealthDetails;
}

/** The exposure actually applied, after defaults. */
export interface OperationalExposure {
  /** `false` when the documentation routes are not registered. */
  readonly docs: false | { readonly ui: boolean };
  readonly healthDetails: HealthDetails;
  /** Warnings to log at startup because an option was left unset. */
  readonly warnings: readonly string[];
}

export const DOCS_DEFAULT_WARNING =
  '[modular_api] `docs` is not set, so /docs, /openapi.json and /openapi.yaml are public. ' +
  'From 0.9.0 the default is `docs: false`. Set `docs` explicitly to keep the current behavior (issue #90).';

export const HEALTH_DETAILS_DEFAULT_WARNING =
  '[modular_api] `health.details` is not set, so /health returns the version, the release id and every check ' +
  "with its output. From 0.9.0 the default is 'never'. Set `health.details` explicitly to keep the current " +
  'behavior (issue #90).';

/**
 * Validates the options and applies today's defaults. Anything that is not a supported value throws,
 * so a typo or an option from a later release never falls back to public exposure.
 */
export function resolveOperationalExposure(docs: unknown, health: unknown): OperationalExposure {
  const warnings: string[] = [];

  let resolvedDocs: OperationalExposure['docs'];
  if (docs === undefined) {
    resolvedDocs = { ui: true };
    warnings.push(DOCS_DEFAULT_WARNING);
  } else if (docs === false) {
    resolvedDocs = false;
  } else if (isRecord(docs) && docs.access === 'public' && (docs.ui === undefined || typeof docs.ui === 'boolean')) {
    resolvedDocs = { ui: docs.ui ?? true };
  } else {
    throw new Error(
      `[modular_api] Invalid \`docs\` option: ${describe(docs)}. Use false or { access: 'public', ui?: boolean }.`,
    );
  }

  let healthDetails: HealthDetails;
  if (health !== undefined && !isRecord(health)) {
    throw new Error(`[modular_api] Invalid \`health\` option: ${describe(health)}. Use { details: 'never' | 'always' }.`);
  }
  const details = health?.details;
  if (details === undefined) {
    healthDetails = 'always';
    warnings.push(HEALTH_DETAILS_DEFAULT_WARNING);
  } else if (details === 'never' || details === 'always') {
    healthDetails = details;
  } else {
    throw new Error(
      `[modular_api] Invalid \`health.details\` option: ${describe(details)}. Use 'never' or 'always'.`,
    );
  }

  return { docs: resolvedDocs, healthDetails, warnings };
}

/** One line for the startup log, e.g. `docs=public health.details=never metrics=off`. */
export function describeOperationalExposure(exposure: OperationalExposure, metricsEnabled: boolean): string {
  const docs = exposure.docs === false ? 'off' : exposure.docs.ui ? 'public' : 'public(spec only)';
  return `docs=${docs} health.details=${exposure.healthDetails} metrics=${metricsEnabled ? 'public' : 'off'}`;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function describe(value: unknown): string {
  try {
    return JSON.stringify(value) ?? String(value);
  } catch {
    return String(value);
  }
}
