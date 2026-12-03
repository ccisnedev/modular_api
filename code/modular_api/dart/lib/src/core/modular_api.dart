import 'dart:io';
import 'package:modular_api/modular_api.dart';
import 'package:modular_api/src/core/error_response_middleware.dart';
import 'package:modular_api/src/graphql/runtime/graphql_runtime_health.dart';
import 'package:modular_api/src/core/logger/logging_middleware.dart';
import 'package:modular_api/src/core/metrics/metric_registry.dart';
import 'package:dartastic_opentelemetry_api/dartastic_opentelemetry_api.dart'
    show OTelAPI;
import 'package:modular_api/src/core/official_plugins.dart';
import 'package:modular_api/src/core/operational_exposure.dart';
import 'package:modular_api/src/core/resolved_route.dart';
import 'package:modular_api/src/core/tracing/tracing_middleware.dart';
import 'package:modular_api/src/core/usecase/usecase_http_handler.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

final apiRegistry = _ApiRegistry();

typedef UseCaseFactory = UseCase Function(Map<String, dynamic> json);

class ModularApi {
  final Router _root = Router();
  final List<Middleware> _middlewares = [];
  final List<ResolvedRoute> _resolvedRoutes = [];
  final List<Plugin> _plugins = [];
  final String basePath;
  final String title;
  final String version;
  final HealthService _healthService;
  final GraphqlOptions? graphql;

  /// Docs and health exposure, resolved in the constructor (issue #90).
  final OperationalExposure _exposure;
  HttpServer? _managementServer;
  final GraphqlRuntimeState _graphqlRuntimeState = GraphqlRuntimeState.disabled();

  // ── Logger ──
  final LogLevel logLevel;

  /// Distributed tracing options, or `null` when tracing is off (ADR-0005).
  final TracingOptions? tracing;

  /// Default maximum size in bytes of a use case request body; `null` = no limit.
  final int? jsonBodyLimit;

  // ── OpenAPI ──
  final List<Map<String, String>>? servers;

  // ── Metrics ──
  /// Whether the metrics endpoint is registered.
  @Deprecated('Use `metrics: MetricsExposure.public()`. Read-only alias.')
  bool get metricsEnabled => _exposure.metricsEnabled;

  /// Path of the metrics endpoint relative to `basePath`.
  @Deprecated('Use `metrics: MetricsExposure.public(path: ...)`. Read-only alias.')
  String get metricsPath => _exposure.metricsPath ?? '/metrics';
  final List<String> _excludedMetricsRoutes;
  MetricRegistry? _metricRegistry;
  MetricsRegistrar? _metricsRegistrar;

  // Built-in metrics (initialised lazily when metricsEnabled).
  Counter? _httpRequestsTotal;
  Gauge? _httpRequestsInFlight;
  Histogram? _httpRequestDuration;

  /// Public accessor for custom-metric registration.
  /// Returns `null` when metrics are disabled.
  MetricsRegistrar? get metrics => _metricsRegistrar;

  /// The management listener (issue #93): set once [serve] has completed with `management`
  /// configured, `null` otherwise. [serve] keeps returning the main server; this read-only getter
  /// gives access to the management one, whose `port` matters with `ManagementListener(port: 0)`.
  /// Closing either server closes the other.
  HttpServer? get managementServer => _managementServer;

