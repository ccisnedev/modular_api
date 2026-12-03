import 'dart:convert';

import 'package:modular_api/src/core/health/health_check.dart' show HealthStatus;
import 'package:modular_api/src/core/health/health_service.dart';
import 'package:modular_api/src/core/metrics/metric.dart';
import 'package:modular_api/src/core/metrics/metric_registry.dart';
import 'package:modular_api/src/core/metrics/metrics_middleware.dart';
import 'package:modular_api/src/core/operational_exposure.dart';
import 'package:modular_api/src/core/operational_guard.dart';
import 'package:modular_api/src/core/plugin.dart';
import 'package:modular_api/src/graphql/runtime/graphql_runtime_health.dart';
import 'package:modular_api/src/graphql/runtime/graphql_runtime_options.dart';
import 'package:modular_api/src/graphql/runtime/graphql_runtime_plugin.dart';
import 'package:modular_api/src/openapi/openapi.dart';
import 'package:modular_api/src/openapi/swagger_docs.dart';
import 'package:shelf/shelf.dart';

const _openApiSpecCapabilityId = 'modular_api.openapi.spec';
const _officialPluginHostRange = '>=0.1.0 <0.2.0';

class OperationalRoutePaths {
  final String healthPath;

  /// Present only when `health.probes` is on (issue #92).
  final String? livePath;
  final String? readyPath;
  final String docsPath;
  final String openApiJsonPath;
  final String openApiYamlPath;
  final String? metricsPath;

  const OperationalRoutePaths({
    required this.healthPath,
    this.livePath,
    this.readyPath,
    required this.docsPath,
    required this.openApiJsonPath,
    required this.openApiYamlPath,
    this.metricsPath,
  });
}

OperationalRoutePaths operationalRoutePaths({
  required String basePath,
  String? metricsPath,
  bool probes = false,
}) {
  return OperationalRoutePaths(
    healthPath: _joinPath(basePath, '/health'),
    livePath: probes ? _joinPath(basePath, '/health/live') : null,
    readyPath: probes ? _joinPath(basePath, '/health/ready') : null,
    docsPath: _joinPath(basePath, '/docs'),
    openApiJsonPath: _joinPath(basePath, '/openapi.json'),
    openApiYamlPath: _joinPath(basePath, '/openapi.yaml'),
    metricsPath: metricsPath == null ? null : _joinPath(basePath, metricsPath),
  );
}

/// Merges plugin-contributed routes into the generated OpenAPI spec (ADR-0003).
/// Only `custom` and `transport` routes that declare an `openapi` operation are
/// documented; `operational` routes do not belong to the business contract.
void mergePluginRoutesIntoSpec(
  Map<String, dynamic> spec,
  List<RegisteredPluginRouteView> routes,
) {
  final paths = (spec['paths'] ?? <String, dynamic>{}) as Map<String, dynamic>;
  spec['paths'] = paths;

  for (final route in routes) {
    if (route.visibility == 'operational' || route.openapi == null) {
      continue;
    }

    final pathItem =
        (paths[route.path] ?? <String, dynamic>{}) as Map<String, dynamic>;
    pathItem[route.method.toLowerCase()] = route.openapi;
    paths[route.path] = pathItem;
  }
}

