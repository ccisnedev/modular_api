// ============================================================
// core/modular_api.ts
// ModularApi — main orchestrator.
// Mirror of ModularApi in Dart.
// ============================================================

import type { AddressInfo } from 'node:net';
import type { Server } from 'node:http';
import express, { type Express, type RequestHandler, type Router } from 'express';
import { ModuleBuilder } from './module_builder';
import type { HealthCheck } from './health/health_check';
import { HealthService } from './health/health_service';
import { MetricRegistry, MetricsRegistrar } from './metrics/metric_registry';
import { loggingMiddleware } from './logger/logging_middleware';
import { propagation, type TextMapPropagator } from '@opentelemetry/api';

import { CompositeTextMapPropagator } from './tracing/compositePropagator';
import { tracingMiddleware } from './tracing/tracingMiddleware';
import { TracingOptions } from './tracing/tracingOptions';
import { LogLevel } from './logger/logger';
import { bodyParserErrorHandler } from './body_parser_error_handler';
import { unhandledRequestErrorHandler } from './unhandled_request_error_handler';
import type { Counter, Gauge, Histogram } from './metrics/metric';
import {
  buildRuntimePlugins,
  DOCS_ROUTE_IDS,
  HEALTH_ROUTE_IDS,
  OPENAPI_SPEC_CAPABILITY_ID,
  operationalRoutePaths,
  statusOnlyHealthHandlers,
} from './official_plugins';
import { isValidBodyLimit } from './body_limit';
import { routeResolverMiddleware, type ResolvedRoute } from './resolved_route';
import { canonicalPathMiddleware, STRICT_ROUTER_OPTIONS, STRICT_ROUTING_DEPRECATION } from './canonical_path';
import {
  orderPlugins,
  PluginHostError,
  RuntimePluginHost,
  type Plugin,
  type RegisteredPluginRouteView,
} from './plugin';
import type { GraphqlOptions } from '../graphql/runtime/graphql_runtime_options';
import {
  describeOperationalExposure,
  resolveOperationalExposure,
  type DocsOption,
  type HealthOptions,
  type ManagementOption,
  type MetricsOption,
  type OperationalExposure,
} from './operational_exposure';

export interface ModularApiOptions {
  /** Base path prefix for all module routes. Default: '/api' */
  basePath?: string;
  /**
   * Maximum JSON request body size. Number in bytes or a size string (e.g. '1mb').
   * Default: '100kb' (102400 bytes), matching Express/body-parser.
   */
  jsonBodyLimit?: string | number;
  /** API title shown in Swagger UI. Default: 'API' */
  title?: string;
  /** API version string (e.g. '1.0.0'). Used in health check response. Default: '0.0.0' */
  version?: string;
  /**
   * Release identifier. Defaults to `version-debug`.
   * Override via `process.env.RELEASE_ID`.
   */
  releaseId?: string;
  /**
   * Exposure of `/docs`, `/openapi.json` and `/openapi.yaml` (issue #90, ADR-0007).
   * `false` does not register them. `{ access: 'public', ui: false }` serves the spec without Swagger UI.
   * `{ access: 'protected', authorize }` serves them only when the guard allows the caller.
   *
   * Default: `false` (since 0.9.0).
   */
  docs?: DocsOption;
  /**
   * Health endpoint options (issue #90, ADR-0007). `/health` is always registered and public;
   * `details: 'never'` returns only `{"status": ...}` with the same 200/503 codes.
   * `details: { access: 'protected', authorize }` returns the full document only to allowed callers.
   *
   * Default: `details: 'never'` (since 0.9.0).
   */
  health?: HealthOptions;
  /**
   * Prometheus endpoint and HTTP metrics (issue #90, ADR-0007). Default: false.
   * `{ access: 'public' }` or `{ access: 'protected', authorize }`, with an optional `path` (default '/metrics').
   */
  metrics?: MetricsOption;
  /**
   * Optional second listener for the operational endpoints (issue #93). `false` (the default) changes
   * nothing. `{ port, host = '127.0.0.1', docs = true }` moves `/metrics`, the detail of `/health` and,
   * unless `docs: false`, `/docs` and the OpenAPI document to that listener. The main listener keeps a
   * status-only `/health` (and the probes). A separate port is not a security control by itself.
   */
  management?: ManagementOption;
  /** @deprecated Use `metrics: { access: 'public' }`. Cannot be combined with `metrics`. */
  metricsEnabled?: boolean;
  /** @deprecated Use `metrics: { access, path }`. Cannot be combined with `metrics`. */
  metricsPath?: string;
  /**
   * Default `WWW-Authenticate` challenge (e.g. `'Bearer realm="ops"'`) for a guard that answers
   * `{ result: 'unauthenticated' }` without its own. With neither, that request fails with 500:
   * a 401 is never sent without the header (RFC 9110 §15.5.2).
   */
  operationalChallenge?: string;
  /** Routes excluded from instrumentation. Default: ['/metrics', '/health', '/docs'] */
  excludedMetricsRoutes?: string[];
  /**
   * Minimum log level for the structured JSON logger.
   * Default: LogLevel.info (emits emergency..info, suppresses debug).
   */
  logLevel?: LogLevel;

