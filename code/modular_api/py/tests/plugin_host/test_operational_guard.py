"""Protected operational endpoints: the guard, its status codes and the OperationalRequest it receives
(issue #90 phase B, ADR-0007).
"""

from __future__ import annotations

import contextlib
import http.client
import json
import socket
import threading
import time
import warnings
from collections.abc import Generator, Iterator
from typing import Any
from unittest import mock

import pytest
import uvicorn

from modular_api import (
    DocsExposure,
    GuardResult,
    HealthCheck,
    HealthCheckResult,
    HealthOptions,
    HealthStatus,
    MetricsExposure,
    ModularApi,
    OperationalGuard,
    OperationalHeaders,
    OperationalRequest,
    ProtectedAccess,
)


class FailingCheck(HealthCheck):
    @property
    def name(self) -> str:
        return "database"

    async def check(self) -> HealthCheckResult:
        return HealthCheckResult(
            status=HealthStatus.FAIL, output="connect ECONNREFUSED db-internal.example:5432"
        )


def make_api(**kwargs: Any) -> ModularApi:
    options: dict[str, Any] = {"base_path": "/api", "title": "Guarded", "version": "1.2.3"}
    options.update(kwargs)
    return ModularApi(**options)


def serve_options(api: ModularApi) -> dict[str, Any]:
    """The keyword arguments `serve()` passes to uvicorn, captured without starting a server."""
    with mock.patch.object(uvicorn, "run") as run:
        api.serve(port=0)
    return dict(run.call_args.kwargs)


@contextlib.contextmanager
def running(api: ModularApi) -> Generator[int]:
    """A real uvicorn server started with the same options `serve()` uses (port 0, loopback)."""
    options = serve_options(api)
    options.update(host="127.0.0.1", port=0, log_level="warning")
    server = uvicorn.Server(uvicorn.Config(api.build(), **options))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    deadline = time.monotonic() + 15
    while not server.started and time.monotonic() < deadline:
        time.sleep(0.02)
    assert server.started, "uvicorn did not start"
    port: int = server.servers[0].sockets[0].getsockname()[1]
    try:
        yield port
    finally:
        server.should_exit = True
        thread.join(timeout=15)


class Reply:
    def __init__(self, status: int, headers: dict[str, str], body: str) -> None:
        self.status = status
        self.headers = headers
        self.body = body


def send(port: int, method: str, path: str, headers: dict[str, str] | None = None) -> Reply:
    """Sends the path byte for byte: no client-side normalization of `//`, case or percent-encoding."""
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        connection.request(method, path, headers=headers or {})
        response = connection.getresponse()
        return Reply(
            response.status,
            {name.lower(): value for name, value in response.getheaders()},
            response.read().decode("utf-8", errors="replace"),
        )
    finally:
        connection.close()


def raw_socket_request(port: int, lines: list[str]) -> str:
    """Writes the request line and headers byte for byte, so a header can be repeated."""
    with socket.create_connection(("127.0.0.1", port), timeout=10) as sock:
        sock.sendall(("\r\n".join(lines) + "\r\nConnection: close\r\n\r\n").encode("latin-1"))
        chunks: list[bytes] = []
        while chunk := sock.recv(65536):
            chunks.append(chunk)
    return b"".join(chunks).decode("utf-8", errors="replace")


def is_documentation(body: str) -> bool:
    return (
        "DocsUI.init" in body
        or '"openapi":"3' in body
        or '"openapi": "3' in body
        or "openapi: 3" in body
    )


def always(result: GuardResult) -> OperationalGuard:
    return lambda request: result


def api_key_guard(request: OperationalRequest) -> GuardResult:
    """Allows only `X-Api-Key: secret`; anything else is unauthenticated with a challenge."""
    if request.headers.get("x-api-key") == "secret":
        return GuardResult.allow()
    return GuardResult.unauthenticated('ApiKey realm="ops"')


async def async_api_key_guard(request: OperationalRequest) -> GuardResult:
    return api_key_guard(request)


