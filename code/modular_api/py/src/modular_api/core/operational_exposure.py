"""Exposure of the operational endpoints: ``/docs``, ``/openapi.json``, ``/openapi.yaml`` and the
detail of ``/health`` (issue #90, ADR-0007). Mirror of ``operational_exposure`` in TypeScript and Dart.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Literal

HealthDetails = Literal["never", "always"]


@dataclass(frozen=True)
class DocsExposure:
    """Public exposure of the API documentation.

    ``ui=False`` serves only ``/openapi.json`` and ``/openapi.yaml``, without Swagger UI.
    Pass ``docs=False`` to ``ModularApi`` to register none of the three routes.
    """

    access: Literal["public"] = "public"
    ui: bool = True


@dataclass(frozen=True)
class HealthOptions:
    """What ``/health`` returns besides ``status``.

    - ``"never"``: only ``{"status": ...}``. No version, release id, check names or check output.
    - ``"always"``: the full document (version, release id and every check with its output).
    - ``None`` (unset): ``"always"`` today, with a deprecation warning. From 0.9.0: ``"never"``.
    """

    details: HealthDetails | None = None


@dataclass(frozen=True)
class OperationalExposure:
    """The exposure actually applied, after defaults."""

    #: ``None`` when the documentation routes are not registered.
    docs: DocsExposure | None
    health_details: HealthDetails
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


def resolve_operational_exposure(docs: object, health: object) -> OperationalExposure:
    """Validates the options and applies today's defaults.

    Anything that is not a supported value raises ``ValueError``, so a typo or an option from a later
    release never falls back to public exposure. This is a runtime check: type hints are not enough.
    """
    warnings: list[str] = []

    resolved_docs: DocsExposure | None
    if docs is None:
        resolved_docs = DocsExposure()
        warnings.append(DOCS_DEFAULT_WARNING)
    elif docs is False:
        resolved_docs = None
    elif type(docs) is DocsExposure and docs.access == "public" and type(docs.ui) is bool:
        resolved_docs = docs
    else:
        raise ValueError(
            f"[modular_api] Invalid `docs` option: {_describe(docs)}. "
            "Use False or DocsExposure(access='public', ui=True|False)."
        )

    if health is not None and type(health) is not HealthOptions:
        raise ValueError(
            f"[modular_api] Invalid `health` option: {_describe(health)}. "
            "Use HealthOptions(details='never' | 'always')."
        )
    details: Any = None if health is None else health.details
    health_details: HealthDetails
    if details is None:
        health_details = "always"
        warnings.append(HEALTH_DETAILS_DEFAULT_WARNING)
    elif details == "never" or details == "always":
        health_details = details
    else:
        raise ValueError(
            f"[modular_api] Invalid `health.details` option: {_describe(details)}. Use 'never' or 'always'."
        )

    return OperationalExposure(docs=resolved_docs, health_details=health_details, warnings=tuple(warnings))


def describe_operational_exposure(exposure: OperationalExposure, metrics_enabled: bool) -> str:
    """One line for the startup log, e.g. ``docs=public health.details=never metrics=off``."""
    if exposure.docs is None:
        docs = "off"
    else:
        docs = "public" if exposure.docs.ui else "public(spec only)"
    return f"docs={docs} health.details={exposure.health_details} metrics={'public' if metrics_enabled else 'off'}"


def _describe(value: object) -> str:
    try:
        return repr(value)
    except Exception:  # noqa: BLE001 - a broken __repr__ must not hide the real error
        return type(value).__name__
