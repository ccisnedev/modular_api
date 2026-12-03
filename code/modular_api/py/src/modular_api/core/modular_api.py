"""Main orchestrator — wires modules, middleware, health, metrics, and OpenAPI.

Mirror of ``ModularApi`` in Dart and TypeScript.

Usage::

    from modular_api import ModularApi

    api = ModularApi(base_path="/api", title="My API")
    api.module("users", lambda m: (
        m.usecase("create", CreateUser.from_json),
        m.usecase("list", ListUsers.from_json, method="GET"),
    ))
    api.add_health_check(DatabaseHealthCheck())

    # Build the ASGI app (for testing or custom entrypoint)
    app = api.build()

    # Or start directly with Uvicorn
    api.serve(port=8080)
"""

from __future__ import annotations

import asyncio
import inspect
import json
from contextlib import asynccontextmanager
from typing import Any, Callable, Literal

from starlette.applications import Starlette
from starlette.routing import Mount, Route, Router

from modular_api.core.health.health_check import HealthCheck
from modular_api.core.error_response_middleware import error_response_middleware
from modular_api.core.health.health_service import HealthService
from modular_api.core.logger.logger import LogLevel
from modular_api.core.logger.logging_middleware import logging_middleware
from opentelemetry.propagate import set_global_textmap
from opentelemetry.propagators.composite import CompositePropagator

from modular_api.core.tracing.tracing_middleware import tracing_middleware
from modular_api.core.tracing.tracing_options import TracingOptions
from modular_api.core.metrics.metric import Counter, Gauge, Histogram
from modular_api.core.metrics.metric_registry import MetricRegistry, MetricsRegistrar
from modular_api.core._body_limit import parse_body_limit
from modular_api.core.module_builder import ModuleBuilder
from modular_api.core.operational_exposure import (
    DocsExposure,
    HealthOptions,
    ManagementListener,
    MetricsExposure,
    OperationalExposure,
    describe_operational_exposure,
    resolve_operational_exposure,
)
from modular_api.core.official_plugins import (
    HEALTH_ROUTE_IDS,
    OPENAPI_SPEC_CAPABILITY_ID,
    OperationalRoutePaths,
    build_runtime_plugins,
    moves_to_management,
    operational_route_paths,
    status_only_health_handlers,
)
from modular_api.core.plugin import (
    Plugin,
    PluginHostError,
    PluginValidationResult,
    RuntimePluginHost,
    order_plugins,
)
from modular_api.core.registry import api_registry
from modular_api.core.resolved_route import ResolvedRoute, route_resolver_middleware
from modular_api.graphql.runtime import GraphqlOptions


#: What ``serve()`` passes to ``uvicorn.run`` besides the app, host and port. ``proxy_headers=False``
#: keeps ``OperationalRequest.remote_address`` the direct peer: uvicorn would otherwise replace it with
#: the first ``X-Forwarded-For`` entry sent by a trusted client (loopback by default).
SERVE_UVICORN_OPTIONS: dict[str, Any] = {"proxy_headers": False}


