"""Optional management listener for the operational endpoints (issue #93)."""

from __future__ import annotations

import asyncio
import http.client
import socket
from collections.abc import Iterator
from typing import Any

import pytest
import uvicorn
from starlette.applications import Starlette
from starlette.testclient import TestClient
from starlette.types import ASGIApp, Receive, Scope, Send

from modular_api import (
    GuardResult,
    HealthCheck,
    HealthCheckResult,
    HealthOptions,
    HealthStatus,
    ManagementListener,
    MetricsExposure,
    ModularApi,
    OperationalRequest,
    Plugin,
    PluginHost,
    PluginManifest,
    PluginRoute,
    ProtectedAccess,
)
from modular_api.core.registry import api_registry
from modular_api.core.usecase import Input, Output, UseCase
from modular_api.core.operational_exposure import DocsExposure

PATHS_DOCS = ["/api/docs", "/api/openapi.json", "/api/openapi.yaml"]


class _PingInput(Input):
    pass


class _PingOutput(Output):
    pong: bool = True

    @property
    def status_code(self) -> int:
        return 200


class _PingUseCase(UseCase[_PingInput, _PingOutput]):
    def __init__(self, inp: _PingInput) -> None:
        self._input = inp

    @property
    def input(self) -> _PingInput:
        return self._input

    def validate(self) -> str | None:
        return None

    async def execute(self) -> _PingOutput:
        return _PingOutput()

    @staticmethod
    def from_json(json: dict[str, Any]) -> _PingUseCase:
        return _PingUseCase(_PingInput())


class _FixedCheck(HealthCheck):
    def __init__(self, status: HealthStatus = HealthStatus.PASS) -> None:
        self._status = status

    @property
    def name(self) -> str:
        return "database"

    async def check(self) -> HealthCheckResult:
        return HealthCheckResult(status=self._status, output="db output")


class _CountingPlugin(Plugin):
    """Counts its own shutdowns and serves one business route."""

    def __init__(self) -> None:
        self.manifest = PluginManifest(
            id="acme.counting",
            display_name="Counting",
            version="1.0.0",
            host_api_version=">=0.1.0 <0.2.0",
        )
        self.shutdowns = 0

    def setup(self, host: PluginHost) -> None:
        host.register_route(
            PluginRoute(
                id="acme.hello",
                method="GET",
                path="/hello",
                visibility="custom",
                handler=lambda _: {"status": 200, "body": {"hello": "world"}},
            )
        )

    async def shutdown(self) -> None:
        self.shutdowns += 1


@pytest.fixture(autouse=True)
def _clean_registry() -> Iterator[None]:
    api_registry.clear()
    yield
    api_registry.clear()


def make_api(plugin: Plugin | None = None, **kwargs: Any) -> ModularApi:
    options: dict[str, Any] = {"base_path": "/api", "title": "Management", "version": "4.0.0"}
    options.update(kwargs)
    api = ModularApi(**options)
    api.add_health_check(_FixedCheck())
    api.module("demo", lambda m: m.usecase("ping", _PingUseCase.from_json, method="GET"))
    if plugin is not None:
        api.plugin(plugin)
    return api


def clients(api: ModularApi) -> tuple[TestClient, TestClient]:
    return TestClient(api.build()), TestClient(api.build_management())


OPS = ManagementListener(port=0)


# ── What moves ────────────────────────────────────────────────


def test_is_off_by_default_nothing_moves() -> None:
    api = make_api(
        docs=DocsExposure(),
        metrics=MetricsExposure(),
        health=HealthOptions(details="always"),
    )
    main = TestClient(api.build())
    assert main.get("/api/metrics").status_code == 200
    assert main.get("/api/docs").status_code == 200
    assert main.get("/api/health").json()["version"] == "4.0.0"
    assert "management" not in api.startup_lines()[0]


def test_moves_metrics_and_health_details_to_management() -> None:
    main, mgmt = clients(
        make_api(management=OPS, metrics=MetricsExposure(), health=HealthOptions(details="always"))
    )
    assert main.get("/api/metrics").status_code == 404
    on_main = main.get("/api/health")
    assert on_main.status_code == 200
    assert on_main.json() == {"status": "pass"}
    detail = mgmt.get("/api/health").json()
    assert detail["version"] == "4.0.0"
    assert "checks" in detail
    metrics = mgmt.get("/api/metrics")
    assert metrics.status_code == 200
    assert "http_requests_total" in metrics.text