Future<List<Plugin>> buildRuntimePlugins({
  required String basePath,
  required String title,
  required String version,
  /// Absent when exporting the spec without a server (issue #91).
  int? port,
  required HealthService healthService,
  required OperationalExposure exposure,
  required List<String> registeredPaths,
  List<Map<String, String>>? servers,
  MetricRegistry? metricRegistry,
  Counter? requestsTotal,
  Gauge? requestsInFlight,
  Histogram? requestDuration,
  String? metricsPath,
  List<String> excludedMetricsRoutes = const [],
  GraphqlOptions? graphql,
  required GraphqlRuntimeState graphqlRuntimeState,
}) async {
  final plugins = <Plugin>[
    _HealthRuntimePlugin(
      healthService: healthService,
      details: exposure.healthDetails,
      guard: exposure.healthGuard,
      probes: exposure.healthProbes,
    ),
  ];

  if (graphql != null) {
    plugins.add(
      await buildGraphqlRuntimePlugin(
        options: graphql,
        runtimeState: graphqlRuntimeState,
      ),
    );
  }

  if (metricRegistry != null &&
      requestsTotal != null &&
      requestsInFlight != null &&
      requestDuration != null &&
      metricsPath != null) {
    plugins.add(
      _MetricsRuntimePlugin(
        basePath: basePath,
        metricsPath: metricsPath,
        registry: metricRegistry,
        requestsTotal: requestsTotal,
        requestsInFlight: requestsInFlight,
        requestDuration: requestDuration,
        registeredPaths: registeredPaths,
        excludedRoutes: excludedMetricsRoutes,
        access: exposure.metricsAccess,
        challenge: exposure.challenge,
        healthProbes: exposure.healthProbes,
      ),
    );
  }

  final openApiSpec = jsonDecode(
    await OpenApi.jsonStringFromSchema(
      title: title,
      port: port,
      servers: servers,
      version: version,
    ),
  ) as Map<String, dynamic>;

  plugins.add(
    _OpenApiRuntimePlugin(
      basePath: basePath,
      spec: openApiSpec,
      serveRoutes: exposure.docsRegistered,
      access: exposure.docsAccess,
      challenge: exposure.challenge,
    ),
  );
  if (exposure.docsRegistered && exposure.docsUi) {
    plugins.add(
      _DocsRuntimePlugin(
        access: exposure.docsAccess,
        challenge: exposure.challenge,
      ),
    );
  }

  return plugins;
}

/// Route ids of the health plugin: the only operational routes that stay on the main listener
/// when a management listener exists (issue #93).
const healthRouteIds = {
  'health.endpoint',
  'health.live.endpoint',
  'health.ready.endpoint',
};

/// Route ids of the documentation routes, which follow `management.docs` (issue #93).
const docsRouteIds = {
  'docs.endpoint',
  'openapi.json.endpoint',
  'openapi.yaml.endpoint',
};

Response _healthResponse(int status, Map<String, dynamic> body) => Response(
      status,
      body: jsonEncode(body),
      headers: {'content-type': 'application/health+json; charset=utf-8'},
    );

/// The health handlers the main listener serves when a management listener exists (issue #93):
/// `{status}` with the usual 200/503, whatever `health.details` says, so a stuck main listener
/// stays detectable. Keyed by route id, to override the handlers the health plugin registered.
Map<String, PluginRouteHandler> statusOnlyHealthHandlers(
    HealthService healthService) {
  Future<Response> evaluated(PluginRequestContext _) async {
    final health = await healthService.evaluate();
    return _healthResponse(
        health.httpStatusCode, {'status': health.status.toJson()});
  }

  return {
    'health.endpoint': evaluated,
    'health.ready.endpoint': evaluated,
    'health.live.endpoint': (_) =>
        _healthResponse(200, {'status': HealthStatus.pass.toJson()}),
  };
}

class _HealthRuntimePlugin implements Plugin {
  final HealthService healthService;
  final HealthDetails details;

  /// The guard of protected details, or `null` when [details] is fixed.
  final OperationalGuard? guard;

  /// Registers `/health/live` and `/health/ready` too (issue #92).
  final bool probes;

  const _HealthRuntimePlugin({
    required this.healthService,
    required this.details,
    required this.guard,
    required this.probes,
  });

  Response _respond(int status, Map<String, dynamic> body) => Response(
        status,
        // `status` is the only required field of the format (draft-inadarei-api-health-check);
        // version, release id and check output stay private unless details are exposed (#90).
        body: jsonEncode(body),
        headers: {
          'content-type': 'application/health+json; charset=utf-8',
          // The answer depends on the caller's credentials, so no cache may reuse it for someone else.
          if (guard != null) 'cache-control': 'no-store',
        },
      );