class ModularApi:
    """Assembles modules, middleware, health, metrics, and docs into a Starlette app.

    Provides a fluent builder API — every configuration method returns ``self``
    so calls can be chained.
    """

    def __init__(
        self,
        *,
        base_path: str = "/api",
        title: str = "Modular API",
        version: str = "0.0.0",
        release_id: str | None = None,
        servers: list[dict[str, str]] | None = None,
        metrics_enabled: bool | None = None,
        metrics_path: str | None = None,
        log_level: LogLevel = LogLevel.info,
        graphql: GraphqlOptions | None = None,
        tracing: TracingOptions | None = None,
        json_body_limit: int | str | None = None,
        docs: Literal[False] | DocsExposure | None = None,
        health: HealthOptions | None = None,
        metrics: Literal[False] | MetricsExposure | None = None,
        operational_challenge: str | None = None,
        management: ManagementListener | None = None,
    ) -> None:
        """Create the application.

        ``json_body_limit`` is the instance-wide maximum size of a JSON request body for use cases,
        as a number of bytes or a size string (``'100kb'``, ``'2mb'``, ``'1.5MB'``; base 1024).
        A body over the limit is rejected with 413. ``None`` (the default) means no limit. A use
        case can override it with ``ModuleBuilder.usecase(json_body_limit=...)``. An invalid or
        negative value raises ``ValueError``.

        ``docs`` and ``health`` decide what the operational endpoints expose (issue #90, ADR-0007).
        ``docs=False`` does not register ``/docs``, ``/openapi.json`` or ``/openapi.yaml``;
        ``DocsExposure(ui=False)`` serves the spec without Swagger UI. ``HealthOptions(details="never")``
        makes ``/health`` return only ``{"status": ...}`` with the same 200/503 codes. ``None`` (unset)
        means the defaults, since 0.9.0: ``docs=False`` and ``details="never"``. Any other value
        raises ``ValueError`` here, so an invalid exposure never falls back to public.

        Protected access (issue #90 phase B): ``DocsExposure(access="protected", authorize=guard)``,
        ``HealthOptions(details=ProtectedAccess(authorize=guard))`` and
        ``MetricsExposure(access="protected", authorize=guard)`` run the guard on every request. The guard
        receives an ``OperationalRequest`` and returns a ``GuardResult`` (sync or async). ``metrics`` is
        ``False`` (the default), or a ``MetricsExposure`` with an optional ``path``; the old
        ``metrics_enabled`` and ``metrics_path`` are deprecated aliases for public metrics and cannot be
        combined with ``metrics``. ``operational_challenge`` is the default ``WWW-Authenticate`` challenge
        for a guard that answers ``GuardResult.unauthenticated()`` without one.

        ``management=ManagementListener(port, host="127.0.0.1", docs=True)`` serves the operational endpoints from
        a second listener (issue #93). ``/metrics``, the detail of ``/health`` and, unless ``docs=False``, the docs
        move there; the main listener keeps a status-only ``/health`` (and the probes). ``serve()`` runs both
        listeners; an application that runs ``build()`` under its own server gets the management ASGI app from
        ``build_management()``. A separate port is not a security control by itself.

        ``OperationalRequest.remote_address`` is the address the ASGI server reports for the socket.
        ``serve()`` runs uvicorn with ``proxy_headers=False`` so it is the direct peer; an application
        that runs ``build()`` under its own server must disable proxy header handling too (for example
        ``uvicorn --no-proxy-headers``), or a client could spoof it with ``X-Forwarded-For``.
        """
        # Validated first: an invalid exposure must stop the API before anything else is built.
        self._exposure: OperationalExposure = resolve_operational_exposure(
            docs, health, metrics, metrics_enabled, metrics_path, operational_challenge, management
        )
        # Validated now, so a bad value fails at construction, not on the first request.
        if json_body_limit is not None:
            parse_body_limit(json_body_limit)
        self._json_body_limit = json_body_limit
        self._base_path = base_path
        self._title = title
        self._version = version
        self._release_id = release_id or f"{version}-debug"
        self._servers = servers
        self._metrics_enabled = self._exposure.metrics is not None
        self._metrics_path = self._exposure.metrics.path if self._exposure.metrics is not None else "/metrics"
        self._log_level = log_level
        self._graphql = graphql
        # Distributed tracing options, or None when tracing is off (ADR-0005).
        self._tracing = tracing

        self._health_service = HealthService(version=version, release_id=self._release_id)
        self._module_routers: list[tuple[str, Router]] = []
        self._resolved_routes: list[ResolvedRoute] = []
        self._custom_middlewares: list[type] = []
        self._plugins: list[Plugin] = []
        # Set by `build()` when `management` is configured; returned by `build_management()` (issue #93).
        self._management_app: Starlette | None = None

        # Metrics infrastructure (only when enabled)
        self._metric_registry: MetricRegistry | None = None
        self._metrics_registrar: MetricsRegistrar | None = None
        self._http_requests_total: Counter | None = None
        self._http_requests_in_flight: Gauge | None = None
        self._http_request_duration: Histogram | None = None
        if self._exposure.metrics is not None:
            self._metric_registry = MetricRegistry()
            self._metrics_registrar = MetricsRegistrar(self._metric_registry)
            self._http_requests_total = self._metric_registry.create_counter(
                name="http_requests_total",
                help="Total number of HTTP requests.",
            )
            self._http_requests_in_flight = self._metric_registry.create_gauge(
                name="http_requests_in_flight",
                help="Number of HTTP requests currently being processed.",
            )
            self._http_request_duration = self._metric_registry.create_histogram(
                name="http_request_duration_seconds",
                help="HTTP request duration in seconds.",
            )

    # ── Public properties ─────────────────────────────────────

    @property
    def title(self) -> str:
        return self._title

    @property
    def version(self) -> str:
        return self._version

    @property
    def metrics(self) -> MetricsRegistrar | None:
        """Return the MetricsRegistrar for custom metric creation, or None when disabled."""
        return self._metrics_registrar

    # ── Fluent configuration API ──────────────────────────────

    def module(self, name: str, build: Callable[[ModuleBuilder], Any]) -> ModularApi:
        """Register a group of use cases under a named module."""
        builder = ModuleBuilder(
            base_path=self._base_path, module_name=name, json_body_limit=self._json_body_limit
        )
        build(builder)
        mount_path = f"{self._normalize_base(self._base_path)}/{name}"
        self._module_routers.append((mount_path, builder.build_router()))
        self._resolved_routes.extend(builder.resolved_routes)
        return self

    def use(self, middleware_factory: Any) -> ModularApi:
        """Add a custom ASGI middleware class (or factory returning one)."""
        self._custom_middlewares.append(middleware_factory)
        return self

    def plugin(self, plugin: Plugin) -> ModularApi:
        """Register a plugin instance for this API."""
        self._plugins.append(plugin)
        return self

    def add_health_check(self, check: HealthCheck) -> ModularApi:
        """Register a HealthCheck to be evaluated on GET /health."""
        self._health_service.add_health_check(check)
        return self

    # ── Application assembly ──────────────────────────────────

    def build(self, *, port: int = 8000) -> Starlette:
        """Assemble and return the Starlette ASGI application.

        Auto-mounts /health, the metrics endpoint when enabled, and /docs, /openapi.json and
        /openapi.yaml only when ``docs`` is set (Swagger UI unless ``DocsExposure(ui=False)``).

        With ``management`` set (issue #93) the returned app is the main one: it keeps every business route
        and a status-only ``/health``. The same call prepares the management app from the same plugin setup
        and keeps it for ``build_management()``. Plugin shutdown belongs to the main app's lifespan.
        """
        operational_paths = operational_route_paths(
            self._base_path,
            self._metrics_path if self._metrics_enabled else None,
            self._exposure.health_probes,
        )
        plugin_host = self._set_up_plugins(
            port=port, servers=self._servers, health_service=self._health_service
        )

        management = self._exposure.management
        routes = self._collect_routes()
        if management is None:
            routes.extend(plugin_host.build_routes())
        else:
            # Every operational route moves, except the docs routes when `management.docs` is False.
            # Health is the exception: it stays here too, with a status-only handler, so a stuck main
            # listener is still detectable. The handlers the plugins registered are reused, not copied.
            routes.extend(
                plugin_host.build_routes(
                    filter=lambda route: (
                        not moves_to_management(route, management.docs) or route.id in HEALTH_ROUTE_IDS
                    ),
                    handler_overrides=status_only_health_handlers(self._health_service),
                )
            )

        @asynccontextmanager
        async def lifespan(_: Starlette):
            try:
                yield
            finally:
                # Tracing's shutdown callback runs alongside the plugin host's, not as a
                # plugin. There is deliberately no tracing plugin: every responsibility
                # ADR-0005 decision 4 gave one was reassigned by a later decision, and what
                # remained was a plugin whose setup() did nothing (see ADR-0005 A7).
                #
                # The framework owns the timing; the application owns the provider. A
                # callback that raises is swallowed — losing telemetry is bad, failing to
                # stop is worse.
                if self._tracing is not None and self._tracing.on_shutdown is not None:
                    try:
                        result = self._tracing.on_shutdown()
                        if inspect.isawaitable(result):
                            await result
                    except Exception:  # noqa: BLE001 - see comment above
                        pass
                await plugin_host.shutdown()

        app = Starlette(routes=routes, lifespan=lifespan)

        # Middleware pipeline (LIFO — last added is outermost)
        # 1. postHandler middlewares (innermost wrapper before the route app)
        for middleware in reversed(plugin_host.middlewares_for_slot("postHandler")):
            app.add_middleware(middleware.handler)

        # 2. preHandler middlewares
        for middleware in reversed(plugin_host.middlewares_for_slot("preHandler")):
            app.add_middleware(middleware.handler)

        # 3. Custom middlewares
        for mw in reversed(self._custom_middlewares):
            app.add_middleware(mw)

        # 4. preRouting middlewares (wrap custom + routes)
        for middleware in reversed(plugin_host.middlewares_for_slot("preRouting")):
            app.add_middleware(middleware.handler)

        # 4a. Route resolution (#47): every plugin and custom middleware can read the use case
        # that will run, so access control does not have to compare the raw path.
        app.add_middleware(route_resolver_middleware(self._resolved_routes))

        # 4b. Error normalization middleware (wraps plugin middleware + routes)
        app.add_middleware(error_response_middleware())

        # 5. Logging middleware (inside tracing — see step 6 below)
        excluded_log_routes = list(_tracing_excluded_routes(operational_paths))
        app.add_middleware(
            logging_middleware(
                log_level=self._log_level,
                service_name=self._title,
                excluded_routes=excluded_log_routes,
                trace_field_formatter=(
                    self._tracing.trace_field_formatter if self._tracing else None
                ),
            ),
        )

        # 6. Tracing — added LAST, so Starlette's LIFO ordering makes it the OUTERMOST
        # middleware with logging inside it (runbook D12 as reversed). The logger then
        # runs within the span's active scope and reads trace_id and span_id from the
        # ambient span on every line, including `request completed`, because contextvars
        # keep the span active there.
        #
        # An earlier design had tracing inside logging, which forced the logger to own the
        # trace id and the span to adopt it — expressible in Dart but not in TypeScript
        # without seeding a parent, where the seeded trace flags made the sampler drop the
        # span. Absent options add nothing, which is what makes tracing free when it is off
        # (gate G3).
        if self._tracing is not None:
            # Publish the chain as the global propagator, which is how satellite packages
            # inject it. macss-modular-api-rest-client does not depend on this package
            # (D21), so it cannot reach our propagator — and per the OpenTelemetry API's
            # guidance it should not: instrumentation libraries read the global, the host
            # sets it. That also means whatever chain the application configured is honoured
            # on outbound calls, including a Cloud Trace propagator it appended.
            propagators = list(self._tracing.policy.propagators)
            if propagators:
                set_global_textmap(
                    propagators[0]
                    if len(propagators) == 1
                    else CompositePropagator(propagators)
                )

            app.add_middleware(
                tracing_middleware(
                    tracer=self._tracing.tracer,
                    policy=self._tracing.policy,
                    excluded_routes=_tracing_excluded_routes(operational_paths),
                ),
            )

        self._management_app = (
            None
            if management is None
            else self._build_management_app(plugin_host, management, excluded_log_routes)
        )
        return app

    def build_management(self) -> Starlette:
        """Return the management ASGI app (issue #93), for applications that run ``build()`` under their own server.

        It comes from the same plugin setup as the main app, so ``build()`` must have run first: it prepares
        both and this returns the one the latest ``build()`` call prepared. It serves the operational routes
        that moved (``/metrics``, the detail of ``/health``, the docs unless ``ManagementListener(docs=False)``)
        and answers 404 for everything else. Application middlewares, plugin middlewares, tracing and the
        metrics middleware do not run on it, so management traffic is not counted. Run it on its own port
        with proxy header handling disabled (for example ``uvicorn --no-proxy-headers``). It has no lifespan:
        plugin shutdown runs with the main app's.

        Raises ``RuntimeError`` when ``management`` is not configured or ``build()`` has not run yet.
        """
        if self._exposure.management is None:
            raise RuntimeError(
                "[modular_api] build_management() requires the `management` option: "
                "create ModularApi(management=ManagementListener(port=...))."
            )
        if self._management_app is None:
            raise RuntimeError(
                "[modular_api] build_management() requires build() to run first: "
                "both apps come from the same plugin setup."
            )
        return self._management_app

    def serve(self, *, port: int = 8000, host: str = "0.0.0.0") -> None:
        """Start the server with Uvicorn (blocking call).

        Runs uvicorn with ``proxy_headers=False``, so ``OperationalRequest.remote_address`` is the direct
        TCP peer and cannot be spoofed with ``X-Forwarded-For``. Behind a reverse proxy it is the proxy's
        address. An application that runs ``build()`` under its own ASGI server must disable proxy header
        handling there too.

        With ``management`` set (issue #93) it runs two uvicorn servers in one event loop, both with
        ``proxy_headers=False``. A non-zero management port equal to ``port`` raises ``ValueError`` before
        anything is built or bound (port 0 never collides). If the management port cannot be bound, ``OSError``
        is raised, the main server is stopped and plugin shutdown runs once. Stopping either server (a signal,
        or one of them exiting) stops the other: the main one first, then the management one.
        """
        import uvicorn  # noqa: PLC0415 — lazy import, only needed at runtime

        management = self._exposure.management
        if management is not None and management.port != 0 and management.port == port:
            raise ValueError(
                f"[modular_api] management.port ({management.port}) must differ from the main port. "
                "Use another port for the management listener."
            )
        app = self.build(port=port)
        if management is not None:
            asyncio.run(self._serve_listeners(app, port=port, host=host))
            return
        # The effective exposure, so a misconfiguration shows at deploy time (issue #90).
        for line in self.startup_lines(port=port):
            print(line)
        uvicorn.run(app, host=host, port=port, **SERVE_UVICORN_OPTIONS)

    async def _serve_listeners(
        self,
        app: Starlette,
        *,
        port: int,
        host: str,
        on_ready: Callable[[Any, Any], None] | None = None,
    ) -> None:
        """Runs the main and the management uvicorn servers in the running event loop (issue #93).

        ``on_ready(main_server, management_server)`` is called once both are bound, which is how a caller
        reads the ports when ``0`` was asked for.
        """
        import uvicorn  # noqa: PLC0415 — lazy import, only needed at runtime

        management = self._exposure.management
        assert management is not None
        main_server = uvicorn.Server(uvicorn.Config(app, host=host, port=port, **SERVE_UVICORN_OPTIONS))
        management_server = uvicorn.Server(
            uvicorn.Config(
                self.build_management(),
                host=management.host,
                port=management.port,
                lifespan="off",
                **SERVE_UVICORN_OPTIONS,
            )
        )
        main_task = asyncio.create_task(_run_listener(main_server, "main", host, port))
        management_task: asyncio.Task[None] | None = None
        try:
            await _until_started(main_server, main_task)
            management_task = asyncio.create_task(
                _run_listener(management_server, "management", management.host, management.port)
            )
            await _until_started(management_server, management_task)

            for line in self.startup_lines(
                port=_bound_port(main_server), management_port=_bound_port(management_server)
            ):
                print(line)
            if on_ready is not None:
                on_ready(main_server, management_server)
            # Either one ending (a signal reaches uvicorn, or `should_exit` is set) ends both.
            await asyncio.wait({main_task, management_task}, return_when=asyncio.FIRST_COMPLETED)
        finally:
            # Main first (stop taking traffic), then management. Awaiting the main task runs the lifespan
            # shutdown, which is where the plugins shut down: exactly once, also when startup failed.
            main_server.should_exit = True
            await asyncio.gather(main_task, return_exceptions=True)
            management_server.should_exit = True
            if management_task is not None:
                await asyncio.gather(management_task, return_exceptions=True)
        for task in (main_task, management_task):
            if task is not None and not task.cancelled() and task.exception() is not None:
                raise task.exception()  # pyright: ignore[reportGeneralTypeIssues]

    def export_openapi(
        self,
        format: Literal["json", "yaml"] = "json",
        servers: list[dict[str, str]] | None = None,
    ) -> str:
        """Return the complete OpenAPI document without starting the server (issue #91).

        It is the same document ``/openapi.json`` (or ``/openapi.yaml``) serves for this
        configuration, plugin routes included, so the contract can be published as a build
        artifact. It opens no port and does not require ``docs`` to be enabled.

        Every plugin's ``setup()`` runs on a host that never listens, then the plugins are shut
        down. ``validate()`` does not run, so no database is needed. ``servers`` overrides the
        constructor's; when neither is set the document has no ``servers`` entry. ``"json"``
        returns indented JSON with a trailing newline, ``"yaml"`` the served YAML; any other
        ``format`` raises ``ValueError``.

        Synchronous like ``build()``: plugin ``setup()`` and ``validate()`` are synchronous in
        this SDK. Only an asynchronous plugin shutdown callback needs a loop, which is run
        with ``asyncio.run``, so call this from synchronous code (a build script), not from a
        running event loop, if a plugin has one.
        """
        if format not in ("json", "yaml"):
            raise ValueError(
                f"[modular_api] Invalid export_openapi format: {format!r}. Use 'json' or 'yaml'."
            )
        # A separate health service: plugin setup registers checks, and exporting must not change
        # what the served /health evaluates.
        health_service = HealthService(version=self._version, release_id=self._release_id)
        plugin_host = self._set_up_plugins(
            port=None,
            servers=servers if servers is not None else self._servers,
            health_service=health_service,
            validate=False,
        )
        try:
            capability = plugin_host.resolve_capability(OPENAPI_SPEC_CAPABILITY_ID)
            if capability is None:
                raise PluginHostError(
                    "PLUGIN_VALIDATION_FAILED", "The OpenAPI plugin did not expose the spec."
                )
            if format == "json":
                return json.dumps(capability.value.spec, indent=2) + "\n"
            return capability.value.yaml
        finally:
            plugin_host.shutdown_sync()

    def startup_lines(self, *, port: int = 8000, management_port: int | None = None) -> list[str]:
        """The startup log: the effective exposure, then URLs only for registered endpoints.

        With a management listener (issue #93) the main health URLs are tagged ``(status only)``, then
        ``Management listener -> ...`` and the URLs it serves follow. ``management_port`` is the port actually
        bound (it differs from the configured one with port 0).
        """
        paths = operational_route_paths(
            self._base_path,
            self._metrics_path if self._metrics_enabled else None,
            self._exposure.health_probes,
        )
        root = f"http://localhost:{port}"
        management = self._exposure.management
        status_only = "" if management is None else " (status only)"
        lines = [
            "Operational endpoints: "
            + describe_operational_exposure(self._exposure),
            f"Health -> {root}{paths.health_path}{status_only}",
        ]
        if paths.live_path is not None and paths.ready_path is not None:
            lines.append(f"Liveness -> {root}{paths.live_path}{status_only}")
            lines.append(f"Readiness -> {root}{paths.ready_path}{status_only}")
        if management is None:
            lines.extend(self._docs_lines(root, paths))
            if paths.metrics_path is not None:
                lines.append(f"Metrics -> {root}{paths.metrics_path}")
            return lines

        management_root = (
            f"http://{management.host}:{management.port if management_port is None else management_port}"
        )
        lines.append(f"Management listener -> {management_root}")
        lines.append(f"Health -> {management_root}{paths.health_path}")
        if paths.live_path is not None and paths.ready_path is not None:
            lines.append(f"Liveness -> {management_root}{paths.live_path}")
            lines.append(f"Readiness -> {management_root}{paths.ready_path}")
        lines.extend(self._docs_lines(management_root if management.docs else root, paths))
        if paths.metrics_path is not None:
            lines.append(f"Metrics -> {management_root}{paths.metrics_path}")
        return lines

    def _docs_lines(self, root: str, paths: OperationalRoutePaths) -> list[str]:
        """The docs URLs under the base of the listener that serves them."""
        if self._exposure.docs is None:
            return []
        lines: list[str] = []
        if self._exposure.docs.ui:
            lines.append(f"Docs  -> {root}{paths.docs_path}")
        lines.append(f"OpenAPI JSON -> {root}{paths.openapi_json_path}")
        lines.append(f"OpenAPI YAML -> {root}{paths.openapi_yaml_path}")
        return lines

    # ── Private helpers ───────────────────────────────────────

    def _set_up_plugins(
        self,
        *,
        port: int | None,
        servers: list[dict[str, str]] | None,
        health_service: HealthService,
        validate: bool = True,
    ) -> RuntimePluginHost:
        """Build every runtime plugin and run its ``setup()`` on a fresh host, then freeze it.

        Shared by ``build()`` and ``export_openapi()`` so the served and the exported contract
        cannot diverge (issue #91). ``validate()`` runs only when serving: it may need the
        database, and registration is frozen before it, so it cannot change the contract.
        """
        runtime_plugins = [
            *self._plugins,
            *build_runtime_plugins(
                base_path=self._base_path,
                title=self._title,
                version=self._version,
                port=port,
                health_service=health_service,
                exposure=self._exposure,
                graphql=self._graphql,
                registered_paths=[route.path for route in api_registry.routes],
                servers=servers,
                metric_registry=self._metric_registry,
                requests_total=self._http_requests_total,
                requests_in_flight=self._http_requests_in_flight,
                request_duration=self._http_request_duration,
                metrics_path=self._metrics_path if self._metrics_enabled else None,
                metrics_authorize=(
                    self._exposure.metrics.authorize if self._exposure.metrics is not None else None
                ),
            ),
        ]

        seen_plugin_ids: set[str] = set()
        for plugin in runtime_plugins:
            if plugin.manifest.id in seen_plugin_ids:
                raise PluginHostError(
                    "PLUGIN_ID_CONFLICT",
                    f"Duplicate plugin id: {plugin.manifest.id}",
                    resource_id=plugin.manifest.id,
                )
            seen_plugin_ids.add(plugin.manifest.id)

        ordered_plugins = order_plugins(runtime_plugins)

        plugin_host = RuntimePluginHost(
            base_path=self._base_path,
            title=self._title,
            version=self._version,
        )
        try:
            for plugin in ordered_plugins:
                plugin_host.begin_plugin_setup(plugin.manifest.id)
                try:
                    plugin.setup(plugin_host)
                finally:
                    plugin_host.end_plugin_setup()
                plugin_host.on_shutdown(plugin.shutdown)
            plugin_host.freeze()
            if validate:
                validation_results: list[PluginValidationResult] = []
                for plugin in ordered_plugins:
                    validation_results.extend(plugin.validate(plugin_host))
                plugin_host.assert_valid(validation_results)
        except Exception:
            plugin_host.shutdown_sync()
            raise

        return plugin_host

    def _build_management_app(
        self,
        plugin_host: RuntimePluginHost,
        management: ManagementListener,
        excluded_log_routes: list[str],
    ) -> Starlette:
        """The management ASGI app (issue #93): request logging and the operational routes that moved.

        Application middlewares, plugin middlewares, tracing and the metrics middleware are not added, so
        management traffic is not counted and no application auth or CORS applies to it. Business routes
        are not mounted, so they answer 404. It has no lifespan: the plugins shut down with the main app's.
        """
        routes: list[Route | Mount] = list(
            plugin_host.build_routes(filter=lambda route: moves_to_management(route, management.docs))
        )
        app = Starlette(routes=routes)
        app.add_middleware(
            logging_middleware(
                log_level=self._log_level,
                service_name=self._title,
                excluded_routes=excluded_log_routes,
                trace_field_formatter=(
                    self._tracing.trace_field_formatter if self._tracing else None
                ),
            ),
        )
        return app

    def _collect_routes(self) -> list[Route | Mount]:
        """Collect all module routes."""
        routes: list[Route | Mount] = []

        # Module use-case routes
        for mount_path, router in self._module_routers:
            routes.append(Mount(mount_path, app=router))

        return routes

    @staticmethod
    def _normalize_base(path: str) -> str:
        if not path:
            return ""
        return path if path.startswith("/") else f"/{path}"