  /// Creates a new ModularApi instance.
  ///
  /// [version] — API version (e.g. '1.0.0'). Used in health check response.
  /// [releaseId] — Defaults to `version-debug`. Override at compile time:
  ///   `dart compile exe --define=RELEASE_ID=1.2.3 bin/main.dart`
  /// [servers] — OpenAPI `servers` list. Each entry is a map with `url` and
  /// optional `description`. When omitted, `serve()` generates
  /// `[{url: 'http://localhost:{port}'}]` automatically.
  /// [metrics] — Opt-in Prometheus endpoint and HTTP metrics (issue #90,
  /// ADR-0007): [MetricsExposure.off] (the default), [MetricsExposure.public]
  /// or [MetricsExposure.protected], with an optional `path` (default `/metrics`).
  /// [metricsEnabled] — Deprecated alias of `metrics: MetricsExposure.public()`.
  /// [metricsPath] — Deprecated alias of `MetricsExposure.public(path: ...)`.
  /// Combining either with [metrics] throws [ArgumentError].
  /// [operationalChallenge] — Default `WWW-Authenticate` challenge, e.g.
  /// `'Bearer realm="ops"'`, for a guard that answers
  /// [GuardResult.unauthenticated] without its own. With neither, that request
  /// fails with 500: a 401 is never sent without the header (RFC 9110 15.5.2).
  /// Empty, multi-line or NUL-containing values throw [ArgumentError].
  /// [excludedMetricsRoutes] — Routes excluded from instrumentation.
  /// [logLevel] — Minimum RFC 5424 severity to emit (default `LogLevel.info`).
  /// [tracing] — Opt-in distributed tracing. Absent means off and costs nothing:
  /// no tracing middleware is installed and no span is ever created. The
  /// application supplies the tracer provider; the framework depends on the
  /// OpenTelemetry API only. See [TracingOptions].
  /// [jsonBodyLimit] — Opt-in default maximum size, in bytes, of a use case
  /// request body. `null` (the default) means no limit. A body over the limit
  /// is answered with 413 `{"error":"Request body too large"}` before it is
  /// fully buffered. A use case can override it with its own `jsonBodyLimit`
  /// in [ModuleBuilder.usecase]. A negative value throws [ArgumentError] when a
  /// use case is registered.
  /// [docs] — Exposure of `/docs`, `/openapi.json` and `/openapi.yaml` (issue
  /// #90, ADR-0007). [DocsExposure.off] does not register them;
  /// `DocsExposure.public(ui: false)` serves the spec without Swagger UI.
  /// `null` (the default) means [DocsExposure.off] (since 0.9.0).
  /// [health] — Health endpoint options. `/health` is always registered and
  /// public; `HealthDetails.never` returns only `{"status": ...}` with the same
  /// 200/503 codes. An unset `details` means [HealthDetails.never] (since 0.9.0).
  /// `HealthOptions(probes: true)` also registers `/health/live` (never runs the
  /// checks) and `/health/ready` (runs them like `/health`), issue #92.
  /// [management] — Optional second listener for the operational endpoints (issue
  /// #93). `null` (the default) changes nothing. `ManagementListener(port: ...)`
  /// serves `/metrics`, the detail of `/health` and, unless `docs: false`, the docs
  /// from that listener (default host `127.0.0.1`); the main listener keeps a
  /// status-only `/health` and the probes. A separate port is not a security
  /// control by itself: restrict it with network controls.
  ModularApi({
    this.basePath = '/api',
    this.title = 'Modular API',
    this.version = 'x.y.z',
    this.graphql,
    String? releaseId,
    this.servers,
    MetricsExposure? metrics,
    @Deprecated('Use `metrics: MetricsExposure.public()`.')
    bool? metricsEnabled,
    @Deprecated('Use `metrics: MetricsExposure.public(path: ...)`.')
    String? metricsPath,
    String? operationalChallenge,
    List<String>? excludedMetricsRoutes,
    this.logLevel = LogLevel.info,
    this.tracing,
    this.jsonBodyLimit,
    DocsExposure? docs,
    HealthOptions? health,
    ManagementListener? management,
  })  : _exposure = resolveOperationalExposure(
          docs: docs,
          health: health,
          metrics: metrics,
          metricsEnabled: metricsEnabled,
          metricsPath: metricsPath,
          operationalChallenge: operationalChallenge,
          management: management,
        ),
        _healthService = HealthService(
          version: version,
          releaseId: releaseId,
        ),
        _excludedMetricsRoutes = excludedMetricsRoutes ??
            ['/metrics', '/health', '/docs', '/docs/'] {
      _healthService.addHealthCheck(GraphqlRuntimeHealthCheck(_graphqlRuntimeState));

    if (_exposure.metricsEnabled) {
      _metricRegistry = MetricRegistry();
      _metricsRegistrar = MetricsRegistrar(_metricRegistry!);
      _httpRequestsTotal = _metricRegistry!.createCounter(
        name: 'http_requests_total',
        help: 'Total number of HTTP requests.',
      );
      _httpRequestsInFlight = _metricRegistry!.createGauge(
        name: 'http_requests_in_flight',
        help: 'Number of HTTP requests currently being processed.',
      );
      _httpRequestDuration = _metricRegistry!.createHistogram(
        name: 'http_request_duration_seconds',
        help: 'HTTP request duration in seconds.',
      );
    }
  }