  Future<Response> _evaluated(PluginRequestContext context) async {
    final showDetails = await _showDetails(context);
    final health = await healthService.evaluate();
    return _respond(
      health.httpStatusCode,
      showDetails ? health.toJson() : {'status': health.status.toJson()},
    );
  }

  /// Protected details never turn into 401/403/404: a probe without credentials still gets the
  /// status. A guard that fails also yields the status only, logged, instead of a 500 that would
  /// read as down.
  Future<bool> _showDetails(PluginRequestContext context) async {
    final authorize = guard;
    if (authorize == null) {
      return details == HealthDetails.always;
    }
    try {
      final decision =
          await evaluateGuard(authorize, _requestForGuard(context));
      return decision.kind == GuardResultKind.allow;
    } catch (error) {
      context.logger?.error(
        'Operational guard failed; serving /health without details',
        fields: {'error': error.toString()},
      );
      return false;
    }
  }

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'modular_api.health',
        displayName: 'Health Plugin',
        version: '0.1.0',
        hostApiVersion: _officialPluginHostRange,
      );

  @override
  void setup(PluginHost host) {
    host.registerRoute(
      PluginRoute(
        id: 'health.endpoint',
        method: 'GET',
        path: '/health',
        visibility: 'operational',
        handler: _evaluated,
      ),
    );

    if (!probes) return;

    // Liveness answers whether the process can serve a request. It never runs the registered
    // checks: a shared dependency that is down must not make the orchestrator restart every
    // replica (#92).
    host.registerRoute(
      PluginRoute(
        id: 'health.live.endpoint',
        method: 'GET',
        path: '/health/live',
        visibility: 'operational',
        handler: (context) async {
          final showDetails = await _showDetails(context);
          return _respond(
            200,
            showDetails
                ? {
                    'status': HealthStatus.pass.toJson(),
                    'version': healthService.version,
                    'releaseId': healthService.releaseId,
                  }
                : {'status': HealthStatus.pass.toJson()},
          );
        },
      ),
    );

    // Readiness answers whether the instance should receive traffic: the checks, like /health.
    host.registerRoute(
      PluginRoute(
        id: 'health.ready.endpoint',
        method: 'GET',
        path: '/health/ready',
        visibility: 'operational',
        handler: _evaluated,
      ),
    );
  }
}

class _MetricsRuntimePlugin implements Plugin {
  final String basePath;
  final String metricsPath;
  final MetricRegistry registry;
  final Counter requestsTotal;
  final Gauge requestsInFlight;
  final Histogram requestDuration;
  final List<String> registeredPaths;
  final List<String> excludedRoutes;
  final ResolvedAccess access;
  final String? challenge;
  final bool healthProbes;

  const _MetricsRuntimePlugin({
    required this.basePath,
    required this.metricsPath,
    required this.registry,
    required this.requestsTotal,
    required this.requestsInFlight,
    required this.requestDuration,
    required this.registeredPaths,
    required this.excludedRoutes,
    required this.access,
    required this.challenge,
    this.healthProbes = false,
  });

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'modular_api.metrics',
        displayName: 'Metrics Plugin',
        version: '0.1.0',
        hostApiVersion: _officialPluginHostRange,
      );

  @override
  void setup(PluginHost host) {
    final paths = operationalRoutePaths(
      basePath: basePath,
      metricsPath: metricsPath,
      probes: healthProbes,
    );
    final allExcludedRoutes = <String>{
      ...excludedRoutes.map((route) => _joinPath(basePath, route)),
      paths.healthPath,
      if (paths.livePath != null) paths.livePath!,
      if (paths.readyPath != null) paths.readyPath!,
      paths.docsPath,
      paths.openApiJsonPath,
      paths.openApiYamlPath,
      if (paths.metricsPath != null) paths.metricsPath!,
    };

    host.registerMiddleware(
      PluginMiddleware(
        id: 'metrics.middleware',
        slot: 'preRouting',
        handler: metricsMiddleware(
          requestsTotal: requestsTotal,
          requestsInFlight: requestsInFlight,
          requestDuration: requestDuration,
          excludedRoutes: allExcludedRoutes.toList(),
          // Plugin routes also get their real route label instead of
          // UNMATCHED (ADR-0003). User plugins run setup() before official
          // plugins, so their routes are visible here.
          registeredPaths: [
            ...registeredPaths,
            ...host.routes().map((route) => route.path),
          ],
        ),
      ),
    );

    host.registerRoute(
      PluginRoute(
        id: 'metrics.endpoint',
        method: 'GET',
        path: metricsPath,
        visibility: 'operational',
        handler: _guarded(
          access,
          challenge,
          () => Response.ok(
            registry.serialize(),
            headers: {
              'content-type': 'text/plain; version=0.0.4; charset=utf-8',
            },
          ),
        ),
      ),
    );
  }
}

