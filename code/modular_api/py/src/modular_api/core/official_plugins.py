from __future__ import annotations

import json
from dataclasses import dataclass
from collections.abc import Callable
from typing import Any

from starlette.exceptions import HTTPException
from starlette.responses import HTMLResponse, JSONResponse, Response

from modular_api.core.health.health_service import HealthService
from modular_api.core.metrics.metric import Counter, Gauge, Histogram
from modular_api.core.metrics.metric_registry import MetricRegistry
from modular_api.core.metrics.metrics_middleware import metrics_middleware
from modular_api.core.operational_exposure import (
    HealthDetails,
    OperationalExposure,
    is_valid_challenge,
)
from modular_api.core.operational_guard import (
    OperationalGuard,
    OperationalRequest,
    evaluate_guard,
    operational_request_from,
)
from modular_api.core.plugin import (
    Capability,
    Plugin,
    PluginHost,
    PluginManifest,
    PluginMiddleware,
    PluginRequestContext,
    PluginRoute,
    RegisteredPluginRouteView,
    native_request_of,
)
from modular_api.graphql.runtime import GraphqlOptions, GraphqlRuntimePlugin
from modular_api.openapi.openapi import build_openapi_spec, json_to_yaml
from modular_api.openapi.swagger_docs import build_swagger_docs_html

OPENAPI_SPEC_CAPABILITY_ID = "modular_api.openapi.spec"
_OFFICIAL_PLUGIN_HOST_RANGE = ">=0.1.0 <0.2.0"


@dataclass(frozen=True)
class OperationalRoutePaths:
    health_path: str
    docs_path: str
    openapi_json_path: str
    openapi_yaml_path: str
    metrics_path: str | None = None
    #: Present only when ``health.probes`` is on (issue #92).
    live_path: str | None = None
    ready_path: str | None = None


@dataclass(frozen=True)
class _OpenApiCapability:
    spec_url: str
    spec: dict[str, Any]
    yaml: str


def operational_route_paths(
    base_path: str, metrics_path: str | None = None, probes: bool = False
) -> OperationalRoutePaths:
    return OperationalRoutePaths(
        health_path=_join_path(base_path, "/health"),
        docs_path=_join_path(base_path, "/docs"),
        openapi_json_path=_join_path(base_path, "/openapi.json"),
        openapi_yaml_path=_join_path(base_path, "/openapi.yaml"),
        metrics_path=None if metrics_path is None else _join_path(base_path, metrics_path),
        live_path=_join_path(base_path, "/health/live") if probes else None,
        ready_path=_join_path(base_path, "/health/ready") if probes else None,
    )


def merge_plugin_routes_into_spec(
    spec: dict[str, Any],
    routes: list[RegisteredPluginRouteView],
) -> None:
    """Merge plugin-contributed routes into the generated OpenAPI spec (ADR-0003).

    Only ``custom`` and ``transport`` routes that declare an ``openapi`` operation
    are documented; ``operational`` routes do not belong to the business contract.
    """
    paths = spec.setdefault("paths", {})
    for route in routes:
        if route.visibility == "operational" or route.openapi is None:
            continue

        path_item = paths.setdefault(route.path, {})
        path_item[route.method.lower()] = route.openapi


def build_runtime_plugins(
    *,
    base_path: str,
    title: str,
    version: str,
    port: int | None = None,
    health_service: HealthService,
    exposure: OperationalExposure,
    graphql: GraphqlOptions | None,
    registered_paths: list[str],
    servers: list[dict[str, str]] | None = None,
    metric_registry: MetricRegistry | None = None,
    requests_total: Counter | None = None,
    requests_in_flight: Gauge | None = None,
    request_duration: Histogram | None = None,
    metrics_path: str | None = None,
    metrics_authorize: OperationalGuard | None = None,
) -> list[Plugin]:
    plugins: list[Plugin] = [
        _HealthRuntimePlugin(health_service, exposure.health_details, exposure.health_probes),
        GraphqlRuntimePlugin(options=graphql, health_service=health_service),
    ]

    if (
        metric_registry is not None
        and requests_total is not None
        and requests_in_flight is not None
        and request_duration is not None
        and metrics_path is not None
    ):
        plugins.append(
            _MetricsRuntimePlugin(
                base_path=base_path,
                metrics_path=metrics_path,
                registry=metric_registry,
                requests_total=requests_total,
                requests_in_flight=requests_in_flight,
                request_duration=request_duration,
                registered_paths=registered_paths,
                authorize=metrics_authorize,
                challenge=exposure.challenge,
                health_probes=exposure.health_probes,
            )
        )

    spec = build_openapi_spec(
        title=title,
        port=port,
        version=version,
        servers=servers,
    )
    spec_yaml = json_to_yaml(spec)

    plugins.append(
        _OpenApiRuntimePlugin(
            base_path=base_path,
            spec=spec,
            spec_yaml=spec_yaml,
            serve_routes=exposure.docs is not None,
            authorize=None if exposure.docs is None else exposure.docs.authorize,
            challenge=exposure.challenge,
        )
    )
    if exposure.docs is not None and exposure.docs.ui:
        plugins.append(_DocsRuntimePlugin(exposure.docs.authorize, exposure.challenge))
    return plugins