  /**
   * Opt-in distributed tracing. Absent means off and costs nothing: no tracing
   * middleware is installed and no span is ever created. The application supplies
   * the tracer provider; the framework depends on `@opentelemetry/api` only.
   */
  tracing?: TracingOptions;
  /**
   * OpenAPI `servers` list. Each entry has a `url` and optional `description`.
   * When omitted, `serve()` generates `[{url: 'http://localhost:{port}'}]`.
   */
  servers?: Array<{ url: string; description?: string }>;
  /** GraphQL runtime integration. Disabled by default. */
  graphql?: GraphqlOptions;
  /**
   * Strict routing. Default: true.
   *
   * A use case is reachable only through its canonical path: a different case does not resolve,
   * and repeated slashes or a trailing slash (except `/`) are answered 404 before any middleware
   * registered with `use()` or a plugin runs.
   *
   * `false` restores the permissive routing of 0.7.x and logs a deprecation warning at startup.
   * It lets path variants bypass a middleware that compares `req.path` exactly (issue #47).
   */
  strictRouting?: boolean;
}

/**
 * Main entry point for modular_api.
 *
 * Dart equivalent:
 * ```dart
 * final api = ModularApi(basePath: '/api');
 * api.module('greetings', (m) => m.usecase('hello', SayHello.fromJson));
 * await api.serve(port: 8080);
 * ```
 *
 * TypeScript equivalent:
 * ```ts
 * const api = new ModularApi({ basePath: '/api' });
 * api.module('greetings', (m) => m.usecase('hello', SayHello.fromJson));
 * await api.serve({ port: 8080 });
 * ```
 *
 * Auto-mounted endpoints (see the `docs` and `health` options):
 *   GET /health                        → 200/503 application/health+json (IETF draft)
 *   GET /docs, /openapi.json, .yaml    → Swagger UI and the OpenAPI document
 */
export class ModularApi {
  private readonly app: Express;
  private readonly rootRouter: Router;
  private readonly basePath: string;
  private readonly jsonBodyLimit: string | number;
  private readonly title: string;
  private readonly version: string;
  private readonly middlewares: RequestHandler[] = [];
  private readonly resolvedRoutes: ResolvedRoute[] = [];
  /** `${METHOD} ${path}` -> JSON body limit declared by that use case (issue #43). Per instance. */
  private readonly bodyLimits = new Map<string, string | number>();
  /** One `express.json` parser per distinct limit, built on first use. */
  private readonly jsonParsers = new Map<string | number, RequestHandler>();
  private readonly healthService: HealthService;
  private readonly plugins: Plugin[] = [];
  /** Docs and health exposure, validated in the constructor (issue #90). */
  private readonly exposure: OperationalExposure;

  // Metrics
  private readonly metricsEnabled: boolean;
  private readonly metricsPath: string;
  private readonly excludedMetricsRoutes: string[];
  private readonly metricRegistry?: MetricRegistry;
  private readonly _metricsRegistrar?: MetricsRegistrar;
  private readonly httpRequestsTotal?: Counter;
  private readonly httpRequestsInFlight?: Gauge;
  private readonly httpRequestDuration?: Histogram;

  // Logging
  private readonly logLevel: LogLevel;

  /** Distributed tracing options, or undefined when tracing is off (ADR-0005). */
  private readonly tracing?: TracingOptions;

