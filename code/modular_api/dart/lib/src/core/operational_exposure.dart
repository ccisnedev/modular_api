// Exposure of the operational endpoints: /docs, /openapi.json, /openapi.yaml, /metrics and the detail
// of /health (issue #90, ADR-0007). Mirror of operational_exposure in TypeScript and Python.

import 'package:modular_api/src/core/operational_guard.dart';

enum _Access { off, public, protected }

/// Exposure of `/docs`, `/openapi.json` and `/openapi.yaml`, which always share it.
///
/// [DocsExposure.off] does not register the routes at all, so every path variant answers 404.
/// Leaving `docs` unset on `ModularApi` means [DocsExposure.off] (since 0.9.0).
class DocsExposure {
  final _Access _access;
  final OperationalGuard? _authorize;

  /// Serve the Swagger UI at `/docs`. `false` serves only `/openapi.json` and `/openapi.yaml`.
  final bool ui;

  /// `/docs`, `/openapi.json` and `/openapi.yaml` are not registered.
  const DocsExposure.off()
      : _access = _Access.off,
        _authorize = null,
        ui = false;

  /// Public documentation: UI, JSON and YAML. With `ui: false`, JSON and YAML only.
  const DocsExposure.public({this.ui = true})
      : _access = _Access.public,
        _authorize = null;

  /// Documentation served only when [authorize] returns [GuardResult.allow]. The guard decides every
  /// other answer: 401 with a challenge, 403 or 404.
  const DocsExposure.protected({
    required OperationalGuard authorize,
    this.ui = true,
  })  : _access = _Access.protected,
        _authorize = authorize;
}

/// Exposure of the Prometheus endpoint and the HTTP metrics. Leaving `metrics` unset on `ModularApi`
/// keeps them off.
class MetricsExposure {
  final _Access _access;
  final OperationalGuard? _authorize;

  /// Path of the endpoint, relative to `basePath`.
  final String path;

  /// `/metrics` is not registered and HTTP metrics are not collected.
  const MetricsExposure.off()
      : _access = _Access.off,
        _authorize = null,
        path = '/metrics';

  /// Served to anyone who can reach the port.
  const MetricsExposure.public({this.path = '/metrics'})
      : _access = _Access.public,
        _authorize = null;

  /// Served only when [authorize] returns [GuardResult.allow].
  const MetricsExposure.protected({
    required OperationalGuard authorize,
    this.path = '/metrics',
  })  : _access = _Access.protected,
        _authorize = authorize;
}

/// What `/health` returns besides `status`.
enum HealthDetails {
  /// Only `{"status": ...}`. No version, release id, check names or check output.
  never,

  /// The full document: version, releaseId and every check with its output.
  always,
}

/// Health endpoint options. `/health` is always registered and public.
class HealthOptions {
  /// Default: [HealthDetails.never] (since 0.9.0).
  /// `null` for [HealthOptions.protected].
  final HealthDetails? details;

  /// Registers `/health/live` and `/health/ready` for orchestrator probes (issue #92). Liveness
  /// never runs the registered checks; readiness runs them like `/health`. Both are public and
  /// follow the details exposure. Default: `false`.
  final bool probes;

  final OperationalGuard? _authorize;

  const HealthOptions({this.details, this.probes = false}) : _authorize = null;

  /// The full document only when [authorize] returns [GuardResult.allow]. Anyone else, and a guard
  /// that fails, gets `{"status": ...}` with the normal 200/503: a probe never sees 401, 403 or 404.
  const HealthOptions.protected({
    required OperationalGuard authorize,
    this.probes = false,
  })  : details = null,
        _authorize = authorize;
}

/// A second listener for the operational endpoints (issue #93). `null` on `ModularApi` (the default)
/// keeps every endpoint on the main listener.
class ManagementListener {
  /// Required: `0` asks the OS for a free port. A non-zero port must differ from the main port.
  final int port;

  /// Default `127.0.0.1`: exposing the listener on other interfaces is an explicit decision.
  final String host;

  /// Moves `/docs`, `/openapi.json` and `/openapi.yaml` to the management listener too (default).
  /// `false` keeps them on the main listener.
  final bool docs;

  const ManagementListener({
    required this.port,
    this.host = '127.0.0.1',
    this.docs = true,
  });
}

/// How an endpoint is served.
class ResolvedAccess {
  /// `null` when the endpoint is public.
  final OperationalGuard? authorize;

  const ResolvedAccess.public() : authorize = null;
  const ResolvedAccess.protected(OperationalGuard this.authorize);

  bool get isProtected => authorize != null;

  String get name => isProtected ? 'protected' : 'public';
}

/// The exposure actually applied, after defaults.
class OperationalExposure {
  /// `false` when the documentation routes are not registered.
  final bool docsRegistered;

  /// Whether `/docs` (Swagger UI) is registered. Always `false` when [docsRegistered] is `false`.
  final bool docsUi;

  final ResolvedAccess docsAccess;

  /// [HealthDetails.never] or [HealthDetails.always]; ignored when [healthGuard] is set.
  final HealthDetails healthDetails;

  /// The guard of protected health details, or `null`.
  final OperationalGuard? healthGuard;

  /// Whether `/health/live` and `/health/ready` are registered.
  final bool healthProbes;