def test_main_health_keeps_the_503_when_a_check_fails() -> None:
    api = ModularApi(base_path="/api", management=OPS, health=HealthOptions(details="always"))
    api.add_health_check(_FixedCheck(HealthStatus.FAIL))
    main, mgmt = clients(api)
    response = main.get("/api/health")
    assert response.status_code == 503
    assert response.json() == {"status": "fail"}
    assert mgmt.get("/api/health").status_code == 503


def test_docs_move_to_management_by_default() -> None:
    main, mgmt = clients(make_api(management=OPS, docs=DocsExposure()))
    for path in PATHS_DOCS:
        assert main.get(path).status_code == 404
        assert mgmt.get(path).status_code == 200


def test_docs_stay_on_main_with_docs_false() -> None:
    main, mgmt = clients(
        make_api(
            management=ManagementListener(port=0, docs=False),
            docs=DocsExposure(),
            metrics=MetricsExposure(),
        )
    )
    for path in PATHS_DOCS:
        assert main.get(path).status_code == 200
        assert mgmt.get(path).status_code == 404
    assert mgmt.get("/api/metrics").status_code == 200


def test_business_routes_are_served_only_on_main() -> None:
    main, mgmt = clients(make_api(_CountingPlugin(), management=OPS))
    assert main.get("/api/demo/ping").status_code == 200
    assert main.get("/api/hello").status_code == 200
    assert mgmt.get("/api/demo/ping").status_code == 404
    assert mgmt.get("/api/hello").status_code == 404
    assert mgmt.get("/").status_code == 404


def test_probes_are_on_both_listeners_status_only_on_main() -> None:
    main, mgmt = clients(
        make_api(management=OPS, health=HealthOptions(details="always", probes=True))
    )
    for path in ("/api/health/live", "/api/health/ready"):
        on_main = main.get(path)
        assert on_main.status_code == 200
        assert on_main.json() == {"status": "pass"}
        on_management = mgmt.get(path).json()
        assert on_management["status"] == "pass"
        assert len(on_management) > 1


def test_liveness_on_main_is_pass_even_when_a_check_fails() -> None:
    api = ModularApi(base_path="/api", management=OPS, health=HealthOptions(probes=True))
    api.add_health_check(_FixedCheck(HealthStatus.FAIL))
    main, _ = clients(api)
    assert main.get("/api/health/live").json() == {"status": "pass"}
    assert main.get("/api/health/ready").status_code == 503


def test_probes_are_not_registered_when_off() -> None:
    main, mgmt = clients(make_api(management=OPS))
    assert main.get("/api/health/live").status_code == 404
    assert mgmt.get("/api/health/live").status_code == 404


def test_protected_guards_apply_on_management() -> None:
    def authorize(request: OperationalRequest) -> GuardResult:
        key = request.headers.get("x-api-key")
        if key is None:
            return GuardResult.unauthenticated('ApiKey realm="ops"')
        return GuardResult.allow() if key == "secret" else GuardResult.forbidden()

    main, mgmt = clients(
        make_api(
            management=OPS,
            metrics=MetricsExposure(access="protected", authorize=authorize),
            health=HealthOptions(details=ProtectedAccess(authorize=authorize)),
        )
    )
    anonymous = mgmt.get("/api/metrics")
    assert anonymous.status_code == 401
    assert anonymous.headers["www-authenticate"] == 'ApiKey realm="ops"'
    assert anonymous.headers["cache-control"] == "no-store"
    assert mgmt.get("/api/metrics", headers={"x-api-key": "nope"}).status_code == 403
    assert mgmt.get("/api/metrics", headers={"x-api-key": "secret"}).status_code == 200

    detail = mgmt.get("/api/health", headers={"x-api-key": "secret"})
    assert detail.json()["version"] == "4.0.0"
    assert detail.headers["cache-control"] == "no-store"
    assert mgmt.get("/api/health").json() == {"status": "pass"}
    # Main stays status-only, even for an allowed caller.
    assert main.get("/api/health", headers={"x-api-key": "secret"}).json() == {"status": "pass"}


# ── What runs on management ───────────────────────────────────