class _HealthRuntimePlugin(Plugin):
    def __init__(self, health_service: HealthService, details: HealthDetails, probes: bool = False) -> None:
        self.manifest = PluginManifest(
            id="modular_api.health",
            display_name="Health Plugin",
            version="0.1.0",
            host_api_version=_OFFICIAL_PLUGIN_HOST_RANGE,
        )
        self._health_service = health_service
        self._details = details
        self._probes = probes

    def setup(self, host: PluginHost) -> None:
        async def _evaluated(context: PluginRequestContext) -> Response:
            show_details = await self._show_details(context)
            health = await self._health_service.evaluate()
            return self._respond(
                health.http_status_code,
                health.to_json() if show_details else {"status": health.status.to_json()},
            )

        host.register_route(
            PluginRoute(
                id="health.endpoint",
                method="GET",
                path="/health",
                visibility="operational",
                handler=_evaluated,
            )
        )

        if not self._probes:
            return

        # Liveness answers whether the process can serve a request. It never runs the registered checks:
        # a shared dependency that is down must not make the orchestrator restart every replica (#92).
        async def _live(context: PluginRequestContext) -> Response:
            show_details = await self._show_details(context)
            body: dict[str, Any] = {"status": "pass"}
            if show_details:
                body["version"] = self._health_service.version
                body["releaseId"] = self._health_service.release_id
            return self._respond(200, body)

        host.register_route(
            PluginRoute(
                id="health.live.endpoint",
                method="GET",
                path="/health/live",
                visibility="operational",
                handler=_live,
            )
        )
        # Readiness answers whether the instance should receive traffic: the checks, like /health.
        host.register_route(
            PluginRoute(
                id="health.ready.endpoint",
                method="GET",
                path="/health/ready",
                visibility="operational",
                handler=_evaluated,
            )
        )

    def _respond(self, status_code: int, body: dict[str, Any]) -> Response:
        # The answer depends on the caller's credentials, so no cache may reuse it for someone else.
        return _health_response(status_code, body, no_store=not isinstance(self._details, str))

    async def _show_details(self, context: PluginRequestContext) -> bool:
        """Protected details never turn into 401/403/404: a probe without credentials still gets the status.

        A guard that fails also yields the status only, logged, instead of a 500 that would read as down.
        """
        details = self._details
        if isinstance(details, str):
            return details == "always"
        try:
            decision = await evaluate_guard(details.authorize, _request_for_guard(context))
            return decision.result == "allow"
        except Exception as error:  # noqa: BLE001 - fail closed to the status-only document
            if context.logger is not None:
                context.logger.error(
                    "Operational guard failed; serving /health without details",
                    fields={"error": str(error)},
                )
            return False


def _health_response(status_code: int, body: dict[str, Any], *, no_store: bool) -> Response:
    # `status` is the only required field of the format (draft-inadarei-api-health-check);
    # version, release id and check output stay private unless details are exposed (#90).
    return JSONResponse(
        content=body,
        status_code=status_code,
        media_type="application/health+json",
        headers=_NO_STORE if no_store else None,
    )


#: Route ids of the health plugin: the only operational routes that stay on the main listener (#93).
HEALTH_ROUTE_IDS = frozenset({"health.endpoint", "health.live.endpoint", "health.ready.endpoint"})

#: Route ids of the documentation routes, which follow ``management.docs`` (#93).
DOCS_ROUTE_IDS = frozenset({"docs.endpoint", "openapi.json.endpoint", "openapi.yaml.endpoint"})


def moves_to_management(route: RegisteredPluginRouteView, docs_move: bool) -> bool:
    """True when the route is served by the management listener rather than the main one (issue #93)."""
    if route.visibility != "operational":
        return False
    return docs_move or route.id not in DOCS_ROUTE_IDS


