import { buildOpenApiSpec, jsonToYaml } from '../openapi/openapi';
import { buildSwaggerDocsHtml } from '../openapi/swagger_docs';
import { GraphqlRuntimePlugin } from '../graphql/runtime/graphql_runtime_plugin';
import type { GraphqlOptions } from '../graphql/runtime/graphql_runtime_options';
import type { HealthService } from './health/health_service';
import type { Counter, Gauge, Histogram } from './metrics/metric';
import { metricsMiddleware } from './metrics/metrics_middleware';
import type { MetricRegistry } from './metrics/metric_registry';
import { apiRegistry } from './registry';
import {
  FALL_THROUGH_TO_NOT_FOUND,
  nativeRequestOf,
  type CapabilityHandle,
  type Plugin,
  type PluginHost,
  type PluginManifest,
  type PluginRequestContext,
  type PluginResponse,
  type PluginRoute,
  type RegisteredPluginRouteView,
} from './plugin';
import { isValidChallenge, type OperationalExposure, type ResolvedAccess } from './operational_exposure';
import { evaluateGuard, operationalRequestFrom, type GuardResult, type OperationalGuard, type OperationalRequest } from './operational_guard';

export const OPENAPI_SPEC_CAPABILITY_ID = 'modular_api.openapi.spec';
const OFFICIAL_PLUGIN_HOST_RANGE = '>=0.1.0 <0.2.0';

export interface OperationalRoutePaths {
  healthPath: string;
  /** Present only when `health.probes` is on (issue #92). */
  livePath?: string;
  readyPath?: string;
  docsPath: string;
  openApiJsonPath: string;
  openApiYamlPath: string;
  metricsPath?: string;
}

interface BuildRuntimePluginsOptions {
  basePath: string;
  title: string;
  version: string;
  /** Absent when exporting the spec without a server (issue #91). */
  port?: number;
  servers?: Array<{ url: string; description?: string }>;
  healthService: HealthService;
  /** Docs, health and metrics exposure (issue #90). */
  exposure: Pick<OperationalExposure, 'docs' | 'healthDetails' | 'healthProbes' | 'challenge'>;
  graphql?: GraphqlOptions;
  metrics?: {
    path: string;
    registry: MetricRegistry;
    requestsTotal: Counter;
    requestsInFlight: Gauge;
    requestDuration: Histogram;
    excludedRoutes: string[];
    access: ResolvedAccess;
  };
}

interface OpenApiSpecCapabilityValue {
  spec: Record<string, unknown>;
  yaml: string;
  specUrl: string;
}

export function operationalRoutePaths(basePath: string, metricsPath?: string, probes = false): OperationalRoutePaths {
  return {
    healthPath: joinPath(basePath, '/health'),
    ...(probes ? { livePath: joinPath(basePath, '/health/live'), readyPath: joinPath(basePath, '/health/ready') } : {}),
    docsPath: joinPath(basePath, '/docs'),
    openApiJsonPath: joinPath(basePath, '/openapi.json'),
    openApiYamlPath: joinPath(basePath, '/openapi.yaml'),
    metricsPath: metricsPath ? joinPath(basePath, metricsPath) : undefined,
  };
}

/**
 * Merges plugin-contributed routes into the generated OpenAPI spec (ADR-0003).
 * Only `custom` and `transport` routes that declare an `openapi` operation are
 * documented; `operational` routes do not belong to the business contract.
 */
export function mergePluginRoutesIntoSpec(
  spec: Record<string, unknown>,
  routes: RegisteredPluginRouteView[],
): void {
  const paths = (spec.paths ?? {}) as Record<string, Record<string, unknown>>;
  spec.paths = paths;

  for (const route of routes) {
    if (route.visibility === 'operational' || !route.openapi) {
      continue;
    }

    const pathItem = (paths[route.path] ?? {}) as Record<string, unknown>;
    pathItem[route.method.toLowerCase()] = route.openapi;
    paths[route.path] = pathItem;
  }
}