def test_application_middleware_runs_on_main_and_not_on_management() -> None:
    seen: list[str] = []

    class Recorder:
        def __init__(self, app: ASGIApp) -> None:
            self.app = app

        async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
            if scope["type"] == "http":
                seen.append(scope["path"])
            await self.app(scope, receive, send)

    api = make_api(management=OPS, metrics=MetricsExposure())
    api.use(Recorder)
    main, mgmt = clients(api)
    main.get("/api/demo/ping")
    mgmt.get("/api/metrics")
    mgmt.get("/api/health")
    assert seen == ["/api/demo/ping"]


def test_counts_business_traffic_on_main_and_never_management_traffic() -> None:
    main, mgmt = clients(make_api(management=OPS, metrics=MetricsExposure()))
    main.get("/api/demo/ping")
    main.get("/api/demo/ping")
    mgmt.get("/api/demo/ping")  # 404 on management: not counted
    body = mgmt.get("/api/metrics").text
    lines = [line for line in body.splitlines() if line.startswith("http_requests_total{")]
    assert len(lines) == 1
    assert 'route="/api/demo/ping"' in lines[0]
    assert lines[0].endswith(" 2") or lines[0].endswith(" 2.0")
    assert 'route="/api/metrics"' not in body


# ── build() and build_management() ────────────────────────────


def test_build_returns_the_main_app_and_build_management_the_one_it_prepared() -> None:
    api = make_api(management=OPS)
    main = api.build()
    mgmt = api.build_management()
    assert isinstance(main, Starlette) and isinstance(mgmt, Starlette)
    assert mgmt is not main
    assert api.build_management() is mgmt


def test_build_management_requires_build_first() -> None:
    api = make_api(management=OPS)
    with pytest.raises(RuntimeError, match=r"^\[modular_api\] build_management\(\) requires build\(\)"):
        api.build_management()


def test_build_management_without_management_raises() -> None:
    api = make_api()
    api.build()
    with pytest.raises(RuntimeError, match=r"requires the `management` option"):
        api.build_management()


def test_both_apps_come_from_one_plugin_setup() -> None:
    setups: list[int] = []

    class Setup(Plugin):
        manifest = PluginManifest(
            id="acme.setup", display_name="Setup", version="1.0.0", host_api_version=">=0.1.0 <0.2.0"
        )

        def setup(self, host: PluginHost) -> None:
            setups.append(1)

    api = make_api(Setup(), management=OPS)
    api.build()
    api.build_management()
    assert setups == [1]


# ── Options ───────────────────────────────────────────────────


def test_management_listener_is_frozen_with_defaults() -> None:
    options = ManagementListener(port=9464)
    assert (options.host, options.docs) == ("127.0.0.1", True)
    with pytest.raises(AttributeError):
        options.port = 1  # pyright: ignore[reportAttributeAccessIssue]


@pytest.mark.parametrize(
    ("value", "option"),
    [
        (ManagementListener(port=-1), "management.port"),
        (ManagementListener(port=65536), "management.port"),
        (ManagementListener(port=1.5), "management.port"),  # pyright: ignore[reportArgumentType]
        (ManagementListener(port="9464"), "management.port"),  # pyright: ignore[reportArgumentType]
        (ManagementListener(port=True), "management.port"),  # pyright: ignore[reportArgumentType]
        (ManagementListener(port=9464, host=""), "management.host"),
        (ManagementListener(port=9464, host="  "), "management.host"),
        (ManagementListener(port=9464, host=7), "management.host"),  # pyright: ignore[reportArgumentType]
        (ManagementListener(port=9464, docs="yes"), "management.docs"),  # pyright: ignore[reportArgumentType]
        ("9464", "management"),
        (9464, "management"),
        ({"port": 9464}, "management"),
        (True, "management"),
        (False, "management"),
    ],
)
def test_invalid_options_fail_closed_in_the_constructor(value: Any, option: str) -> None:
    with pytest.raises(ValueError, match=rf"^\[modular_api\] Invalid `{option}` option"):
        ModularApi(management=value)


def test_exposure_line_is_identical_when_off_and_appends_management_when_set() -> None:
    off = make_api(docs=DocsExposure()).startup_lines()[0]
    assert off == "Operational endpoints: docs=public health.details=never metrics=off"
    on = make_api(
        docs=DocsExposure(), management=ManagementListener(port=9464, host="10.0.0.5")
    ).startup_lines()[0]
    assert on == off + " management=10.0.0.5:9464"