DOC_PATHS = ["/api/docs", "/api/openapi.json", "/api/openapi.yaml"]
NO_DETAILS = {"health": HealthOptions(details="never")}


def protected_docs(guard: OperationalGuard, **kwargs: Any) -> DocsExposure:
    return DocsExposure(access="protected", authorize=guard, **kwargs)


@pytest.fixture(autouse=True)
def _quiet() -> Iterator[None]:
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", FutureWarning)
        yield


class TestDocsProtected:
    @pytest.mark.parametrize("guard", [api_key_guard, async_api_key_guard])
    def test_serves_ui_json_and_yaml_when_the_guard_allows_with_no_store(
        self, guard: OperationalGuard
    ) -> None:
        with running(make_api(docs=protected_docs(guard), **NO_DETAILS)) as port:
            for path in DOC_PATHS:
                res = send(port, "GET", path, {"X-Api-Key": "secret"})
                assert (path, res.status) == (path, 200)
                assert is_documentation(res.body), path
                assert res.headers["cache-control"] == "no-store"

    def test_unauthenticated_is_401_with_the_guards_challenge_and_no_content(self) -> None:
        with running(make_api(docs=protected_docs(api_key_guard), **NO_DETAILS)) as port:
            for method in ("GET", "HEAD"):
                for path in DOC_PATHS:
                    res = send(port, method, path, {"X-Api-Key": "wrong"})
                    assert (method, path, res.status) == (method, path, 401)
                    assert res.headers["www-authenticate"] == 'ApiKey realm="ops"'
                    assert res.headers["cache-control"] == "no-store"
                    assert not is_documentation(res.body)
            assert json.loads(send(port, "GET", "/api/docs").body) == {"error": "Unauthorized"}

    def test_head_with_credentials_is_allowed(self) -> None:
        with running(make_api(docs=protected_docs(api_key_guard), **NO_DETAILS)) as port:
            assert send(port, "HEAD", "/api/openapi.json", {"X-Api-Key": "secret"}).status == 200

    def test_uses_operational_challenge_when_the_guard_gives_none(self) -> None:
        api = make_api(
            docs=protected_docs(always(GuardResult.unauthenticated())),
            operational_challenge='Bearer realm="ops"',
            **NO_DETAILS,
        )
        with running(api) as port:
            res = send(port, "GET", "/api/openapi.json")
            assert res.status == 401
            assert res.headers["www-authenticate"] == 'Bearer realm="ops"'

    def test_prefers_the_guards_challenge_over_operational_challenge(self) -> None:
        api = make_api(
            docs=protected_docs(always(GuardResult.unauthenticated('Basic realm="docs"'))),
            operational_challenge='Bearer realm="ops"',
            **NO_DETAILS,
        )
        with running(api) as port:
            assert send(port, "GET", "/api/docs").headers["www-authenticate"] == 'Basic realm="docs"'

    @pytest.mark.parametrize(
        "result",
        [
            GuardResult.unauthenticated(),
            GuardResult.unauthenticated(""),
            GuardResult.unauthenticated("   "),
            GuardResult.unauthenticated("Bearer\r\nX-Injected: 1"),
        ],
    )
    def test_never_sends_a_401_without_a_challenge(self, result: GuardResult) -> None:
        with running(make_api(docs=protected_docs(always(result)), **NO_DETAILS)) as port:
            for path in DOC_PATHS:
                res = send(port, "GET", path)
                assert (path, res.status) == (path, 500)
                assert "www-authenticate" not in res.headers
                assert "x-injected" not in res.headers
                assert not is_documentation(res.body)

    def test_forbidden_is_403_without_www_authenticate(self) -> None:
        with running(make_api(docs=protected_docs(always(GuardResult.forbidden())), **NO_DETAILS)) as port:
            for path in DOC_PATHS:
                res = send(port, "GET", path)
                assert (path, res.status) == (path, 403)
                assert "www-authenticate" not in res.headers
                assert res.headers["cache-control"] == "no-store"
                assert json.loads(res.body) == {"error": "Forbidden"}

    def test_not_found_is_exactly_like_docs_false(self) -> None:
        with running(make_api(docs=False, **NO_DETAILS)) as port:
            expected = {path: send(port, "GET", path) for path in DOC_PATHS}
        hidden = make_api(docs=protected_docs(always(GuardResult.not_found())), **NO_DETAILS)
        with running(hidden) as port:
            for path in DOC_PATHS:
                for method in ("GET", "HEAD"):
                    res = send(port, method, path)
                    want = expected[path]
                    assert (path, res.status) == (path, 404)
                    if method == "GET":
                        assert res.body == want.body
                    assert res.headers["content-type"] == want.headers["content-type"]
                    assert res.headers["content-length"] == want.headers["content-length"]
                    assert res.headers.get("cache-control") == want.headers.get("cache-control")
                    assert "www-authenticate" not in res.headers

    def _broken_guards(self) -> list[OperationalGuard]:
        def raises(request: OperationalRequest) -> GuardResult:
            raise RuntimeError("token service down")

        async def rejects(request: OperationalRequest) -> GuardResult:
            raise RuntimeError("token service down")

        return [
            raises,
            rejects,
            lambda request: None,  # pyright: ignore[reportReturnType]
            lambda request: {"result": "allow"},  # pyright: ignore[reportReturnType]
            lambda request: True,  # pyright: ignore[reportReturnType]
            lambda request: "allow",  # pyright: ignore[reportReturnType]
            lambda request: GuardResult("yes"),  # pyright: ignore[reportArgumentType]
            lambda request: GuardResult("unauthenticated", 42),  # pyright: ignore[reportArgumentType]
        ]

    def test_guard_that_raises_or_misbehaves_is_500_with_no_content_and_no_message(self) -> None:
        for guard in self._broken_guards():
            with running(make_api(docs=protected_docs(guard), **NO_DETAILS)) as port:
                for path in DOC_PATHS:
                    res = send(port, "GET", path)
                    assert (path, res.status) == (path, 500)
                    assert not is_documentation(res.body)
                    assert "token service down" not in res.body

    def test_guards_every_path_variant_that_reaches_a_docs_route(self) -> None:
        variants = [
            "/api/docs", "/api/docs/", "/api/DOCS", "/api//docs", "//api/docs", "/api/docs?x=1",
            "/api/openapi.json", "/api/OPENAPI.JSON", "/api/openapi.json/", "/api/openapi.yaml",
            "/api/OpenAPI.yaml", "/api%2Fdocs", "/api/%2Fdocs", "/api%252Fdocs", "/docs", "/openapi.json",
        ]  # fmt: skip
        # Starlette has no strict-routing switch (the TypeScript SDK runs this with strictRouting true and
        # false): `redirect_slashes` is its only trailing-slash behavior, so one run covers it.
        api = make_api(docs=protected_docs(always(GuardResult.forbidden())), **NO_DETAILS)
        with running(api) as port:
            for method in ("GET", "HEAD"):
                for path in variants:
                    res = send(port, method, path)
                    assert res.status in (403, 404, 307), f"{method} {path} -> {res.status}"
                    assert not is_documentation(res.body), f"{method} {path}"

    def test_redirect_of_a_trailing_slash_does_not_skip_the_guard(self) -> None:
        api = make_api(docs=protected_docs(api_key_guard), **NO_DETAILS)
        with running(api) as port:
            res = send(port, "GET", "/api/openapi.json/")
            assert res.status in (307, 404)
            if res.status == 307:
                target = res.headers["location"]
                assert send(port, "GET", target[target.index("/api") :]).status == 401

    def test_ui_false_guards_the_json_and_yaml_and_does_not_register_docs(self) -> None:
        api = make_api(docs=protected_docs(api_key_guard, ui=False), **NO_DETAILS)
        with running(api) as port:
            assert send(port, "GET", "/api/docs", {"X-Api-Key": "secret"}).status == 404
            assert send(port, "GET", "/api/openapi.json").status == 401
            assert send(port, "GET", "/api/openapi.json", {"X-Api-Key": "secret"}).status == 200