export function buildRuntimePlugins(options: BuildRuntimePluginsOptions): Plugin[] {
  const plugins: Plugin[] = [
    new HealthRuntimePlugin(options.healthService, options.exposure.healthDetails, options.exposure.healthProbes),
    new GraphqlRuntimePlugin(options.graphql, options.healthService),
  ];

  if (options.metrics) {
    plugins.push(
      new MetricsRuntimePlugin(
        options.basePath,
        options.metrics,
        options.exposure.challenge,
        options.exposure.healthProbes,
      ),
    );
  }

  plugins.push(
    new OpenApiRuntimePlugin({
      basePath: options.basePath,
      title: options.title,
      version: options.version,
      port: options.port,
      servers: options.servers,
      access: options.exposure.docs === false ? false : options.exposure.docs.access,
      challenge: options.exposure.challenge,
    }),
  );

  if (options.exposure.docs !== false && options.exposure.docs.ui) {
    plugins.push(new DocsRuntimePlugin(options.exposure.docs.access, options.exposure.challenge));
  }

  return plugins;
}

class HealthRuntimePlugin implements Plugin {
  readonly manifest: PluginManifest = {
    id: 'modular_api.health',
    displayName: 'Health Plugin',
    version: '0.1.0',
    hostApiVersion: OFFICIAL_PLUGIN_HOST_RANGE,
  };

  constructor(
    private readonly healthService: HealthService,
    private readonly details: OperationalExposure['healthDetails'],
    private readonly probes: boolean,
  ) {}

  setup(host: PluginHost): void {
    const evaluated = async (context: PluginRequestContext): Promise<PluginResponse> => {
      const showDetails = await this.showDetails(context);
      const health = await this.healthService.evaluate();
      return this.respond(health.httpStatusCode, showDetails ? health.toJson() : { status: health.status });
    };

    host.registerRoute({
      id: 'health.endpoint',
      method: 'GET',
      path: '/health',
      visibility: 'operational',
      handler: evaluated,
    });

    if (!this.probes) {
      return;
    }

    // Liveness answers whether the process can serve a request. It never runs the registered checks:
    // a shared dependency that is down must not make the orchestrator restart every replica (#92).
    host.registerRoute({
      id: 'health.live.endpoint',
      method: 'GET',
      path: '/health/live',
      visibility: 'operational',
      handler: async (context) => {
        const showDetails = await this.showDetails(context);
        const { version, releaseId } = this.healthService;
        return this.respond(200, showDetails ? { status: 'pass', version, releaseId } : { status: 'pass' });
      },
    });

    // Readiness answers whether the instance should receive traffic: the checks, like /health.
    host.registerRoute({
      id: 'health.ready.endpoint',
      method: 'GET',
      path: '/health/ready',
      visibility: 'operational',
      handler: evaluated,
    });
  }

  private respond(status: number, body: Record<string, unknown>): PluginResponse {
    // The answer depends on the caller's credentials, so no cache may reuse it for someone else.
    return healthResponse(status, body, typeof this.details !== 'string');
  }

  /**
   * Protected details never turn into 401/403/404: a probe without credentials still gets the status.
   * A guard that fails also yields the status only, logged, instead of a 500 that would read as down.
   */
  private async showDetails(context: PluginRequestContext): Promise<boolean> {
    if (typeof this.details === 'string') {
      return this.details === 'always';
    }
    try {
      const decision = await evaluateGuard(this.details.authorize, requestForGuard(context));
      return decision.result === 'allow';
    } catch (error) {
      context.logger?.error('Operational guard failed; serving /health without details', { error: String(error) });
      return false;
    }
  }
}

function healthResponse(status: number, body: Record<string, unknown>, noStore: boolean): PluginResponse {
  return {
    status,
    contentType: 'application/health+json; charset=utf-8',
    ...(noStore ? { headers: { 'Cache-Control': 'no-store' } } : {}),
    // `status` is the only required field of the format (draft-inadarei-api-health-check);
    // version, release id and check output stay private unless details are exposed (#90).
    body,
  };
}

/** Route ids of the health plugin: the only operational routes that stay on the main listener (#93). */
export const HEALTH_ROUTE_IDS: ReadonlySet<string> = new Set([
  'health.endpoint',
  'health.live.endpoint',
  'health.ready.endpoint',
]);

/** Route ids of the documentation routes, which follow `management.docs` (#93). */
export const DOCS_ROUTE_IDS: ReadonlySet<string> = new Set([
  'docs.endpoint',
  'openapi.json.endpoint',
  'openapi.yaml.endpoint',
]);