# ── Startup log ───────────────────────────────────────────────


def test_startup_lines_show_the_management_address_and_where_each_endpoint_is_served() -> None:
    api = make_api(
        management=ManagementListener(port=9464),
        docs=DocsExposure(),
        metrics=MetricsExposure(),
        health=HealthOptions(probes=True),
    )
    lines = api.startup_lines(port=8080)
    main, mgmt = "http://localhost:8080", "http://127.0.0.1:9464"
    assert f"Management listener -> {mgmt}" in lines
    assert f"Health -> {main}/api/health (status only)" in lines
    assert f"Liveness -> {main}/api/health/live (status only)" in lines
    assert f"Readiness -> {main}/api/health/ready (status only)" in lines
    assert f"Health -> {mgmt}/api/health" in lines
    assert f"Metrics -> {mgmt}/api/metrics" in lines
    assert f"Docs  -> {mgmt}/api/docs" in lines
    assert f"OpenAPI JSON -> {mgmt}/api/openapi.json" in lines
    assert [ln for ln in lines if main in ln and any(w in ln for w in ("Metrics", "Docs", "OpenAPI"))] == []
    assert lines.index(f"Management listener -> {mgmt}") > lines.index(
        f"Readiness -> {main}/api/health/ready (status only)"
    )


def test_startup_lines_put_the_docs_under_the_main_address_with_docs_false() -> None:
    api = make_api(management=ManagementListener(port=9464, docs=False), docs=DocsExposure())
    assert "Docs  -> http://localhost:8080/api/docs" in api.startup_lines(port=8080)


def test_startup_lines_use_the_bound_management_port() -> None:
    api = make_api(management=OPS)
    assert "Management listener -> http://127.0.0.1:5555" in api.startup_lines(management_port=5555)


# ── export_openapi ────────────────────────────────────────────


def test_export_openapi_is_unaffected() -> None:
    plain = make_api(_CountingPlugin(), docs=DocsExposure(), metrics=MetricsExposure()).export_openapi()
    api_registry.clear()
    managed = make_api(
        _CountingPlugin(),
        docs=DocsExposure(),
        metrics=MetricsExposure(),
        management=ManagementListener(port=9464),
    ).export_openapi()
    assert managed == plain


# ── serve() lifecycle, with real sockets ──────────────────────


def free_port() -> int:
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def can_bind(port: int) -> bool:
    with socket.socket() as probe:
        try:
            probe.bind(("127.0.0.1", port))
        except OSError:
            return False
        return True


async def fetch(port: int, path: str) -> tuple[int, str]:
    def _get() -> tuple[int, str]:
        connection = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            connection.request("GET", path)
            response = connection.getresponse()
            return response.status, response.read().decode()
        finally:
            connection.close()

    return await asyncio.to_thread(_get)


def bound(server: uvicorn.Server) -> int:
    return int(server.servers[0].sockets[0].getsockname()[1])


class Running:
    """A `_serve_listeners` run, bounded: it never waits more than a few seconds for anything."""

    def __init__(self, api: ModularApi, main_port: int = 0) -> None:
        self.api = api
        self.main_port = main_port
        self.ready: asyncio.Future[tuple[uvicorn.Server, uvicorn.Server]] = asyncio.Future()
        self.task: asyncio.Task[None] | None = None

    def start(self) -> None:
        app = self.api.build()

        def on_ready(main: Any, management: Any) -> None:
            self.ready.set_result((main, management))

        self.task = asyncio.create_task(
            self.api._serve_listeners(  # pyright: ignore[reportPrivateUsage]
                app, port=self.main_port, host="127.0.0.1", on_ready=on_ready
            )
        )

    async def servers(self) -> tuple[uvicorn.Server, uvicorn.Server]:
        assert self.task is not None
        await asyncio.wait(
            {self.task, asyncio.ensure_future(self.ready)}, timeout=15, return_when=asyncio.FIRST_COMPLETED
        )
        assert self.ready.done(), "the listeners did not start"
        return self.ready.result()

    async def finished(self) -> None:
        assert self.task is not None
        await asyncio.wait_for(self.task, timeout=15)