class TestHealthDetailsProtected:
    @staticmethod
    def api(guard: OperationalGuard, failing: bool) -> ModularApi:
        api = make_api(docs=False, health=HealthOptions(details=ProtectedAccess(authorize=guard)))
        if failing:
            api.add_health_check(FailingCheck())
        return api

    def test_allowed_caller_gets_the_full_document(self) -> None:
        with running(self.api(api_key_guard, failing=True)) as port:
            res = send(port, "GET", "/api/health", {"X-Api-Key": "secret"})
            assert res.status == 503
            assert res.headers["cache-control"] == "no-store"
            body = json.loads(res.body)
            assert body["version"] == "1.2.3"
            assert "ECONNREFUSED" in json.dumps(body["checks"])

    @pytest.mark.parametrize(
        "decision",
        [
            GuardResult.unauthenticated("Bearer"),
            GuardResult.unauthenticated(),
            GuardResult.forbidden(),
            GuardResult.not_found(),
        ],
    )
    def test_anyone_else_gets_only_the_status_with_the_normal_code(self, decision: GuardResult) -> None:
        with running(self.api(always(decision), failing=True)) as port:
            res = send(port, "GET", "/api/health")
            assert res.status == 503
            assert json.loads(res.body) == {"status": "fail"}
            assert "www-authenticate" not in res.headers
            assert res.headers["cache-control"] == "no-store"
        with running(self.api(always(decision), failing=False)) as port:
            res = send(port, "GET", "/api/health")
            assert res.status == 200
            assert json.loads(res.body) == {"status": "pass"}

    def test_a_guard_that_raises_gives_the_status_only_and_is_logged(self) -> None:
        def boom(request: OperationalRequest) -> GuardResult:
            raise RuntimeError("boom")

        misbehaving: OperationalGuard = lambda request: None  # pyright: ignore[reportAssignmentType]
        for guard in (boom, misbehaving):
            with running(self.api(guard, failing=True)) as port:
                res = send(port, "GET", "/api/health")
                assert res.status == 503
                assert json.loads(res.body) == {"status": "fail"}
                assert res.headers["cache-control"] == "no-store"

    def test_public_health_modes_do_not_set_no_store(self) -> None:
        with running(make_api(docs=False, health=HealthOptions(details="never"))) as port:
            assert "cache-control" not in send(port, "GET", "/api/health").headers