/**
 * The health handlers the main listener serves when a management listener exists (issue #93):
 * `{status}` with the usual 200/503, whatever `health.details` says, so a stuck main listener stays
 * detectable. Keyed by route id, to override the handlers the health plugin registered.
 */
export function statusOnlyHealthHandlers(healthService: HealthService): Map<string, PluginRoute['handler']> {
  const evaluated = async (): Promise<PluginResponse> => {
    const health = await healthService.evaluate();
    return healthResponse(health.httpStatusCode, { status: health.status }, false);
  };
  return new Map<string, PluginRoute['handler']>([
    ['health.endpoint', evaluated],
    ['health.ready.endpoint', evaluated],
    ['health.live.endpoint', async () => healthResponse(200, { status: 'pass' }, false)],
  ]);
}

class MetricsRuntimePlugin implements Plugin {
  readonly manifest: PluginManifest = {
    id: 'modular_api.metrics',
    displayName: 'Metrics Plugin',
    version: '0.1.0',
    hostApiVersion: OFFICIAL_PLUGIN_HOST_RANGE,
  };

  constructor(
    private readonly basePath: string,
    private readonly options: BuildRuntimePluginsOptions['metrics'],
    private readonly challenge: string | undefined,
    private readonly healthProbes: boolean,
  ) {}

  setup(host: PluginHost): void {
    if (!this.options) {
      return;
    }

    const paths = operationalRoutePaths(this.basePath, this.options.path, this.healthProbes);
    const configuredExcluded = this.options.excludedRoutes.map((route) => joinPath(this.basePath, route));
    const excludedRoutes = [...new Set([
      ...configuredExcluded,
      paths.healthPath,
      ...(paths.livePath && paths.readyPath ? [paths.livePath, paths.readyPath] : []),
      paths.docsPath,
      paths.openApiJsonPath,
      paths.openApiYamlPath,
      ...(paths.metricsPath ? [paths.metricsPath] : []),
    ])];

    host.registerMiddleware({
      id: 'metrics.middleware',
      slot: 'preRouting',
      order: 0,
      handler: metricsMiddleware({
        requestsTotal: this.options.requestsTotal,
        requestsInFlight: this.options.requestsInFlight,
        requestDuration: this.options.requestDuration,
        excludedRoutes,
        // Plugin routes also get their real route label instead of UNMATCHED (ADR-0003).
        // User plugins run setup() before official plugins, so their routes are visible here.
        registeredPaths: [
          ...apiRegistry.routes.map((route) => route.path),
          ...host.routes().map((route) => route.path),
        ],
      }),
    });

    host.registerRoute({
      id: 'metrics.endpoint',
      method: 'GET',
      path: this.options.path,
      visibility: 'operational',
      handler: guarded(this.options.access, this.challenge, () => ({
        status: 200,
        contentType: 'text/plain; version=0.0.4; charset=utf-8',
        body: this.options?.registry.serialize(),
      })),
    });
  }
}

class OpenApiRuntimePlugin implements Plugin {
  readonly manifest: PluginManifest = {
    id: 'modular_api.openapi',
    displayName: 'OpenAPI Plugin',
    version: '0.1.0',
    hostApiVersion: OFFICIAL_PLUGIN_HOST_RANGE,
  };

  constructor(
    private readonly options: {
      basePath: string;
      title: string;
      version: string;
      port?: number;
      servers?: Array<{ url: string; description?: string }>;
      /** `false` with `docs: false`: the spec is still built for other plugins, but not served. */
      access: ResolvedAccess | false;
      challenge: string | undefined;
    },
  ) {}

  setup(host: PluginHost): void {
    const spec = buildOpenApiSpec({
      title: this.options.title,
      port: this.options.port,
      version: this.options.version,
      servers: this.options.servers,
    });
    mergePluginRoutesIntoSpec(spec, host.routes());
    const yaml = jsonToYaml(spec);
    const specUrl = operationalRoutePaths(this.options.basePath).openApiJsonPath;

    host.exposeCapability({
      id: OPENAPI_SPEC_CAPABILITY_ID,
      version: '1.0.0',
      value: { spec, yaml, specUrl },
    });

    const access = this.options.access;
    if (access === false) {
      return;
    }

    host.registerRoute({
      id: 'openapi.json.endpoint',
      method: 'GET',
      path: '/openapi.json',
      visibility: 'operational',
      handler: guarded(access, this.options.challenge, () => ({
        status: 200,
        contentType: 'application/json; charset=utf-8',
        body: spec,
      })),
    });

    host.registerRoute({
      id: 'openapi.yaml.endpoint',
      method: 'GET',
      path: '/openapi.yaml',
      visibility: 'operational',
      handler: guarded(access, this.options.challenge, () => ({
        status: 200,
        contentType: 'application/x-yaml; charset=utf-8',
        body: yaml,
      })),
    });
  }
}

