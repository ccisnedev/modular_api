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
    - ``None`` (unset): ``"never"`` (default since 0.9.0).
    """

    details: HealthDetails | None = None
    #: Registers ``/health/live`` and ``/health/ready`` for orchestrator probes (issue #92). Liveness never
    #: runs the registered checks; readiness runs them like ``/health``. Both are public and follow
    #: ``details``. Default: ``False``.
    probes: bool = False


@dataclass(frozen=True)
class MetricsExposure:
    """Exposure of the Prometheus endpoint. ``path`` is relative to ``base_path``."""

    access: Literal["public", "protected"] = "public"
    path: str = DEFAULT_METRICS_PATH
    authorize: OperationalGuard | None = None


@dataclass(frozen=True)
class ManagementListener:
    """A second listener for the operational endpoints (issue #93).

    ``port`` is required: ``0`` asks the OS for a free port. ``host`` defaults to ``127.0.0.1``: exposing the
    listener on other interfaces is an explicit decision. ``docs`` (default ``True``) moves ``/docs``,
    ``/openapi.json`` and ``/openapi.yaml`` to it as well. A separate port is not a security control by itself.
    """

    port: int
    host: str = "127.0.0.1"
    docs: bool = True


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
    #: Whether ``/health/live`` and ``/health/ready`` are registered.
    health_probes: bool
    #: ``None`` when ``/metrics`` is not registered.
    metrics: ResolvedMetrics | None
    #: Default ``WWW-Authenticate`` challenge for a guard that answers ``unauthenticated`` without one.
    challenge: str | None
    #: ``None`` when every endpoint stays on the main listener (issue #93).
    management: ManagementListener | None = None


def resolve_operational_exposure(
    docs: object,
    health: object,
    metrics: object = None,
    metrics_enabled: object = None,
    metrics_path: object = None,
    operational_challenge: object = None,
    management: object = None,
) -> OperationalExposure:
    """Validates the options and applies the defaults: nothing operational is exposed unless asked for
    (``docs=False``, ``details="never"``, metrics off).

    Anything that is not a supported value raises ``ValueError``, so a typo or an option from a later
    release never falls back to public exposure. This is a runtime check: type hints are not enough.
    """
    resolved_docs: ResolvedDocs | None
    if docs is None or docs is False:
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
            "Use HealthOptions(details='never' | 'always' | ProtectedAccess(authorize=guard), probes=True | False)."
        )
    details: object = None if health is None else health.details
    health_details: HealthDetails
    if details is None:
        health_details = "never"
    elif details == "never" or details == "always":
        health_details = details
    elif type(details) is ProtectedAccess and callable(details.authorize):
        health_details = details
    else:
        raise ValueError(
            f"[modular_api] Invalid `health.details` option: {_describe(details)}. "
            "Use 'never', 'always' or ProtectedAccess(authorize=guard)."
        )

    probes: object = False if health is None else health.probes
    if type(probes) is not bool:
        raise ValueError(f"[modular_api] Invalid `health.probes` option: {_describe(probes)}. Use True or False.")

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
        health_probes=probes,
        metrics=resolved_metrics,
        challenge=challenge,
        management=_resolve_management(management),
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
    # Appended only when set, so the line of an API without a management listener does not change.
    management = (
        ""
        if exposure.management is None
        else f" management={exposure.management.host}:{exposure.management.port}"
    )
    return f"docs={docs} health.details={health} metrics={metrics}{management}"


def is_valid_challenge(value: object) -> TypeGuard[str]:
    """A challenge is put in a response header as is: it must be a non-empty single line."""
    return (
        isinstance(value, str)
        and value.strip() != ""
        and not any(char in value for char in ("\r", "\n", "\0"))
    )


def _resolve_management(value: object) -> ManagementListener | None:
    if value is None:
        return None
    if type(value) is not ManagementListener:
        raise ValueError(
            f"[modular_api] Invalid `management` option: {_describe(value)}. "
            "Use None or ManagementListener(port=int, host=str, docs=bool)."
        )
    port: object = value.port
    host: object = value.host
    docs: object = value.docs
    if type(port) is not int or port < 0 or port > 65535:
        raise ValueError(
            f"[modular_api] Invalid `management.port` option: {_describe(port)}. Use an integer from 0 to 65535."
        )
    if not isinstance(host, str) or host.strip() == "":  # pyright: ignore[reportUnnecessaryIsInstance]
        raise ValueError(f"[modular_api] Invalid `management.host` option: {_describe(host)}. Use a non-empty host.")
    if type(docs) is not bool:
        raise ValueError(f"[modular_api] Invalid `management.docs` option: {_describe(docs)}. Use True or False.")
    return value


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