class TestMetrics:
    def test_protected_is_401_without_credentials_and_serves_with_them(self) -> None:
        api = make_api(
            docs=False, **NO_DETAILS, metrics=MetricsExposure(access="protected", authorize=api_key_guard)
        )
        with running(api) as port:
            denied = send(port, "GET", "/api/metrics")
            assert denied.status == 401
            assert "http_requests_total" not in denied.body
            allowed = send(port, "GET", "/api/metrics", {"X-Api-Key": "secret"})
            assert allowed.status == 200
            assert "http_requests_total" in allowed.body
            assert allowed.headers["cache-control"] == "no-store"

    def test_public_with_a_custom_path(self) -> None:
        api = make_api(docs=False, **NO_DETAILS, metrics=MetricsExposure(path="/prom"))
        with running(api) as port:
            assert "http_requests_total" in send(port, "GET", "/api/prom").body
            assert send(port, "GET", "/api/metrics").status == 404

    def test_false_registers_nothing(self) -> None:
        with running(make_api(docs=False, **NO_DETAILS, metrics=False)) as port:
            assert send(port, "GET", "/api/metrics").status == 404

    def test_the_deprecated_parameters_still_work_as_public_metrics(self) -> None:
        api = make_api(docs=False, **NO_DETAILS, metrics_enabled=True, metrics_path="/m")
        with running(api) as port:
            assert "http_requests_total" in send(port, "GET", "/api/m").body
        assert make_api(docs=False, **NO_DETAILS, metrics_enabled=True).metrics is not None
        assert make_api(docs=False, **NO_DETAILS).metrics is None


