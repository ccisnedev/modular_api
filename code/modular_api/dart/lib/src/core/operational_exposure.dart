// Exposure of the operational endpoints: /docs, /openapi.json, /openapi.yaml and the detail of
// /health (issue #90, ADR-0007). Mirror of operational_exposure in TypeScript and Python.

enum _DocsKind { off, public }

/// Exposure of `/docs`, `/openapi.json` and `/openapi.yaml`, which always share it.
///
/// [DocsExposure.off] does not register the routes at all, so every path variant answers 404.
/// Leaving `docs` unset on `ModularApi` keeps today's behavior (public with UI) and logs a
/// deprecation warning; from 0.9.0 the default is [DocsExposure.off].
class DocsExposure {
  final _DocsKind _kind;

  /// Serve the Swagger UI at `/docs`. `false` serves only `/openapi.json` and `/openapi.yaml`.
  final bool ui;

  /// `/docs`, `/openapi.json` and `/openapi.yaml` are not registered.
  const DocsExposure.off()
      : _kind = _DocsKind.off,
        ui = false;

  /// Public documentation: UI, JSON and YAML. With `ui: false`, JSON and YAML only.
  const DocsExposure.public({this.ui = true}) : _kind = _DocsKind.public;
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
  final HealthDetails? details;

  const HealthOptions({this.details});
}

/// The exposure actually applied, after defaults.
class OperationalExposure {
  /// `false` when the documentation routes are not registered.
  final bool docsRegistered;

  /// Whether `/docs` (Swagger UI) is registered. Always `false` when [docsRegistered] is `false`.
  final bool docsUi;

  final HealthDetails healthDetails;

  /// Warnings to log at startup because an option was left unset.
  final List<String> warnings;

  const OperationalExposure({
    required this.docsRegistered,
    required this.docsUi,
    required this.healthDetails,
    required this.warnings,
  });

  /// One line for the startup log, e.g. `docs=public health.details=never metrics=off`.
  String describe({required bool metricsEnabled}) {
    final docs =
        !docsRegistered ? 'off' : (docsUi ? 'public' : 'public(spec only)');
    return 'docs=$docs health.details=${healthDetails.name} '
        'metrics=${metricsEnabled ? 'public' : 'off'}';
  }
}

const docsDefaultWarning =
    '[modular_api] `docs` is not set, so /docs, /openapi.json and /openapi.yaml are public. '
    'From 0.9.0 the default is `docs: DocsExposure.off()`. Set `docs` explicitly to keep the current behavior (issue #90).';

const healthDetailsDefaultWarning =
    '[modular_api] `health.details` is not set, so /health returns the version, the release id and every check '
    "with its output. From 0.9.0 the default is 'never'. Set `health.details` explicitly to keep the current "
    'behavior (issue #90).';

/// Applies today's defaults to the options. The types make every other value impossible,
/// so nothing here can be invalid.
OperationalExposure resolveOperationalExposure(
  DocsExposure? docs,
  HealthOptions? health,
) {
  final warnings = <String>[];

  final bool registered;
  final bool ui;
  if (docs == null) {
    registered = true;
    ui = true;
    warnings.add(docsDefaultWarning);
  } else if (docs._kind == _DocsKind.off) {
    registered = false;
    ui = false;
  } else {
    registered = true;
    ui = docs.ui;
  }

  final HealthDetails details;
  final requested = health?.details;
  if (requested == null) {
    details = HealthDetails.always;
    warnings.add(healthDetailsDefaultWarning);
  } else {
    details = requested;
  }

  return OperationalExposure(
    docsRegistered: registered,
    docsUi: ui,
    healthDetails: details,
    warnings: List.unmodifiable(warnings),
  );
}