  /// Register a [HealthCheck] to be evaluated on `GET /health`.
  ///
  /// ```dart
  /// api.addHealthCheck(DatabaseHealthCheck());
  /// ```
  ModularApi addHealthCheck(HealthCheck check) {
    _healthService.addHealthCheck(check);
    return this;
  }

  ModularApi module(String name, void Function(ModuleBuilder) build) {
    final m = ModuleBuilder(
      basePath: basePath,
      moduleName: name,
      root: _root,
      jsonBodyLimit: jsonBodyLimit,
    );

    build(m);
    m._mount();
    _resolvedRoutes.addAll(m._resolvedRoutes);

    return this;
  }

  ModularApi use(Middleware middleware) {
    _middlewares.add(middleware);
    return this;
  }

  ModularApi plugin(Plugin plugin) {
    _plugins.add(plugin);
    return this;
  }

  /// Runs every plugin's `setup()` on a fresh host, the same way for [serve] and
  /// [exportOpenApi], so the served and the exported contract cannot diverge
  /// (issue #91). `validate()` runs only when serving: it may need the database,
  /// and registration is frozen before it, so it cannot change the contract.
  Future<RuntimePluginHost> _setUpPlugins({
    int? port,
    List<Map<String, String>>? servers,
    required HealthService healthService,
    required GraphqlRuntimeState graphqlRuntimeState,
    bool validate = true,
  }) async {
    final runtimePlugins = [
      ..._plugins,
      ...await buildRuntimePlugins(
        basePath: basePath,
        title: title,
        version: version,
        port: port,
        healthService: healthService,
        exposure: _exposure,
        registeredPaths: apiRegistry.routes.map((route) => route.path).toList(),
        servers: servers,
        metricRegistry: _metricRegistry,
        requestsTotal: _httpRequestsTotal,
        requestsInFlight: _httpRequestsInFlight,
        requestDuration: _httpRequestDuration,
        metricsPath: _exposure.metricsPath,
        excludedMetricsRoutes: _excludedMetricsRoutes,
        graphql: graphql,
        graphqlRuntimeState: graphqlRuntimeState,
      ),
    ];

    final seenPluginIds = <String>{};
    for (final plugin in runtimePlugins) {
      if (!seenPluginIds.add(plugin.manifest.id)) {
        throw PluginHostError(
          'PLUGIN_ID_CONFLICT',
          'Duplicate plugin id: ${plugin.manifest.id}',
          resourceId: plugin.manifest.id,
        );
      }
    }

    final orderedPlugins = orderPlugins(runtimePlugins);

    final pluginHost = RuntimePluginHost(
      basePath: basePath,
      title: title,
      version: version,
    );

    try {
      for (final plugin in orderedPlugins) {
        pluginHost.beginPluginSetup(plugin.manifest.id);
        try {
          plugin.setup(pluginHost);
        } finally {
          pluginHost.endPluginSetup();
        }
        if (plugin is ShutdownAwarePlugin) {
          final shutdownAwarePlugin = plugin as ShutdownAwarePlugin;
          pluginHost.onShutdown(() => shutdownAwarePlugin.shutdown());
        }
      }

      pluginHost.freeze();
      if (validate) {
        final validationResults = <PluginValidationResult>[];
        for (final plugin in orderedPlugins) {
          if (plugin is ValidatingPlugin) {
            final validatingPlugin = plugin as ValidatingPlugin;
            validationResults.addAll(validatingPlugin.validate(pluginHost));
          }
        }
        pluginHost.assertValid(validationResults);
      }
    } catch (_) {
      await pluginHost.shutdown();
      rethrow;
    }

    return pluginHost;
  }