def status_only_health_handlers(
    health_service: HealthService,
) -> dict[str, Callable[[PluginRequestContext], Any]]:
    """The health handlers the main listener serves when a management listener exists (issue #93).

    ``{"status": ...}`` with the usual 200/503, whatever ``health.details`` says, so a stuck main listener
    stays detectable. Keyed by route id, to override the handlers the health plugin registered.
    """

    async def _evaluated(_: PluginRequestContext) -> Response:
        health = await health_service.evaluate()
        return _health_response(health.http_status_code, {"status": health.status.to_json()}, no_store=False)

    async def _live(_: PluginRequestContext) -> Response:
        return _health_response(200, {"status": "pass"}, no_store=False)

    return {
        "health.endpoint": _evaluated,
        "health.ready.endpoint": _evaluated,
        "health.live.endpoint": _live,
    }


class _MetricsRuntimePlugin(Plugin):
    def __init__(
        self,
        *,
        base_path: str,
        metrics_path: str,
        registry: MetricRegistry,
        requests_total: Counter,
        requests_in_flight: Gauge,
        request_duration: Histogram,
        registered_paths: list[str],
        authorize: OperationalGuard | None,
        challenge: str | None,
        health_probes: bool = False,
    ) -> None:
        self.manifest = PluginManifest(
            id="modular_api.metrics",
            display_name="Metrics Plugin",
            version="0.1.0",
            host_api_version=_OFFICIAL_PLUGIN_HOST_RANGE,
        )
        self._base_path = base_path
        self._metrics_path = metrics_path
        self._registry = registry
        self._requests_total = requests_total
        self._requests_in_flight = requests_in_flight
        self._request_duration = request_duration
        self._registered_paths = registered_paths
        self._authorize = authorize
        self._challenge = challenge
        self._health_probes = health_probes

    def setup(self, host: PluginHost) -> None:
        paths = operational_route_paths(self._base_path, self._metrics_path, self._health_probes)
        excluded_routes = [
            paths.health_path,
            paths.docs_path,
            paths.openapi_json_path,
            paths.openapi_yaml_path,
        ]
        if paths.live_path is not None and paths.ready_path is not None:
            excluded_routes.extend([paths.live_path, paths.ready_path])
        if paths.metrics_path is not None:
            excluded_routes.append(paths.metrics_path)

        host.register_middleware(
            PluginMiddleware(
                id="metrics.middleware",
                slot="preRouting",
                handler=metrics_middleware(
                    requests_total=self._requests_total,
                    requests_in_flight=self._requests_in_flight,
                    request_duration=self._request_duration,
                    excluded_routes=excluded_routes,
                    # Plugin routes also get their real route label instead of UNMATCHED
                    # (ADR-0003). User plugins run setup() before official plugins, so
                    # their routes are visible here.
                    registered_paths=[
                        *self._registered_paths,
                        *(route.path for route in host.routes()),
                    ],
                ),
            )
        )

        def _serve(_: PluginRequestContext) -> Response:
            return Response(
                content=self._registry.serialize(),
                status_code=200,
                media_type="text/plain; version=0.0.4; charset=utf-8",
            )

        _handler = _guarded(self._authorize, self._challenge, _serve)

        host.register_route(
            PluginRoute(
                id="metrics.endpoint",
                method="GET",
                path=self._metrics_path,
                visibility="operational",
                handler=_handler,
            )
        )


class _OpenApiRuntimePlugin(Plugin):
    def __init__(
        self,
        *,
        base_path: str,
        spec: dict[str, Any],
        spec_yaml: str,
        serve_routes: bool,
        authorize: OperationalGuard | None,
        challenge: str | None,
    ) -> None:
        self.manifest = PluginManifest(
            id="modular_api.openapi",
            display_name="OpenAPI Plugin",
            version="0.1.0",
            host_api_version=_OFFICIAL_PLUGIN_HOST_RANGE,
        )
        self._base_path = base_path
        self._spec = spec
        self._spec_yaml = spec_yaml
        # False with `docs=False`: the spec is still built for other plugins, but not served.
        self._serve_routes = serve_routes
        self._authorize = authorize
        self._challenge = challenge

    def setup(self, host: PluginHost) -> None:
        # User plugins run setup() before official plugins, so their routes are
        # already registered on the host and can be merged into the spec (ADR-0003).
        merge_plugin_routes_into_spec(self._spec, host.routes())
        self._spec_yaml = json_to_yaml(self._spec)

        paths = operational_route_paths(self._base_path)
        host.expose_capability(
            Capability(
                id=OPENAPI_SPEC_CAPABILITY_ID,
                version="1.0.0",
                value=_OpenApiCapability(
                    spec_url=paths.openapi_json_path,
                    spec=self._spec,
                    yaml=self._spec_yaml,
                ),
            )
        )

        if not self._serve_routes:
            return

        def _serve_json(_: PluginRequestContext) -> Response:
            return Response(
                content=json.dumps(self._spec, indent=2),
                status_code=200,
                media_type="application/json; charset=utf-8",
            )

        def _serve_yaml(_: PluginRequestContext) -> Response:
            return Response(
                content=self._spec_yaml,
                status_code=200,
                media_type="application/x-yaml; charset=utf-8",
            )

        _json_handler = _guarded(self._authorize, self._challenge, _serve_json)
        _yaml_handler = _guarded(self._authorize, self._challenge, _serve_yaml)

        host.register_route(
            PluginRoute(
                id="openapi.json.endpoint",
                method="GET",
                path="/openapi.json",
                visibility="operational",
                handler=_json_handler,
            )
        )
        host.register_route(
            PluginRoute(
                id="openapi.yaml.endpoint",
                method="GET",
                path="/openapi.yaml",
                visibility="operational",
                handler=_yaml_handler,
            )
        )