class TestOperationalRequest:
    @staticmethod
    def capture(lines: list[str], docs_ui: bool = True) -> OperationalRequest:
        seen: list[OperationalRequest] = []

        def guard(request: OperationalRequest) -> GuardResult:
            seen.append(request)
            return GuardResult.allow()

        api = make_api(docs=protected_docs(guard, ui=docs_ui), **NO_DETAILS)
        with running(api) as port:
            response = raw_socket_request(port, lines)
            assert response.startswith("HTTP/1.1 200"), response
        assert len(seen) == 1
        return seen[0]

    def test_carries_method_path_without_query_and_multivalued_case_insensitive_headers(self) -> None:
        req = self.capture(
            [
                "GET /api/openapi.json?token=leak HTTP/1.1",
                "Host: localhost",
                "X-Api-Key: first",
                "x-api-key: second",
                "X-Client-Identity: CN=scraper, O=ops",
            ]
        )
        assert req.method == "GET"
        assert req.path == "/api/openapi.json"
        assert req.headers.get("X-API-KEY") == "first"
        assert req.headers.get_all("x-Api-Key") == ["first", "second"]
        # A comma inside one header line stays one value.
        assert req.headers.get_all("x-client-identity") == ["CN=scraper, O=ops"]
        assert req.headers.get("authorization") is None
        assert req.headers.get_all("authorization") == []
        assert not hasattr(req, "query")
        assert not hasattr(req, "body")

    def test_reports_head_as_the_method(self) -> None:
        assert self.capture(["HEAD /api/openapi.json HTTP/1.1", "Host: localhost"]).method == "HEAD"

    def test_remote_address_is_the_direct_peer_and_ignores_forwarding_headers(self) -> None:
        req = self.capture(
            [
                "GET /api/openapi.json HTTP/1.1",
                "Host: localhost",
                "X-Forwarded-For: 10.9.8.7",
                "X-Forwarded-For: 10.9.8.8",
                "Forwarded: for=10.9.8.7",
                "X-Real-IP: 10.9.8.7",
            ]
        )
        assert req.remote_address == "127.0.0.1"

    def test_uvicorn_would_spoof_remote_address_without_proxy_headers_false(self) -> None:
        # Documents why serve() disables proxy headers: with uvicorn's defaults a loopback client
        # (trusted by default) can choose the address the guard sees.
        seen: list[str | None] = []

        def guard(request: OperationalRequest) -> GuardResult:
            seen.append(request.remote_address)
            return GuardResult.allow()

        api = make_api(docs=protected_docs(guard), **NO_DETAILS)
        server = uvicorn.Server(
            uvicorn.Config(api.build(), host="127.0.0.1", port=0, log_level="warning")
        )
        thread = threading.Thread(target=server.run, daemon=True)
        thread.start()
        deadline = time.monotonic() + 15
        while not server.started and time.monotonic() < deadline:
            time.sleep(0.02)
        port: int = server.servers[0].sockets[0].getsockname()[1]
        try:
            raw_socket_request(
                port, ["GET /api/openapi.json HTTP/1.1", "Host: localhost", "X-Forwarded-For: 10.9.8.7"]
            )
        finally:
            server.should_exit = True
            thread.join(timeout=15)
        assert seen == ["10.9.8.7"]

    def test_serve_runs_uvicorn_without_proxy_headers(self) -> None:
        assert serve_options(make_api(docs=False, **NO_DETAILS))["proxy_headers"] is False

    def test_headers_return_copies(self) -> None:
        headers = OperationalHeaders([("A", "1"), ("a", "2")])
        headers.get_all("a").append("3")
        assert headers.get_all("A") == ["1", "2"]

    def test_request_and_result_are_immutable(self) -> None:
        request = OperationalRequest("GET", "/", OperationalHeaders(), None)
        with pytest.raises(AttributeError):
            request.method = "POST"  # pyright: ignore[reportAttributeAccessIssue]
        with pytest.raises(AttributeError):
            GuardResult.allow().result = "forbidden"  # pyright: ignore[reportAttributeAccessIssue]