  // OpenAPI
  private readonly servers?: Array<{ url: string; description?: string }>;
  private readonly graphql?: GraphqlOptions;

  // Routing
  private readonly strictRouting: boolean;

  private management?: Server;

  /**
   * The management listener (issue #93): defined once `serve()` has resolved with `management` set,
   * undefined otherwise. `serve()` keeps returning the main server, so existing callers are unchanged;
   * a read-only property lets tests and applications read its address (`managementServer.address()`),
   * which matters with `port: 0`.
   */
  get managementServer(): Server | undefined {
    return this.management;
  }

  /** Public accessor for custom-metric registration. Undefined when metrics are disabled. */
  get metrics(): MetricsRegistrar | undefined {
    return this._metricsRegistrar;
  }

  constructor(options: ModularApiOptions = {}) {
    this.basePath = options.basePath ?? '/api';
    const requestedLimit = options.jsonBodyLimit ?? '100kb';
    if (isValidBodyLimit(requestedLimit)) {
      this.jsonBodyLimit = requestedLimit;
    } else {
      // An unparseable size would make body-parser apply no limit; keep the cap instead.
      console.warn(
        `[modular_api] jsonBodyLimit '${String(requestedLimit)}' is not a valid size; using the default '100kb'.`,
      );
      this.jsonBodyLimit = '100kb';
    }
    // Validated first: an invalid exposure must stop the API before anything else is built.
    this.exposure = resolveOperationalExposure({
      docs: options.docs,
      health: options.health,
      metrics: options.metrics,
      metricsEnabled: options.metricsEnabled,
      metricsPath: options.metricsPath,
      operationalChallenge: options.operationalChallenge,
      management: options.management,
    });
    this.title = options.title ?? 'Modular API';
    this.version = options.version ?? 'x.y.z';

    this.healthService = new HealthService({
      version: this.version,
      releaseId: options.releaseId,
    });

    // Metrics setup
    this.metricsEnabled = this.exposure.metrics !== false;
    this.metricsPath = this.exposure.metrics === false ? '/metrics' : this.exposure.metrics.path;
    this.excludedMetricsRoutes = options.excludedMetricsRoutes ?? ['/metrics', '/health', '/docs'];

    // Logging
    this.logLevel = options.logLevel ?? LogLevel.info;
    this.tracing = options.tracing;

    // OpenAPI servers
    this.servers = options.servers;
    this.graphql = options.graphql;
    this.strictRouting = options.strictRouting ?? true;

    if (this.metricsEnabled) {
      this.metricRegistry = new MetricRegistry();
      this._metricsRegistrar = new MetricsRegistrar(this.metricRegistry);
      this.httpRequestsTotal = this.metricRegistry.createCounter({
        name: 'http_requests_total',
        help: 'Total number of HTTP requests.',
        labelNames: ['method', 'route', 'status_code'] as const,
      });
      this.httpRequestsInFlight = this.metricRegistry.createGauge({
        name: 'http_requests_in_flight',
        help: 'Number of HTTP requests currently being processed.',
      });
      this.httpRequestDuration = this.metricRegistry.createHistogram({
        name: 'http_request_duration_seconds',
        help: 'HTTP request duration in seconds.',
        labelNames: ['method', 'route', 'status_code'] as const,
      });
    }

    this.app = express();

    this.rootRouter = this.strictRouting ? express.Router(STRICT_ROUTER_OPTIONS) : express.Router();
  }

  /**
   * Register a {@link HealthCheck} to be evaluated on `GET /health`.
   * Returns `this` for method chaining.
   *
   * ```ts
   * api.addHealthCheck(new DatabaseHealthCheck());
   * ```
   */
  addHealthCheck(check: HealthCheck): this {
    this.healthService.addHealthCheck(check);
    return this;
  }

  private jsonParserFor(limit: string | number): RequestHandler {
    let parser = this.jsonParsers.get(limit);
    if (parser === undefined) {
      parser = express.json({ limit });
      this.jsonParsers.set(limit, parser);
    }
    return parser;
  }