async def test_serve_runs_two_servers_without_proxy_headers(capsys: pytest.CaptureFixture[str]) -> None:
    run = Running(make_api(management=OPS, metrics=MetricsExposure()))
    run.start()
    main, mgmt = await run.servers()
    try:
        assert main.config.proxy_headers is False and mgmt.config.proxy_headers is False
        assert bound(main) != bound(mgmt)
        assert (await fetch(bound(main), "/api/demo/ping"))[0] == 200
        assert (await fetch(bound(main), "/api/metrics"))[0] == 404
        assert (await fetch(bound(mgmt), "/api/metrics"))[0] == 200
        assert (await fetch(bound(mgmt), "/api/demo/ping"))[0] == 404
        printed = capsys.readouterr().out
        assert f"Management listener -> http://127.0.0.1:{bound(mgmt)}" in printed
    finally:
        main.should_exit = True
        await run.finished()


async def test_stopping_main_stops_management_and_shuts_down_once() -> None:
    plugin = _CountingPlugin()
    run = Running(make_api(plugin, management=OPS))
    run.start()
    main, mgmt = await run.servers()
    main_port, mgmt_port = bound(main), bound(mgmt)
    main.should_exit = True
    await run.finished()
    assert mgmt.should_exit is True
    assert plugin.shutdowns == 1
    assert can_bind(main_port) and can_bind(mgmt_port)


async def test_stopping_management_stops_main_and_shuts_down_once() -> None:
    plugin = _CountingPlugin()
    run = Running(make_api(plugin, management=OPS))
    run.start()
    main, mgmt = await run.servers()
    main_port, mgmt_port = bound(main), bound(mgmt)
    mgmt.should_exit = True
    await run.finished()
    assert main.should_exit is True
    assert plugin.shutdowns == 1
    assert can_bind(main_port) and can_bind(mgmt_port)


async def test_management_bind_failure_fails_serve_frees_main_and_shuts_down_once() -> None:
    blocker = socket.socket()
    blocker.bind(("127.0.0.1", 0))
    blocker.listen()
    busy = blocker.getsockname()[1]
    main_port = free_port()
    plugin = _CountingPlugin()
    run = Running(make_api(plugin, management=ManagementListener(port=busy)), main_port=main_port)
    try:
        run.start()
        with pytest.raises(OSError, match="management listener"):
            await run.finished()
        assert can_bind(main_port)
        assert plugin.shutdowns == 1
    finally:
        blocker.close()


async def test_main_bind_failure_fails_serve_and_shuts_down_once() -> None:
    blocker = socket.socket()
    blocker.bind(("127.0.0.1", 0))
    blocker.listen()
    plugin = _CountingPlugin()
    run = Running(make_api(plugin, management=OPS), main_port=blocker.getsockname()[1])
    try:
        run.start()
        with pytest.raises(OSError, match="main listener"):
            await run.finished()
        assert plugin.shutdowns == 1
    finally:
        blocker.close()


def test_serve_rejects_the_same_port_before_binding() -> None:
    port = free_port()
    api = make_api(management=ManagementListener(port=port))
    with pytest.raises(ValueError, match=r"management\.port .* must differ"):
        api.serve(port=port, host="127.0.0.1")
    assert can_bind(port)
    assert api._management_app is None  # pyright: ignore[reportPrivateUsage]  # nothing was built


def test_serve_without_management_still_uses_uvicorn_run(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    calls: list[dict[str, Any]] = []
    monkeypatch.setattr(uvicorn, "run", lambda app, **kwargs: calls.append(kwargs))  # pyright: ignore[reportUnknownLambdaType]
    make_api().serve(port=8123)
    assert calls and calls[0]["proxy_headers"] is False
    assert "management" not in capsys.readouterr().out


def test_serve_with_management_runs_the_listeners(monkeypatch: pytest.MonkeyPatch) -> None:
    seen: dict[str, Any] = {}

    async def fake(self: ModularApi, app: Any, *, port: int, host: str, on_ready: Any = None) -> None:
        seen.update(app=app, port=port, host=host)

    monkeypatch.setattr(ModularApi, "_serve_listeners", fake)
    make_api(management=ManagementListener(port=0)).serve(port=0, host="127.0.0.1")
    assert isinstance(seen["app"], Starlette)
    assert seen["host"] == "127.0.0.1"