class _OpenApiRuntimePlugin implements Plugin {
  final String basePath;
  final Map<String, dynamic> spec;

  /// `false` with `DocsExposure.off()`: the spec is still built for other plugins, but not served.
  final bool serveRoutes;
  final ResolvedAccess access;
  final String? challenge;

  const _OpenApiRuntimePlugin({
    required this.basePath,
    required this.spec,
    required this.serveRoutes,
    required this.access,
    required this.challenge,
  });

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'modular_api.openapi',
        displayName: 'OpenAPI Plugin',
        version: '0.1.0',
        hostApiVersion: _officialPluginHostRange,
      );

  @override
  void setup(PluginHost host) {
    // User plugins register routes during their setup() before official
    // plugins build, so their contributions are visible here (ADR-0003).
    mergePluginRoutesIntoSpec(spec, host.routes());
    final jsonSpec = const JsonEncoder.withIndent('  ').convert(spec);
    final yamlSpec = OpenApi.jsonToYaml(spec);

    final paths = operationalRoutePaths(basePath: basePath);
    host.exposeCapability(
      Capability<_OpenApiCapability>(
        id: _openApiSpecCapabilityId,
        version: '1.0.0',
        value: _OpenApiCapability(
          specUrl: paths.openApiJsonPath,
          jsonSpec: jsonSpec,
          yamlSpec: yamlSpec,
        ),
      ),
    );

    if (!serveRoutes) {
      return;
    }

    host.registerRoute(
      PluginRoute(
        id: 'openapi.json.endpoint',
        method: 'GET',
        path: '/openapi.json',
        visibility: 'operational',
        handler: _guarded(
          access,
          challenge,
          () => Response.ok(
            jsonSpec,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      ),
    );
    host.registerRoute(
      PluginRoute(
        id: 'openapi.yaml.endpoint',
        method: 'GET',
        path: '/openapi.yaml',
        visibility: 'operational',
        handler: _guarded(
          access,
          challenge,
          () => Response.ok(
            yamlSpec,
            headers: {'content-type': 'application/x-yaml; charset=utf-8'},
          ),
        ),
      ),
    );
  }
}

class _DocsRuntimePlugin implements Plugin {
  final ResolvedAccess access;
  final String? challenge;

  const _DocsRuntimePlugin({required this.access, required this.challenge});

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'modular_api.docs',
        displayName: 'Docs Plugin',
        version: '0.1.0',
        hostApiVersion: _officialPluginHostRange,
      );

  @override
  void setup(PluginHost host) {
    final capability = host.requireCapability(_openApiSpecCapabilityId);
    final openApiSpec = capability.value as _OpenApiCapability;
    final html = buildSwaggerDocsHtml(
      title: host.metadata().title,
      specUrl: openApiSpec.specUrl,
    );

    host.registerRoute(
      PluginRoute(
        id: 'docs.endpoint',
        method: 'GET',
        path: '/docs',
        visibility: 'operational',
        handler: _guarded(
          access,
          challenge,
          () => Response.ok(
            html,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      ),
    );
  }
}

/// Wraps an operational handler with its access. Public handlers run unchanged. A protected one runs
/// the guard first; a guard that throws or misbehaves propagates to the 500 handler, so the
/// endpoint's content is never served by mistake.
PluginRouteHandler _guarded(
  ResolvedAccess access,
  String? defaultChallenge,
  Response Function() handler,
) {
  final authorize = access.authorize;
  if (authorize == null) {
    return (context) => handler();
  }
  return (context) async {
    final decision = await evaluateGuard(authorize, _requestForGuard(context));
    // Every answer of a protected endpoint depends on the caller's credentials (RFC 9111 section 5.2.2.5).
    const noStore = 'no-store';
    switch (decision.kind) {
      case GuardResultKind.allow:
        return handler().change(headers: {'cache-control': noStore});
      case GuardResultKind.unauthenticated:
        // RFC 9110 section 15.5.2: a 401 MUST carry WWW-Authenticate. The framework never invents a scheme.
        final challenge = decision.challenge ?? defaultChallenge;
        if (!isValidChallenge(challenge)) {
          throw StateError(
            "[modular_api] An operational guard returned 'unauthenticated' without a valid challenge, "
            'and no `operationalChallenge` is configured. A 401 without WWW-Authenticate is not sent.',
          );
        }
        return _errorResponse(401, 'Unauthorized', {
          'www-authenticate': challenge!,
          'cache-control': noStore,
        });
      case GuardResultKind.forbidden:
        return _errorResponse(403, 'Forbidden', {'cache-control': noStore});
      case GuardResultKind.notFound:
        return fallThroughToNotFound;
    }
  };
}

Response _errorResponse(int status, String error, Map<String, String> headers) {
  return Response(
    status,
    body: jsonEncode({'error': error}),
    headers: {
      'content-type': 'application/json; charset=utf-8',
      ...headers,
    },
  );
}

OperationalRequest _requestForGuard(PluginRequestContext context) {
  final request = nativeRequestOf(context);
  if (request == null) {
    throw StateError(
      '[modular_api] The native request is not available to the operational guard.',
    );
  }
  return operationalRequestFrom(request);
}

/// Reads the spec the OpenAPI plugin exposed on [host], as JSON (pretty, with a
/// trailing newline) or as the YAML the server serves (issue #91).
String exportedOpenApiSpec(PluginHost host, OpenApiFormat format) {
  final capability = host.resolveCapability(_openApiSpecCapabilityId);
  if (capability == null) {
    throw StateError('[modular_api] The OpenAPI plugin did not expose the spec.');
  }
  final spec = capability.value as _OpenApiCapability;
  return switch (format) {
    OpenApiFormat.json => '${spec.jsonSpec}\n',
    OpenApiFormat.yaml => spec.yamlSpec,
  };
}

class _OpenApiCapability {
  final String specUrl;
  final String jsonSpec;
  final String yamlSpec;

  const _OpenApiCapability({
    required this.specUrl,
    required this.jsonSpec,
    required this.yamlSpec,
  });
}

String _normalizeBasePath(String basePath) {
  if (basePath.isEmpty || basePath == '/') {
    return '/';
  }

  return '/${basePath.trim().replaceAll(RegExp(r'^/+|/+$'), '')}';
}

String _normalizeRelativePath(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError.value(path, 'path', 'Plugin route path cannot be empty');
  }

  return '/${trimmed.replaceAll(RegExp(r'^/+|/+$'), '')}';
}

String _joinPath(String basePath, String relativePath) {
  final normalizedBasePath = _normalizeBasePath(basePath);
  final normalizedRelativePath = _normalizeRelativePath(relativePath);

  if (normalizedBasePath == '/') {
    return normalizedRelativePath;
  }

  return '$normalizedBasePath$normalizedRelativePath'.replaceAll(RegExp(r'/+'), '/');
}