class DocsRuntimePlugin implements Plugin {
  readonly manifest: PluginManifest = {
    id: 'modular_api.docs',
    displayName: 'Docs Plugin',
    version: '0.1.0',
    hostApiVersion: OFFICIAL_PLUGIN_HOST_RANGE,
  };

  constructor(
    private readonly access: ResolvedAccess,
    private readonly challenge: string | undefined,
  ) {}

  setup(host: PluginHost): void {
    const specCapability = host.requireCapability(OPENAPI_SPEC_CAPABILITY_ID) as CapabilityHandle<OpenApiSpecCapabilityValue>;
    const html = buildSwaggerDocsHtml({
      title: host.metadata().title,
      specUrl: specCapability.value.specUrl,
    });

    host.registerRoute({
      id: 'docs.endpoint',
      method: 'GET',
      path: '/docs',
      visibility: 'operational',
      handler: guarded(this.access, this.challenge, () => ({
        status: 200,
        contentType: 'text/html; charset=utf-8',
        body: html,
      })),
    });
  }
}

/**
 * Wraps an operational handler with its access. Public handlers are returned unchanged. A protected
 * one runs the guard first; a guard that throws or misbehaves propagates to the 500 handler, so the
 * endpoint's content is never served by mistake.
 */
function guarded(
  access: ResolvedAccess,
  defaultChallenge: string | undefined,
  handler: () => PluginResponse,
): PluginRoute['handler'] {
  if (access.access === 'public') {
    return handler;
  }
  const authorize: OperationalGuard = access.authorize;
  return async (context) => {
    const decision: GuardResult = await evaluateGuard(authorize, requestForGuard(context));
    // Every answer of a protected endpoint depends on the caller's credentials (RFC 9111 §5.2.2.5).
    const noStore = { 'Cache-Control': 'no-store' };
    switch (decision.result) {
      case 'allow': {
        const response = handler();
        return { ...response, headers: { ...response.headers, ...noStore } };
      }
      case 'unauthenticated': {
        // RFC 9110 §15.5.2: a 401 MUST carry WWW-Authenticate. The framework never invents a scheme.
        const challenge = decision.challenge ?? defaultChallenge;
        if (!isValidChallenge(challenge)) {
          throw new Error(
            "[modular_api] An operational guard returned 'unauthenticated' without a valid challenge, and no " +
              '`operationalChallenge` is configured. A 401 without WWW-Authenticate is not sent.',
          );
        }
        return { status: 401, headers: { 'WWW-Authenticate': challenge, ...noStore }, body: { error: 'Unauthorized' } };
      }
      case 'forbidden':
        return { status: 403, headers: noStore, body: { error: 'Forbidden' } };
      case 'notfound':
        return FALL_THROUGH_TO_NOT_FOUND;
    }
  };
}

function requestForGuard(context: PluginRequestContext): OperationalRequest {
  const req = nativeRequestOf(context);
  if (!req) {
    throw new Error('[modular_api] The native request is not available to the operational guard.');
  }
  return operationalRequestFrom(req);
}

function normalizeBasePath(basePath: string): string {
  if (!basePath || basePath === '/') {
    return '/';
  }

  return `/${basePath.trim().replace(/^\/+|\/+$/g, '')}`;
}

function normalizeRelativePath(path: string): string {
  const trimmed = path.trim();
  if (!trimmed) {
    throw new Error('Plugin route path cannot be empty');
  }

  return `/${trimmed.replace(/^\/+|\/+$/g, '')}`;
}

function joinPath(basePath: string, relativePath: string): string {
  const normalizedBasePath = normalizeBasePath(basePath);
  const normalizedRelativePath = normalizeRelativePath(relativePath);

  if (normalizedBasePath === '/') {
    return normalizedRelativePath;
  }

  return `${normalizedBasePath}${normalizedRelativePath}`.replace(/\/+/g, '/');
}