class _DocsRuntimePlugin(Plugin):
    def __init__(self, authorize: OperationalGuard | None, challenge: str | None) -> None:
        self._authorize = authorize
        self._challenge = challenge
        self.manifest = PluginManifest(
            id="modular_api.docs",
            display_name="Docs Plugin",
            version="0.1.0",
            host_api_version=_OFFICIAL_PLUGIN_HOST_RANGE,
        )

    def setup(self, host: PluginHost) -> None:
        capability = host.require_capability(OPENAPI_SPEC_CAPABILITY_ID)
        openapi_spec = capability.value
        html = build_swagger_docs_html(
            title=host.metadata().title,
            spec_url=openapi_spec.spec_url,
        )

        def _serve(_: PluginRequestContext) -> Response:
            return HTMLResponse(html)

        _handler = _guarded(self._authorize, self._challenge, _serve)

        host.register_route(
            PluginRoute(
                id="docs.endpoint",
                method="GET",
                path="/docs",
                visibility="operational",
                handler=_handler,
            )
        )


_NO_STORE = {"Cache-Control": "no-store"}


def _guarded(
    authorize: OperationalGuard | None,
    default_challenge: str | None,
    handler: Callable[[PluginRequestContext], Response],
) -> Callable[[PluginRequestContext], Any]:
    """Wraps an operational handler with its access.

    A public handler is returned unchanged. A protected one runs the guard first; a guard that raises
    or misbehaves propagates to the 500 handler, so the endpoint's content is never served by mistake.
    """
    if authorize is None:
        return handler
    guard: OperationalGuard = authorize

    async def _protected(context: PluginRequestContext) -> Response:
        decision = await evaluate_guard(guard, _request_for_guard(context))
        # Every answer of a protected endpoint depends on the caller's credentials (RFC 9111 section 5.2.2.5).
        if decision.result == "allow":
            response = handler(context)
            response.headers["Cache-Control"] = "no-store"
            return response
        if decision.result == "unauthenticated":
            # RFC 9110 section 15.5.2: a 401 MUST carry WWW-Authenticate. The framework never invents a scheme.
            challenge = decision.challenge if decision.challenge is not None else default_challenge
            if challenge is None or not is_valid_challenge(challenge):
                raise RuntimeError(
                    "[modular_api] An operational guard returned 'unauthenticated' without a valid challenge, "
                    "and no `operational_challenge` is configured. A 401 without WWW-Authenticate is not sent."
                )
            return JSONResponse(
                {"error": "Unauthorized"},
                status_code=401,
                headers={"WWW-Authenticate": challenge, **_NO_STORE},
            )
        if decision.result == "forbidden":
            return JSONResponse({"error": "Forbidden"}, status_code=403, headers=_NO_STORE)
        # not_found: the framework's own 404, so a hidden endpoint answers exactly like a path that does not exist.
        raise HTTPException(status_code=404)

    return _protected


def _request_for_guard(context: PluginRequestContext) -> OperationalRequest:
    request = native_request_of(context)
    if request is None:
        raise RuntimeError("[modular_api] The native request is not available to the operational guard.")
    return operational_request_from(request)


def _normalize_base_path(base_path: str) -> str:
    if not base_path or base_path == "/":
        return "/"
    return "/" + base_path.strip().strip("/")


def _normalize_relative_path(path: str) -> str:
    trimmed = path.strip()
    if not trimmed:
        raise ValueError("Plugin route path cannot be empty")
    return "/" + trimmed.strip("/")


def _join_path(base_path: str, relative_path: str) -> str:
    normalized_base_path = _normalize_base_path(base_path)
    normalized_relative_path = _normalize_relative_path(relative_path)
    if normalized_base_path == "/":
        return normalized_relative_path
    return f"{normalized_base_path}{normalized_relative_path}".replace("//", "/")