  /**
   * Registers a group of use cases under a named module.
   * Returns `this` for method chaining.
   *
   * ```ts
   * api
   *   .module('users', (m) => {
   *     m.usecase('create', CreateUser.fromJson);
   *     m.usecase('list',   ListUsers.fromJson, { method: 'GET' });
   *   })
   *   .module('products', buildProductsModule);
   * ```
   */
  module(name: string, build: (m: ModuleBuilder) => void): this {
    const builder = new ModuleBuilder(this.basePath, name, this.rootRouter, this.strictRouting);
    build(builder);
    builder._mount();
    this.resolvedRoutes.push(...builder._resolvedRoutes);
    for (const [key, limit] of builder._bodyLimits) this.bodyLimits.set(key, limit);
    return this;
  }

  /**
   * Adds an Express middleware to the pipeline.
   * Applied in the order they are registered, before any module handler.
   * Returns `this` for method chaining.
   *
   * ```ts
   * api.use(cors()).use(myAuthMiddleware);
   * ```
   */
  use(middleware: RequestHandler): this {
    this.middlewares.push(middleware);
    return this;
  }

  plugin(plugin: Plugin): this {
    this.plugins.push(plugin);
    return this;
  }

  /**
   * Runs every plugin's `setup()` on a fresh host, the same way for `serve()` and
   * `exportOpenApi()`, so the served and the exported contract cannot diverge (issue #91).
   * `validate()` runs only when serving: it may need the database, and registration is
   * frozen before it, so it cannot change the contract.
   */
  private async setUpPlugins(options: {
    port?: number;
    servers?: Array<{ url: string; description?: string }>;
    healthService: HealthService;
    validate?: boolean;
  }): Promise<RuntimePluginHost> {
    const { port, servers, healthService, validate = true } = options;
    const runtimePlugins = [
      ...this.plugins,
      ...buildRuntimePlugins({
        basePath: this.basePath,
        title: this.title,
        version: this.version,
        port,
        servers,
        healthService,
        exposure: this.exposure,
        graphql: this.graphql,
        metrics:
          this.exposure.metrics !== false &&
          this.metricRegistry &&
          this.httpRequestsTotal &&
          this.httpRequestsInFlight &&
          this.httpRequestDuration
            ? {
                path: this.metricsPath,
                registry: this.metricRegistry,
                requestsTotal: this.httpRequestsTotal,
                requestsInFlight: this.httpRequestsInFlight,
                requestDuration: this.httpRequestDuration,
                excludedRoutes: this.excludedMetricsRoutes,
                access: this.exposure.metrics.access,
              }
            : undefined,
      }),
    ];

    const seenPluginIds = new Set<string>();
    for (const plugin of runtimePlugins) {
      if (seenPluginIds.has(plugin.manifest.id)) {
        throw new PluginHostError(
          'PLUGIN_ID_CONFLICT',
          `Duplicate plugin id: ${plugin.manifest.id}`,
          plugin.manifest.id,
          plugin.manifest.id,
        );
      }
      seenPluginIds.add(plugin.manifest.id);
    }

    const orderedPlugins = orderPlugins(runtimePlugins);

    const pluginHost = new RuntimePluginHost({
      basePath: this.basePath,
      title: this.title,
      version: this.version,
    });

    try {
      for (const plugin of orderedPlugins) {
        pluginHost.beginPluginSetup(plugin.manifest.id);
        try {
          plugin.setup(pluginHost);
        } finally {
          pluginHost.endPluginSetup();
        }
        if (plugin.shutdown) {
          pluginHost.onShutdown(() => plugin.shutdown!());
        }
      }

      pluginHost.freeze();
      if (validate) {
        const validationResults = (await Promise.all(
          orderedPlugins.map(async (plugin) => plugin.validate?.(pluginHost) ?? []),
        )).flat();
        pluginHost.assertValid(validationResults);
      }
    } catch (error) {
      await pluginHost.shutdown();
      throw error;
    }

    return pluginHost;
  }