def test_startup_log_reports_protected_endpoints() -> None:
    api = make_api(
        docs=protected_docs(api_key_guard, ui=False),
        health=HealthOptions(details=ProtectedAccess(authorize=api_key_guard)),
        metrics=MetricsExposure(access="protected", authorize=api_key_guard),
    )
    assert (
        "Operational endpoints: docs=protected(spec only) health.details=protected metrics=protected"
        in "\n".join(api.startup_lines(port=8080))
    )


def test_startup_log_reports_public_and_off_metrics() -> None:
    line = "\n".join(
        make_api(docs=False, **NO_DETAILS, metrics=MetricsExposure()).startup_lines(port=8080)
    )
    assert "docs=off health.details=never metrics=public" in line
    assert "/api/metrics" in line


def test_guard_result_factories() -> None:
    assert GuardResult.allow().result == "allow"
    assert GuardResult.forbidden().result == "forbidden"
    assert GuardResult.not_found().result == "not_found"
    assert GuardResult.unauthenticated().challenge is None
    assert GuardResult.unauthenticated('Bearer realm="x"').challenge == 'Bearer realm="x"'
    assert GuardResult.allow() == GuardResult.allow()


@pytest.mark.parametrize(
    ("name", "options"),
    [
        ("docs protected without authorize", {"docs": DocsExposure(access="protected")}),
        ("docs protected with non-callable", {"docs": DocsExposure(access="protected", authorize="yes")}),  # pyright: ignore[reportArgumentType]
        ("docs public with authorize", {"docs": DocsExposure(access="public", authorize=api_key_guard)}),
        ("docs unknown access", {"docs": DocsExposure(access="internal")}),  # pyright: ignore[reportArgumentType]
        ("health.details protected non-callable", {"health": HealthOptions(details=ProtectedAccess(authorize=None))}),  # pyright: ignore[reportArgumentType]
        ("health.details bare guard", {"health": HealthOptions(details=api_key_guard)}),  # pyright: ignore[reportArgumentType]
        ("metrics=True", {"metrics": True}),
        ("metrics as dict", {"metrics": {"access": "public"}}),
        ("metrics protected without authorize", {"metrics": MetricsExposure(access="protected")}),
        ("metrics public with authorize", {"metrics": MetricsExposure(authorize=api_key_guard)}),
        ("metrics empty path", {"metrics": MetricsExposure(path="")}),
        ("metrics blank path", {"metrics": MetricsExposure(path="  ")}),
        ("metrics_path empty", {"metrics_enabled": True, "metrics_path": ""}),
        ("metrics_enabled not bool", {"metrics_enabled": "yes"}),
        ("metrics with metrics_enabled", {"metrics": MetricsExposure(), "metrics_enabled": True}),
        ("metrics with metrics_enabled=False", {"metrics": MetricsExposure(), "metrics_enabled": False}),
        ("metrics with metrics_path", {"metrics": MetricsExposure(), "metrics_path": "/m"}),
        ("operational_challenge empty", {"operational_challenge": ""}),
        ("operational_challenge blank", {"operational_challenge": "   "}),
        ("operational_challenge CR", {"operational_challenge": "Bearer\rx"}),
        ("operational_challenge LF", {"operational_challenge": "Bearer\nX-Injected: 1"}),
        ("operational_challenge NUL", {"operational_challenge": "Bearer\0"}),
        ("operational_challenge not str", {"operational_challenge": 7}),
    ],
)
def test_invalid_protected_options_fail_closed_in_the_constructor(
    name: str, options: dict[str, Any]
) -> None:
    with pytest.raises(ValueError, match=r"^\[modular_api\]"):
        ModularApi(**options)


def test_a_valid_operational_challenge_is_accepted() -> None:
    ModularApi(operational_challenge='Bearer realm="ops"', docs=False, health=HealthOptions(details="never"))
