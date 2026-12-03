"""Exposure of the operational endpoints: ``/docs``, ``/openapi.json``, ``/openapi.yaml``, ``/metrics`` and the
detail of ``/health`` (issue #90, ADR-0007). Mirror of ``operational_exposure`` in TypeScript and Dart.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal, TypeGuard

from modular_api.core.operational_guard import OperationalGuard

DEFAULT_METRICS_PATH = "/metrics"


@dataclass(frozen=True)
class ProtectedAccess:
    """Served only when ``authorize`` returns ``GuardResult.allow()``.

    The guard decides every other answer: 401 with a challenge, 403 or 404 (see ``GuardResult``).
    """

    authorize: OperationalGuard


HealthDetails = Literal["never", "always"] | ProtectedAccess


@dataclass(frozen=True)
class DocsExposure:
    """Exposure of the API documentation: ``/docs``, ``/openapi.json`` and ``/openapi.yaml``, which share it.

    ``access="protected"`` requires ``authorize``; ``access="public"`` must not have one.
    ``ui=False`` serves only ``/openapi.json`` and ``/openapi.yaml``, without Swagger UI.
    Pass ``docs=False`` to ``ModularApi`` to register none of the three routes.
    """

    access: Literal["public", "protected"] = "public"
    ui: bool = True
    authorize: OperationalGuard | None = None


@dataclass(frozen=True)
class HealthOptions:
    """What ``/health`` returns besides ``status``.

    - ``"never"``: only ``{"status": ...}``. No version, release id, check names or check output.
    - ``"always"``: the full document (version, release id and every check with its output).
    - ``ProtectedAccess(authorize=guard)``: the full document when the guard allows the caller; the
      ``status``-only document otherwise, with the same 200/503, so probes keep working without credentials.
    - ``None`` (unset): ``"always"`` today, with a deprecation warning. From 0.9.0: ``"never"``.
    """

    details: HealthDetails | None = None


@dataclass(frozen=True)
class MetricsExposure:
    """Exposure of the Prometheus endpoint. ``path`` is relative to ``base_path``."""

    access: Literal["public", "protected"] = "public"
    path: str = DEFAULT_METRICS_PATH
    authorize: OperationalGuard | None = None


@dataclass(frozen=True)
class ResolvedDocs:
    ui: bool
    #: ``None`` when public.
    authorize: OperationalGuard | None


@dataclass(frozen=True)
class ResolvedMetrics:
    path: str
    #: ``None`` when public.
    authorize: OperationalGuard | None


@dataclass(frozen=True)
class OperationalExposure:
    """The exposure actually applied, after defaults."""

    #: ``None`` when the documentation routes are not registered.
    docs: ResolvedDocs | None
    health_details: HealthDetails
    #: ``None`` when ``/metrics`` is not registered.
    metrics: ResolvedMetrics | None
    #: Default ``WWW-Authenticate`` challenge for a guard that answers ``unauthenticated`` without one.
    challenge: str | None
    #: Warnings to emit at startup because an option was left unset.
    warnings: tuple[str, ...]


DOCS_DEFAULT_WARNING = (
    "[modular_api] `docs` is not set, so /docs, /openapi.json and /openapi.yaml are public. "
    "From 0.9.0 the default is `docs=False`. Set `docs` explicitly to keep the current behavior (issue #90)."
)

HEALTH_DETAILS_DEFAULT_WARNING = (
    "[modular_api] `health.details` is not set, so /health returns the version, the release id and every check "
    "with its output. From 0.9.0 the default is 'never'. Set `health.details` explicitly to keep the current "
    "behavior (issue #90)."
)


def resolve_operational_exposure(
    docs: object,
    health: object,
    metrics: object = None,
    metrics_enabled: object = None,
    metrics_path: object = None,
    operational_challenge: object = None,
) -> OperationalExposure:
    """Validates the options and applies today's defaults.

    Anything that is not a supported value raises ``ValueError``, so a typo or an option from a later
    release never falls back to public exposure. This is a runtime check: type hints are not enough.
    """
    warnings: list[str] = []

    resolved_docs: ResolvedDocs | None
    if docs is None:
        resolved_docs = ResolvedDocs(ui=True, authorize=None)
        warnings.append(DOCS_DEFAULT_WARNING)
    elif docs is False:
        resolved_docs = None
    elif type(docs) is DocsExposure and type(docs.ui) is bool:
        resolved_docs = ResolvedDocs(ui=docs.ui, authorize=_resolve_access("docs", docs.access, docs.authorize))
    else:
        raise ValueError(
            f"[modular_api] Invalid `docs` option: {_describe(docs)}. "
            "Use False, DocsExposure(access='public', ui=True|False) "
            "or DocsExposure(access='protected', authorize=guard, ui=True|False)."
        )

    if health is not None and type(health) is not HealthOptions:
        raise ValueError(
            f"[modular_api] Invalid `health` option: {_describe(health)}. "
            "Use HealthOptions(details='never' | 'always' | ProtectedAccess(authorize=guard))."
        )
    details: object = None if health is None else health.details
    health_details: HealthDetails
    if details is None:
        health_details = "always"
        warnings.append(HEALTH_DETAILS_DEFAULT_WARNING)
    elif details == "never" or details == "always":
        health_details = details
    elif type(details) is ProtectedAccess and callable(details.authorize):
        health_details = details
    else:
        raise ValueError(
            f"[modular_api] Invalid `health.details` option: {_describe(details)}. "
            "Use 'never', 'always' or ProtectedAccess(authorize=guard)."
        )

    resolved_metrics = _resolve_metrics(metrics, metrics_enabled, metrics_path)

    challenge: str | None = None
    if operational_challenge is not None:
        if not is_valid_challenge(operational_challenge):
            raise ValueError(
                f"[modular_api] Invalid `operational_challenge`: {_describe(operational_challenge)}. "
                "Use a non-empty single-line WWW-Authenticate challenge, e.g. 'Bearer realm=\"ops\"'."
            )
        challenge = operational_challenge

    return OperationalExposure(
        docs=resolved_docs,
        health_details=health_details,
        metrics=resolved_metrics,
        challenge=challenge,
        warnings=tuple(warnings),
    )


def describe_operational_exposure(exposure: OperationalExposure) -> str:
    """One line for the startup log, e.g. ``docs=protected health.details=never metrics=off``."""
    if exposure.docs is None:
        docs = "off"
    else:
        docs = "public" if exposure.docs.authorize is None else "protected"
        if not exposure.docs.ui:
            docs += "(spec only)"
    health = exposure.health_details if isinstance(exposure.health_details, str) else "protected"
    if exposure.metrics is None:
        metrics = "off"
    else:
        metrics = "public" if exposure.metrics.authorize is None else "protected"
    return f"docs={docs} health.details={health} metrics={metrics}"


def is_valid_challenge(value: object) -> TypeGuard[str]:
    """A challenge is put in a response header as is: it must be a non-empty single line."""
    return (
        isinstance(value, str)
        and value.strip() != ""
        and not any(char in value for char in ("\r", "\n", "\0"))
    )


def _resolve_metrics(metrics: object, metrics_enabled: object, metrics_path: object) -> ResolvedMetrics | None:
    if metrics_enabled is not None and type(metrics_enabled) is not bool:
        raise ValueError(
            f"[modular_api] Invalid `metrics_enabled` option: {_describe(metrics_enabled)}. Use a boolean."
        )
    if metrics_path is not None and (not isinstance(metrics_path, str) or metrics_path.strip() == ""):
        raise ValueError(f"[modular_api] Invalid `metrics_path` option: {_describe(metrics_path)}. Use a path.")

    if metrics is None:
        # Deprecated aliases (issue #90): `metrics_enabled=True` is `MetricsExposure(access="public")`.
        if metrics_enabled is True:
            return ResolvedMetrics(path=metrics_path or DEFAULT_METRICS_PATH, authorize=None)  # pyright: ignore[reportArgumentType]
        return None

    if metrics_enabled is not None or metrics_path is not None:
        raise ValueError(
            "[modular_api] `metrics` cannot be combined with the deprecated `metrics_enabled` or "
            "`metrics_path`. Use `metrics=MetricsExposure(access, path)` only."
        )
    if metrics is False:
        return None
    path: object = metrics.path if type(metrics) is MetricsExposure else None
    if type(metrics) is MetricsExposure and isinstance(path, str) and path.strip() != "":
        return ResolvedMetrics(path=path, authorize=_resolve_access("metrics", metrics.access, metrics.authorize))
    raise ValueError(
        f"[modular_api] Invalid `metrics` option: {_describe(metrics)}. Use False, "
        "MetricsExposure(access='public', path='/metrics') or "
        "MetricsExposure(access='protected', authorize=guard, path='/metrics')."
    )


def _resolve_access(option: str, access: object, authorize: object) -> OperationalGuard | None:
    """``None`` for public; the guard for protected. Anything else raises: it never falls back to public."""
    if access == "public" and authorize is None:
        return None
    if access == "protected":
        if not callable(authorize):
            # `protected` never falls back to public: without a guard the API does not start.
            raise ValueError(
                f"[modular_api] Invalid `{option}` option: access='protected' requires `authorize`, "
                "a callable that receives the OperationalRequest and returns a GuardResult."
            )
        return authorize  # pyright: ignore[reportReturnType]
    raise ValueError(
        f"[modular_api] Invalid `{option}` option: access={_describe(access)} with "
        f"authorize={_describe(authorize)}. Use access='public' without `authorize`, "
        "or access='protected' with `authorize`."
    )


def _describe(value: object) -> str:
    try:
        return repr(value)
    except Exception:  # noqa: BLE001 - a broken __repr__ must not hide the real error
        return type(value).__name__