  /**
   * Returns the complete OpenAPI document without starting the server (issue #91): the same
   * document `/openapi.json` (or `/openapi.yaml`) serves for this configuration, plugin routes
   * included. It opens no port and does not require `docs` to be enabled, so the contract can be
   * published as a build artifact.
   *
   * Every plugin's `setup()` runs on a host that never listens, then the plugins are shut down.
   * `validate()` does not run, so no database is needed. `servers` defaults to the constructor
   * option; when neither is set the document has no `servers` entry.
   *
   * ```ts
   * await writeFile('openapi.json', await api.exportOpenApi());
   * await writeFile('openapi.yaml', await api.exportOpenApi({ format: 'yaml' }));
   * ```
   */
  async exportOpenApi(
    options: { format?: 'json' | 'yaml'; servers?: Array<{ url: string; description?: string }> } = {},
  ): Promise<string> {
    const format = options.format ?? 'json';
    if (format !== 'json' && format !== 'yaml') {
      throw new Error(`[modular_api] Invalid exportOpenApi format: ${String(format)}. Use 'json' or 'yaml'.`);
    }
    // A separate health service: plugin setup registers checks, and exporting must not change
    // what the served /health evaluates.
    const healthService = new HealthService({ version: this.version, releaseId: this.healthService.releaseId });
    const pluginHost = await this.setUpPlugins({
      servers: options.servers ?? this.servers,
      healthService,
      validate: false,
    });
    try {
      const value = pluginHost.resolveCapability(OPENAPI_SPEC_CAPABILITY_ID)?.value as
        | { spec: Record<string, unknown>; yaml: string }
        | undefined;
      if (value === undefined) {
        throw new Error('[modular_api] The OpenAPI plugin did not expose the spec.');
      }
      return format === 'json' ? `${JSON.stringify(value.spec, null, 2)}\n` : value.yaml;
    } finally {
      await pluginHost.shutdown();
    }
  }