  /// Returns the complete OpenAPI document without starting the server (issue
  /// #91): the same document `/openapi.json` (or `/openapi.yaml`) serves for this
  /// configuration, plugin routes included. It opens no port and does not
  /// require `docs` to be enabled, so the contract can be published as a build
  /// artifact.
  ///
  /// Every plugin's `setup()` runs on a host that never listens, then the
  /// plugins are shut down. `validate()` does not run, so no database is needed.
  /// [servers] overrides the constructor's `servers`; when neither is set the
  /// document has no `servers` entry. [format] is [OpenApiFormat.json] (pretty,
  /// with a trailing newline) or [OpenApiFormat.yaml].
  ///
  /// ```dart
  /// File('openapi.json').writeAsStringSync(await api.exportOpenApi());
  /// File('openapi.yaml')
  ///     .writeAsStringSync(await api.exportOpenApi(format: OpenApiFormat.yaml));
  /// ```
  Future<String> exportOpenApi({
    OpenApiFormat format = OpenApiFormat.json,
    List<Map<String, String>>? servers,
  }) async {
    // A separate health service and runtime state: plugin setup registers
    // checks, and exporting must not change what the served /health evaluates.
    final pluginHost = await _setUpPlugins(
      servers: servers ?? this.servers,
      healthService: HealthService(
        version: version,
        releaseId: _healthService.releaseId,
      ),
      graphqlRuntimeState: GraphqlRuntimeState.disabled(),
      validate: false,
    );
    try {
      return exportedOpenApiSpec(pluginHost, format);
    } finally {
      await pluginHost.shutdown();
    }
  }