  /// Path of `/metrics` relative to `basePath`, or `null` when metrics are off.
  final String? metricsPath;

  final ResolvedAccess metricsAccess;

  /// Default `WWW-Authenticate` challenge for a guard that answers unauthenticated without one.
  final String? challenge;

  /// The management listener (issue #93), or `null` when every endpoint stays on the main one.
  final ManagementListener? management;

  const OperationalExposure({
    required this.docsRegistered,
    required this.docsUi,
    required this.docsAccess,
    required this.healthDetails,
    required this.healthGuard,
    required this.healthProbes,
    required this.metricsPath,
    required this.metricsAccess,
    required this.challenge,
    this.management,
  });

  bool get metricsEnabled => metricsPath != null;

  /// One line for the startup log, e.g. `docs=protected health.details=never metrics=off`.
  String describe() {
    final docs = !docsRegistered
        ? 'off'
        : '${docsAccess.name}${docsUi ? '' : '(spec only)'}';
    final health = healthGuard != null ? 'protected' : healthDetails.name;
    final metrics = metricsPath == null ? 'off' : metricsAccess.name;
    // Appended only when set, so the line of an API without a management listener does not change.
    final management = this.management;
    final listener = management == null
        ? ''
        : ' management=${management.host}:${management.port}';
    return 'docs=$docs health.details=$health metrics=$metrics$listener';
  }
}

const _defaultMetricsPath = '/metrics';

/// A challenge is put in a response header as is: it must be a non-empty single line.
bool isValidChallenge(String? value) =>
    value != null &&
    value.trim().isNotEmpty &&
    !value.contains(RegExp(r'[\r\n\x00]'));

/// Validates the options and applies the defaults (nothing operational is exposed unless asked for). Anything that is not supported throws, so a
/// misconfiguration never falls back to public exposure.
OperationalExposure resolveOperationalExposure({
  DocsExposure? docs,
  HealthOptions? health,
  MetricsExposure? metrics,
  bool? metricsEnabled,
  String? metricsPath,
  String? operationalChallenge,
  ManagementListener? management,
}) {
  if (management != null) {
    if (management.port < 0 || management.port > 65535) {
      throw ArgumentError.value(
        management.port,
        'management.port',
        'must be an integer from 0 to 65535',
      );
    }
    if (management.host.trim().isEmpty) {
      throw ArgumentError.value(
          management.host, 'management.host', 'must not be empty');
    }
  }

  final bool registered;
  final bool ui;
  final ResolvedAccess docsAccess;
  if (docs == null || docs._access == _Access.off) {
    registered = false;
    ui = false;
    docsAccess = const ResolvedAccess.public();
  } else {
    registered = true;
    ui = docs.ui;
    docsAccess = docs._access == _Access.protected
        ? ResolvedAccess.protected(docs._authorize!)
        : const ResolvedAccess.public();
  }

  final HealthDetails details;
  final requested = health?.details;
  final healthGuard = health?._authorize;
  if (healthGuard != null) {
    details = HealthDetails.never;
  } else if (requested == null) {
    details = HealthDetails.never;
  } else {
    details = requested;
  }

  final (path, metricsAccess) = _resolveMetrics(
    metrics: metrics,
    metricsEnabled: metricsEnabled,
    metricsPath: metricsPath,
  );

  if (operationalChallenge != null && !isValidChallenge(operationalChallenge)) {
    throw ArgumentError.value(
      operationalChallenge,
      'operationalChallenge',
      'must be a non-empty WWW-Authenticate challenge on a single line, '
          "e.g. 'Bearer realm=\"ops\"'",
    );
  }

  return OperationalExposure(
    docsRegistered: registered,
    docsUi: ui,
    docsAccess: docsAccess,
    healthDetails: details,
    healthGuard: healthGuard,
    healthProbes: health?.probes ?? false,
    metricsPath: path,
    metricsAccess: metricsAccess,
    challenge: operationalChallenge,
    management: management,
  );
}

(String?, ResolvedAccess) _resolveMetrics({
  MetricsExposure? metrics,
  bool? metricsEnabled,
  String? metricsPath,
}) {
  if (metricsPath != null && metricsPath.trim().isEmpty) {
    throw ArgumentError.value(metricsPath, 'metricsPath', 'must not be empty');
  }

  if (metrics == null) {
    // Deprecated aliases (issue #90): `metricsEnabled: true` is `MetricsExposure.public()`.
    return metricsEnabled == true
        ? (metricsPath ?? _defaultMetricsPath, const ResolvedAccess.public())
        : (null, const ResolvedAccess.public());
  }

  if (metricsEnabled != null || metricsPath != null) {
    throw ArgumentError(
      '`metrics` cannot be combined with the deprecated `metricsEnabled` or `metricsPath`. '
      'Use `metrics` only.',
    );
  }
  if (metrics._access == _Access.off) {
    return (null, const ResolvedAccess.public());
  }
  if (metrics.path.trim().isEmpty) {
    throw ArgumentError.value(metrics.path, 'metrics.path', 'must not be empty');
  }
  return (
    metrics.path,
    metrics._access == _Access.protected
        ? ResolvedAccess.protected(metrics._authorize!)
        : const ResolvedAccess.public(),
  );
}