  /**
   * Starts the Express server on the given port.
   *
   * Auto-mounts:
   *   GET /health                      → 200/503 application/health+json
   *   GET /docs, /openapi.json, .yaml  → unless `docs: false` (Swagger UI unless `ui: false`)
   *
   * @returns The Node.js http.Server instance
   */
  async serve(options: { port: number; host?: string }): Promise<import('http').Server> {
    const { port, host = '0.0.0.0' } = options;
    const management = this.exposure.management;
    if (management !== false && management.port !== 0 && management.port === port) {
      // Checked before anything is built or bound. Port 0 (ephemeral) never collides.
      throw new Error(
        `[modular_api] management.port (${management.port}) must differ from the main port. ` +
          'Use another port for the management listener.',
      );
    }
    const operationalPaths = operationalRoutePaths(
      this.basePath,
      this.metricsEnabled ? this.metricsPath : undefined,
      this.exposure.healthProbes,
    );
    const pluginHost = await this.setUpPlugins({ port, servers: this.servers, healthService: this.healthService });

    return await new Promise((resolve, reject) => {
      // Logging middleware FIRST — trace_id + structured JSON logs.
      const excludedLogRoutes = [
        operationalPaths.healthPath,
        ...(operationalPaths.livePath && operationalPaths.readyPath
          ? [operationalPaths.livePath, operationalPaths.readyPath]
          : []),
        operationalPaths.docsPath,
        operationalPaths.openApiJsonPath,
        operationalPaths.openApiYamlPath,
        ...(operationalPaths.metricsPath ? [operationalPaths.metricsPath] : []),
      ];
      // Tracing is the OUTERMOST middleware, with logging inside it (runbook D12 as
      // reversed). The logger then runs within the span's active scope and reads
      // `trace_id` and `span_id` from the ambient span on every line. An earlier design
      // had this after logging, which forced the logger to own the trace id and the span
      // to adopt it — and here that meant seeding a parent, whose trace flags made the
      // default ParentBased sampler drop the span entirely.
      //
      // Absent options install nothing, which is what makes tracing free when it is off
      // (gate G3).
      const tracing = this.tracing;
      if (tracing !== undefined) {
        // Publish the chain as the global propagator, which is how satellite packages
        // inject it. @macss/modular-api-rest-client does not depend on this package (D21),
        // so it cannot reach our W3C propagator — and per the OpenTelemetry API's guidance
        // it should not: instrumentation libraries read the global, the host sets it.
        //
        // That indirection also means whatever chain the application configured is honoured
        // on outbound calls, including a Cloud Trace propagator it appended.
        const propagators = tracing.policy.propagators;
        if (propagators.length > 0) {
          propagation.setGlobalPropagator(
            propagators.length === 1
              ? (propagators[0] as TextMapPropagator)
              : new CompositeTextMapPropagator(propagators),
          );
        }

        this.app.use(
          tracingMiddleware({
            tracer: tracing.tracer,
            policy: tracing.policy,
            excludedRoutes: excludedLogRoutes,
          }),
        );
      }

      this.app.use(
        loggingMiddleware({
          logLevel: this.logLevel,
          serviceName: this.title,
          excludedRoutes: excludedLogRoutes,
          ...(this.tracing?.traceFieldFormatter === undefined
            ? {}
            : { traceFieldFormatter: this.tracing.traceFieldFormatter }),
        }),
      );

      // Body parsing AFTER loggingMiddleware — SyntaxErrors now have trace_id.
      // The limit is picked per request: the use case's own, else the instance's (issue #43).
      this.app.use((req, res, next) => {
        const limit = this.bodyLimits.get(`${req.method.toUpperCase()} ${req.path}`);
        this.jsonParserFor(limit ?? this.jsonBodyLimit)(req, res, next);
      });
      this.app.use(bodyParserErrorHandler);

      // Route resolution: every plugin and user middleware can read the use case that will run,
      // so access control does not have to compare the raw path (issue #47).
      this.app.use(routeResolverMiddleware(this.resolvedRoutes));

      pluginHost.applyMiddlewares('preRouting', this.app);

      // Non-canonical paths end here (issue #47): after the preRouting slot, which sees every
      // request like logging and tracing do, so metrics count them; before any middleware
      // registered with use(), the preHandler slot and the routes.
      if (this.strictRouting) {
        this.app.use(canonicalPathMiddleware);
      } else {
        console.warn(STRICT_ROUTING_DEPRECATION);
      }

      // Register middlewares before routes
      for (const mw of this.middlewares) {
        this.app.use(mw);
      }

      pluginHost.applyMiddlewares('preHandler', this.app);
      pluginHost.applyMiddlewares('postHandler', this.app);

      if (management === false) {
        pluginHost.applyRoutes(this.rootRouter);
      } else {
        // Routes that move to the management listener: every operational route, except the docs
        // routes when `management.docs` is false. Health is the exception: it stays on the main
        // listener too, with a status-only handler, so a stuck main listener is still detectable.
        const stays = (route: RegisteredPluginRouteView): boolean => !moves(route, management.docs);
        pluginHost.applyRoutes(this.rootRouter, {
          filter: (route) => stays(route) || HEALTH_ROUTE_IDS.has(route.id),
          handlerOverrides: statusOnlyHealthHandlers(this.healthService),
        });
      }

      // Module use case routes.
      this.app.use(this.rootRouter);
      this.app.use(unhandledRequestErrorHandler);

      let shutdownDone: Promise<void> = Promise.resolve();
      const server = this.app.listen(port, host, () => {
        const address = server.address();
        const resolvedPort = typeof address === 'object' && address ? address.port : port;
        // The effective exposure, so a misconfiguration shows at deploy time (issue #90).
        // URLs are printed only for endpoints that are registered, and only where they are served.
        console.log(`Operational endpoints: ${describeOperationalExposure(this.exposure)}`);
        const mainBase = `http://localhost:${resolvedPort}`;
        const statusOnly = management === false ? '' : ' (status only)';
        console.log(`Health → ${mainBase}${operationalPaths.healthPath}${statusOnly}`);
        if (operationalPaths.livePath && operationalPaths.readyPath) {
          console.log(`Liveness → ${mainBase}${operationalPaths.livePath}${statusOnly}`);
          console.log(`Readiness → ${mainBase}${operationalPaths.readyPath}${statusOnly}`);
        }
        if (management === false) {
          this.logDocsUrls(mainBase, operationalPaths);
          if (operationalPaths.metricsPath) {
            console.log(`Metrics → ${mainBase}${operationalPaths.metricsPath}`);
          }
          resolve(server);
          return;
        }

        void this.startManagement(server, pluginHost, management, excludedLogRoutes).then(
          (managementServer) => {
            this.management = managementServer;
            const managementAddress = managementServer.address() as AddressInfo;
            const managementBase = `http://${management.host}:${managementAddress.port}`;
            console.log(`Management listener → ${managementBase}`);
            console.log(`Health → ${managementBase}${operationalPaths.healthPath}`);
            if (operationalPaths.livePath && operationalPaths.readyPath) {
              console.log(`Liveness → ${managementBase}${operationalPaths.livePath}`);
              console.log(`Readiness → ${managementBase}${operationalPaths.readyPath}`);
            }
            this.logDocsUrls(management.docs ? managementBase : mainBase, operationalPaths);
            if (operationalPaths.metricsPath) {
              console.log(`Metrics → ${managementBase}${operationalPaths.metricsPath}`);
            }
            resolve(server);
          },
          (error: unknown) => {
            // The management port could not be bound: nothing is left listening, and the plugins
            // shut down through the main server's own close handler (exactly once).
            server.close(() => {
              void shutdownDone.then(() => reject(error));
            });
            server.closeIdleConnections();
          },
        );
      });

      server.on('close', () => {
        // Tracing's shutdown callback runs alongside the plugin host's, not as a plugin.
        // There is deliberately no tracing plugin: every responsibility ADR-0005 decision
        // 4 gave one was reassigned by a later decision, and what remained was a plugin
        // whose setup() did nothing (see ADR-0005 A7).
        //
        // The framework owns the timing; the application owns the provider. A callback
        // that rejects is swallowed — losing telemetry is bad, failing to stop is worse.
        const onShutdown = this.tracing?.onShutdown;
        shutdownDone = (async () => {
          if (onShutdown !== undefined) {
            try {
              await onShutdown();
            } catch {
              // Intentionally ignored.
            }
          }
          await pluginHost.shutdown();
        })();
      });
    });
  }