  Future<HttpServer> serve({
    InternetAddress? ip,
    required int port,
    Future<void> Function(Router root)? onBeforeServe,
  }) async {
    final management = _exposure.management;
    if (management != null && management.port != 0 && management.port == port) {
      // Checked before anything is built or bound. Port 0 (ephemeral) never collides.
      throw ArgumentError.value(
        management.port,
        'management.port',
        'must differ from the main port ($port). '
            'Use another port for the management listener.',
      );
    }
    _graphqlRuntimeState.markDisabled();

    final operationalPaths = operationalRoutePaths(
      basePath: basePath,
      metricsPath: _exposure.metricsPath,
      probes: _exposure.healthProbes,
    );
    final pluginHost = await _setUpPlugins(
      port: port,
      servers: servers,
      healthService: _healthService,
      graphqlRuntimeState: _graphqlRuntimeState,
    );

    if (management == null) {
      pluginHost.applyRoutes(_root);
    } else {
      // Routes that move to the management listener: every operational route, except the docs
      // routes when `management.docs` is false. Health is the exception: it stays on the main
      // listener too, with a status-only handler, so a stuck main listener is still detectable.
      pluginHost.applyRoutes(
        _root,
        filter: (route) =>
            !_movesToManagement(route, management.docs) ||
            healthRouteIds.contains(route.id),
        handlerOverrides: statusOnlyHealthHandlers(_healthService),
      );
    }

    if (onBeforeServe != null) {
      await onBeforeServe(_root);
    }

    final excludedLogRoutes = [
      operationalPaths.healthPath,
      if (operationalPaths.livePath != null) operationalPaths.livePath!,
      if (operationalPaths.readyPath != null) operationalPaths.readyPath!,
      operationalPaths.docsPath,
      operationalPaths.openApiJsonPath,
      operationalPaths.openApiYamlPath,
      if (operationalPaths.metricsPath != null) operationalPaths.metricsPath!,
    ];

    var pipeline = const Pipeline();
    // Tracing is the OUTERMOST middleware, with logging inside it (runbook D12 as
    // reversed). The logger then runs within the span's active scope and reads
    // `trace_id` and `span_id` from the ambient span on every line, including
    // `request completed`. An earlier design had this inside logging, which forced the
    // logger to own the trace id and the span to adopt it — expressible in Dart but not
    // in TypeScript without seeding a parent, where the seeded trace flags made the
    // sampler drop the span.
    //
    // Absent options install nothing at all, which is what makes tracing free when it
    // is off (gate G3).
    final tracingOptions = tracing;
    if (tracingOptions != null) {
      // Publish the chain as the global propagator, which is how satellite packages
      // inject it. `modular_api_rest_client` does not depend on core (D21), so it cannot
      // reach our W3C propagator — and per the OpenTelemetry API's own guidance it should
      // not: instrumentation libraries read the global, and the host or SDK sets it.
      //
      // That indirection also means whatever chain the application configured is honoured
      // on outbound calls, including a Cloud Trace propagator it appended, without any
      // package needing to know such a thing exists.
      final propagators = tracingOptions.policy.propagators;
      if (propagators.isNotEmpty) {
        OTelAPI.textMapPropagator = propagators.length == 1
            ? propagators.single
            : OTelAPI.compositePropagator(propagators);
      }

      pipeline = pipeline.addMiddleware(
        tracingMiddleware(
          tracer: tracingOptions.tracer,
          policy: tracingOptions.policy,
          excludedRoutes: [
            operationalPaths.healthPath,
            if (operationalPaths.livePath != null) operationalPaths.livePath!,
            if (operationalPaths.readyPath != null) operationalPaths.readyPath!,
            operationalPaths.docsPath,
            operationalPaths.openApiJsonPath,
            operationalPaths.openApiYamlPath,
            if (operationalPaths.metricsPath != null)
              operationalPaths.metricsPath!,
          ],
        ),
      );
    }



    // Logging middleware FIRST (outermost) to capture full lifecycle
    // including all subsequent middlewares.
    pipeline = pipeline.addMiddleware(
      loggingMiddleware(
        logLevel: logLevel,
        serviceName: title,
        traceFieldFormatter: tracing?.traceFieldFormatter,
        excludedRoutes: excludedLogRoutes,
      ),
    );
    pipeline = pipeline.addMiddleware(errorResponseMiddleware());

    // Route resolution (#47): every plugin and custom middleware can read the use
    // case that will run, so access control does not have to compare the raw path.
    pipeline = pipeline.addMiddleware(routeResolverMiddleware(_resolvedRoutes));

    for (final middleware in pluginHost.middlewaresForSlot('preRouting')) {
      pipeline = pipeline.addMiddleware(middleware.handler);
    }

    for (final m in _middlewares) {
      pipeline = pipeline.addMiddleware(m);
    }

    for (final middleware in pluginHost.middlewaresForSlot('preHandler')) {
      pipeline = pipeline.addMiddleware(middleware.handler);
    }

    for (final middleware in pluginHost.middlewaresForSlot('postHandler')) {
      pipeline = pipeline.addMiddleware(middleware.handler);
    }

    final handler = pipeline.addHandler(_root.call);
    final server = await shelf_io.serve(
      handler,
      ip ?? InternetAddress.anyIPv4,
      port,
    );
    // Tracing's shutdown callback runs alongside the plugin host's, not as a plugin.
    //
    // There is deliberately NO tracing plugin. Every responsibility ADR-0005 decision 4
    // gave one was reassigned by a later decision: A2 moved the sampler, processor and
    // exporter to the application; decision 4 itself made the span host-owned so no
    // middleware is registered; and D8 as revised turned provider shutdown into a callback
    // the application supplies. A plugin whose setup() does nothing and whose only act is
    // to forward one callback is indirection with no reader benefit.
    final tracingShutdown = tracing?.onShutdown;
    final group = _ServerGroup(() async {
      if (tracingShutdown != null) {
        try {
          await tracingShutdown();
        } catch (_) {
          // Losing telemetry is bad; failing to stop the server is worse.
        }
      }
      await pluginHost.shutdown();
    });
    group.add(server);
    final managedServer = _ManagedHttpServer(server, group);

    HttpServer? managementServer;
    if (management != null) {
      try {
        managementServer = await _startManagement(
          pluginHost,
          management,
          group,
          excludedLogRoutes,
        );
      } catch (_) {
        // The management port could not be bound: nothing is left listening, and the plugins shut
        // down exactly once, through the group.
        await group.close();
        rethrow;
      }
      _managementServer = managementServer;
    }

    /// Print info
    // The effective exposure, so a misconfiguration shows at deploy time (issue #90).
    // URLs are printed only for endpoints that are registered, and only where they are served.
    final mainBase = 'http://localhost:${managedServer.port}';
    final statusOnly = management == null ? '' : ' (status only)';
    stdout.writeln('Operational endpoints: ${_exposure.describe()}');
    stdout.writeln('Health on $mainBase${operationalPaths.healthPath}$statusOnly');
    if (operationalPaths.livePath != null && operationalPaths.readyPath != null) {
      stdout.writeln('Liveness → $mainBase${operationalPaths.livePath}$statusOnly');
      stdout.writeln('Readiness → $mainBase${operationalPaths.readyPath}$statusOnly');
    }
    if (management == null || managementServer == null) {
      _logDocsUrls(mainBase, operationalPaths);
      if (operationalPaths.metricsPath != null) {
        stdout.writeln('Metrics on $mainBase${operationalPaths.metricsPath}');
      }
    } else {
      final managementBase =
          'http://${management.host}:${managementServer.port}';
      stdout.writeln('Management listener → $managementBase');
      stdout.writeln('Health on $managementBase${operationalPaths.healthPath}');
      if (operationalPaths.livePath != null && operationalPaths.readyPath != null) {
        stdout.writeln('Liveness → $managementBase${operationalPaths.livePath}');
        stdout.writeln('Readiness → $managementBase${operationalPaths.readyPath}');
      }
      _logDocsUrls(management.docs ? managementBase : mainBase, operationalPaths);
      if (operationalPaths.metricsPath != null) {
        stdout.writeln('Metrics on $managementBase${operationalPaths.metricsPath}');
      }
    }

    /// Return server
    return managedServer;
  }