def _tracing_excluded_routes(operational_paths: OperationalRoutePaths) -> tuple[str, ...]:
    """Operational routes kept out of the trace store.

    Derived from ``operational_paths`` rather than hardcoded, so it cannot drift apart
    from the logger's own exclusions — health, docs, openapi and metrics are noise in a
    trace store.
    """
    # The parameter was `object` with a `type: ignore` on each read. `OperationalRoutePaths` is what the
    # caller already builds, so naming it makes all five reads checked instead of suppressed.
    paths = [
        operational_paths.health_path,
        operational_paths.docs_path,
        operational_paths.openapi_json_path,
        operational_paths.openapi_yaml_path,
    ]
    if operational_paths.live_path is not None and operational_paths.ready_path is not None:
        paths.extend([operational_paths.live_path, operational_paths.ready_path])
    metrics_path = operational_paths.metrics_path
    if metrics_path is not None:
        paths.append(metrics_path)
    return tuple(paths)


async def _run_listener(server: Any, name: str, host: str, port: int) -> None:
    """Runs one uvicorn server and turns its bind failure into an exception.

    uvicorn logs a bind failure and calls ``sys.exit(1)``, after running the lifespan shutdown. A
    ``SystemExit`` inside a task would stop the event loop, so it becomes an ``OSError`` here.
    """
    try:
        await server.serve()
    except SystemExit:
        raise OSError(
            f"[modular_api] Could not bind the {name} listener on {host}:{port} (see the uvicorn log above)."
        ) from None


async def _until_started(server: Any, task: asyncio.Task[None]) -> None:
    """Waits until the server is accepting connections; raises what ended its task if it never did."""
    while not server.started and not task.done():
        await asyncio.sleep(0.01)
    if server.started:
        return
    await task
    raise RuntimeError("[modular_api] A listener stopped before it started.")


def _bound_port(server: Any) -> int:
    return int(server.servers[0].sockets[0].getsockname()[1])