  /** Prints the docs URLs under the base of the listener that serves them. */
  private logDocsUrls(base: string, paths: ReturnType<typeof operationalRoutePaths>): void {
    if (this.exposure.docs === false) {
      return;
    }
    if (this.exposure.docs.ui) {
      console.log(`Docs  → ${base}${paths.docsPath}`);
    }
    console.log(`OpenAPI JSON → ${base}${paths.openApiJsonPath}`);
    console.log(`OpenAPI YAML → ${base}${paths.openApiYamlPath}`);
  }

  /**
   * Binds the management listener (issue #93) and ties its lifetime to the main one: closing either
   * closes the other. The main listener closes first when it is the one closed (its `close` event
   * fires once it has drained, then the management listener is closed). Closing the management
   * listener first closes the main one when the management listener has drained.
   *
   * It runs only the framework's own pipeline: logging and the operational routes. Middlewares
   * registered with `use()`, plugin middlewares, tracing and the metrics middleware never run here,
   * so management traffic is not counted and no application auth or CORS applies to it.
   * Business routes are not mounted, so they answer 404.
   */
  private async startManagement(
    main: Server,
    pluginHost: RuntimePluginHost,
    management: { port: number; host: string; docs: boolean },
    excludedLogRoutes: string[],
  ): Promise<Server> {
    const app = express();
    app.use(
      loggingMiddleware({
        logLevel: this.logLevel,
        serviceName: this.title,
        excludedRoutes: excludedLogRoutes,
        ...(this.tracing?.traceFieldFormatter === undefined
          ? {}
          : { traceFieldFormatter: this.tracing.traceFieldFormatter }),
      }),
    );
    if (this.strictRouting) {
      app.use(canonicalPathMiddleware);
    }
    const router = this.strictRouting ? express.Router(STRICT_ROUTER_OPTIONS) : express.Router();
    pluginHost.applyRoutes(router, { filter: (route) => moves(route, management.docs) });
    app.use(router);
    app.use(unhandledRequestErrorHandler);

    const server = await new Promise<Server>((resolve, reject) => {
      const listener = app.listen(management.port, management.host);
      listener.once('error', reject);
      listener.once('listening', () => {
        listener.off('error', reject);
        resolve(listener);
      });
    });

    main.on('close', () => closeIfListening(server));
    server.on('close', () => closeIfListening(main));
    return server;
  }
}

/** True when the route is served by the management listener rather than the main one (issue #93). */
function moves(route: RegisteredPluginRouteView, docsMove: boolean): boolean {
  if (route.visibility !== 'operational') {
    return false;
  }
  return docsMove || !DOCS_ROUTE_IDS.has(route.id);
}

function closeIfListening(server: Server): void {
  if (server.listening) {
    server.close();
    server.closeIdleConnections();
  }
}
