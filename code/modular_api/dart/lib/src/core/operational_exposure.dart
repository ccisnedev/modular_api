// Exposure of the operational endpoints: /docs, /openapi.json, /openapi.yaml, /metrics and the detail
// of /health (issue #90, ADR-0007). Mirror of operational_exposure in TypeScript and Python.

import 'package:modular_api/src/core/operational_guard.dart';

enum _Access { off, public, protected }

/// Exposure of `/docs`, `/openapi.json` and `/openapi.yaml`, which always share it.
///
/// [DocsExposure.off] does not register the routes at all, so every path variant answers 404.
/// Leaving `docs` unset on `ModularApi` keeps today's behavior (public with UI) and logs a
/// deprecation warning; from 0.9.0 the default is [DocsExposure.off].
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
  /// Default today: [HealthDetails.always] with a deprecation warning. From 0.9.0: [HealthDetails.never].
  /// `null` for [HealthOptions.protected].
  final HealthDetails? details;

  final OperationalGuard? _authorize;

  const HealthOptions({this.details}) : _authorize = null;

  /// The full document only when [authorize] returns [GuardResult.allow]. Anyone else, and a guard
  /// that fails, gets `{"status": ...}` with the normal 200/503: a probe never sees 401, 403 or 404.
  const HealthOptions.protected({required OperationalGuard authorize})
      : details = null,
        _authorize = authorize;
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

  /// Path of `/metrics` relative to `basePath`, or `null` when metrics are off.
  final String? metricsPath;

  final ResolvedAccess metricsAccess;

  /// Default `WWW-Authenticate` challenge for a guard that answers unauthenticated without one.
  final String? challenge;

  /// Warnings to log at startup because an option was left unset.
  final List<String> warnings;

  const OperationalExposure({
    required this.docsRegistered,
    required this.docsUi,
    required this.docsAccess,
    required this.healthDetails,
    required this.healthGuard,
    required this.metricsPath,
    required this.metricsAccess,
    required this.challenge,
    required this.warnings,
  });

  bool get metricsEnabled => metricsPath != null;

  /// One line for the startup log, e.g. `docs=protected health.details=never metrics=off`.
  String describe() {
    final docs = !docsRegistered
        ? 'off'
        : '${docsAccess.name}${docsUi ? '' : '(spec only)'}';
    final health = healthGuard != null ? 'protected' : healthDetails.name;
    final metrics = metricsPath == null ? 'off' : metricsAccess.name;
    return 'docs=$docs health.details=$health metrics=$metrics';
  }
}

const docsDefaultWarning =
    '[modular_api] `docs` is not set, so /docs, /openapi.json and /openapi.yaml are public. '
    'From 0.9.0 the default is `docs: DocsExposure.off()`. Set `docs` explicitly to keep the current behavior (issue #90).';

const healthDetailsDefaultWarning =
    '[modular_api] `health.details` is not set, so /health returns the version, the release id and every check '
    "with its output. From 0.9.0 the default is 'never'. Set `health.details` explicitly to keep the current "
    'behavior (issue #90).';

const _defaultMetricsPath = '/metrics';

/// A challenge is put in a response header as is: it must be a non-empty single line.
bool isValidChallenge(String? value) =>
    value != null &&
    value.trim().isNotEmpty &&
    !value.contains(RegExp(r'[\r\n\x00]'));

/// Validates the options and applies today's defaults. Anything that is not supported throws, so a
/// misconfiguration never falls back to public exposure.
OperationalExposure resolveOperationalExposure({
  DocsExposure? docs,
  HealthOptions? health,
  MetricsExposure? metrics,
  bool? metricsEnabled,
  String? metricsPath,
  String? operationalChallenge,
}) {
  final warnings = <String>[];

  final bool registered;
  final bool ui;
  final ResolvedAccess docsAccess;
  if (docs == null) {
    registered = true;
    ui = true;
    docsAccess = const ResolvedAccess.public();
    warnings.add(docsDefaultWarning);
  } else if (docs._access == _Access.off) {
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
    details = HealthDetails.always;
    warnings.add(healthDetailsDefaultWarning);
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
    metricsPath: path,
    metricsAccess: metricsAccess,
    challenge: operationalChallenge,
    warnings: List.unmodifiable(warnings),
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