  /// Prints the docs URLs under the base of the listener that serves them.
  void _logDocsUrls(String base, OperationalRoutePaths paths) {
    if (!_exposure.docsRegistered) return;
    if (_exposure.docsUi) {
      stdout.writeln('Docs on $base${paths.docsPath}');
    }
    stdout.writeln('OpenAPI JSON on $base${paths.openApiJsonPath}');
    stdout.writeln('OpenAPI YAML on $base${paths.openApiYamlPath}');
  }

  /// Binds the management listener (issue #93) and ties its lifetime to the main one through
  /// [group]: closing either closes the other.
  ///
  /// It runs only the framework's own pipeline: logging, error handling and the operational routes.
  /// Middlewares registered with `use()`, plugin middlewares, tracing and the metrics middleware
  /// never run here, so management traffic is not counted and no application auth or CORS applies
  /// to it. Business routes are not mounted, so they answer 404.
  Future<HttpServer> _startManagement(
    RuntimePluginHost pluginHost,
    ManagementListener management,
    _ServerGroup group,
    List<String> excludedLogRoutes,
  ) async {
    final router = Router();
    pluginHost.applyRoutes(
      router,
      filter: (route) => _movesToManagement(route, management.docs),
    );
    final handler = const Pipeline()
        .addMiddleware(
          loggingMiddleware(
            logLevel: logLevel,
            serviceName: title,
            traceFieldFormatter: tracing?.traceFieldFormatter,
            excludedRoutes: excludedLogRoutes,
          ),
        )
        .addMiddleware(errorResponseMiddleware())
        .addHandler(router.call);
    final server = await shelf_io.serve(handler, management.host, management.port);
    group.add(server);
    return _ManagedHttpServer(server, group);
  }
}

/// True when the route is served by the management listener rather than the main one (issue #93).
bool _movesToManagement(RegisteredPluginRouteView route, bool docsMove) {
  if (route.visibility != 'operational') return false;
  return docsMove || !docsRouteIds.contains(route.id);
}

/// The listeners of one API. Closing any of them closes all (the main one first) and runs the
/// shutdown callbacks exactly once.
class _ServerGroup {
  final List<HttpServer> _servers = [];
  final Future<void> Function() _onShutdown;
  Future<void>? _shutdown;

  _ServerGroup(this._onShutdown);

  void add(HttpServer server) => _servers.add(server);

  Future<void> close({bool force = false}) async {
    for (final server in List.of(_servers)) {
      await server.close(force: force);
    }
    await (_shutdown ??= _onShutdown());
  }
}

class _ManagedHttpServer implements HttpServer {
  final HttpServer _delegate;
  final _ServerGroup _group;

  _ManagedHttpServer(this._delegate, this._group);

  @override
  int get port => _delegate.port;

  @override
  Future<HttpServer> close({bool force = false}) async {
    await _group.close(force: force);
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ModuleBuilder {
  final String basePath;
  final String moduleName;
  final Router _root;
  final Router _module = Router();
  final List<ResolvedRoute> _resolvedRoutes = [];
  final int? _defaultJsonBodyLimit;

  ModuleBuilder({
    required this.basePath,
    required this.moduleName,
    required Router root,
    int? jsonBodyLimit,
  })  : _root = root,
        _defaultJsonBodyLimit = jsonBodyLimit;

  /// Registers a use case as an HTTP endpoint on this module.
  ///
  /// [command] becomes the route segment and the OpenAPI operationId root.
  /// Convention: command, class name, and file name share the same root.
  /// Example: command `'hello-world'` → class `HelloWorld` → file `hello_world.dart`.
  ///
  /// [jsonBodyLimit] — maximum size, in bytes, of this use case's request body.
  /// Overrides the `jsonBodyLimit` of [ModularApi]; when neither is set there is
  /// no limit. `0` rejects any non-empty body. A body over the limit is answered
  /// with 413 `{"error":"Request body too large"}`. Throws [ArgumentError] when
  /// negative. Does not apply to `GET`, which has no body.
  ModuleBuilder usecase(
    String command,
    UseCaseFactory usecaseFactory, {
    String method = 'POST',
    String? summary,
    String? description,
    required Input inputExample,
    required Output outputExample,
    int? jsonBodyLimit,
  }) {
    final effectiveLimit = jsonBodyLimit ?? _defaultJsonBodyLimit;
    if (effectiveLimit != null && effectiveLimit < 0) {
      throw ArgumentError.value(
          effectiveLimit, 'jsonBodyLimit', 'must not be negative');
    }
    Handler h = useCaseHttpHandler(usecaseFactory,
        inputExample: inputExample, jsonBodyLimit: effectiveLimit);

    command = command.trim();
    if (command.startsWith('/')) {
      command = command.substring(1);
    }

    final String subPath = '/$command';
    final String methodU = method.toUpperCase();

    switch (methodU) {
      case 'GET':
        _module.get(subPath, h);
        break;
      case 'PUT':
        _module.put(subPath, h);
        break;
      case 'PATCH':
        _module.patch(subPath, h);
        break;
      case 'DELETE':
        _module.delete(subPath, h);
        break;
      default:
        _module.post(subPath, h);
    }

    // Register metadata for Swagger
    UseCaseDocMeta doc = UseCaseDocMeta(
      summary: summary ?? 'Use case $command in module $moduleName',
      description: description ?? 'Auto-generated documentation for $command',
      tags: [moduleName],
    );

    _resolvedRoutes.add(ResolvedRoute(
      module: moduleName,
      useCase: command,
      method: methodU,
      path: '${_normalizeBase(basePath)}/$moduleName/$command',
    ));

    apiRegistry.routes.add(
      UseCaseRegistration(
        module: moduleName,
        command: command,
        method: methodU,
        path: '${_normalizeBase(basePath)}/$moduleName/$command',
        factory: usecaseFactory,
        doc: doc,
        inputExample: inputExample,
        outputExample: outputExample,
      ),
    );

    return this;
  }

  void _mount() {
    _root.mount('${_normalizeBase(basePath)}/$moduleName', _module.call);
  }

  String _normalizeBase(String p) {
    if (p.isEmpty) return '';
    return p.startsWith('/') ? p : '/$p';
  }
}

class UseCaseDocMeta {
  /// (Optional) summary/description/tags to enrich Swagger
  final String? summary;
  final String? description;

  /// Tags for grouping in Swagger by module
  /// should be the same as the module name
  final List<String>? tags;

  const UseCaseDocMeta({this.summary, this.description, this.tags});
}

class UseCaseRegistration {
  final String module;
  final String command;
  final String method; // "POST" | "GET" | ...
  final String path; // e.g. "/api/v1/greetings/hello-world"
  final UseCaseFactory factory;
  final UseCaseDocMeta? doc;

  /// Example Input instance for schema extraction and Swagger UI.
  /// The framework extracts schema from this instance — enabling strict `fromJson`.
  final Input inputExample;

  /// Example Output instance for schema extraction and Swagger UI.
  final Output outputExample;

  UseCaseRegistration({
    required this.module,
    required this.command,
    required this.method,
    required this.path,
    required this.factory,
    this.doc,
    required this.inputExample,
    required this.outputExample,
  });
}

class _ApiRegistry {
  final List<UseCaseRegistration> routes = [];
}
