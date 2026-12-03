"""Exposure of /docs, /openapi.json, /openapi.yaml and the detail of /health (issue #90, ADR-0007)."""

from __future__ import annotations

import contextlib
import http.client
import json
import threading
import time
import warnings
from collections.abc import Generator, Iterator
from typing import Any

import pytest
import uvicorn
from starlette.testclient import TestClient

from modular_api import (
    DOCS_DEFAULT_WARNING,
    HEALTH_DETAILS_DEFAULT_WARNING,
    Capability,
    DocsExposure,
    HealthCheck,
    HealthCheckResult,
    HealthOptions,
    HealthStatus,
    ModularApi,
    Plugin,
    PluginHost,
    PluginManifest,
    PluginRequirement,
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
    options: dict[str, Any] = {"base_path": "/api", "title": "Exposure", "version": "1.2.3"}
    options.update(kwargs)
    return ModularApi(**options)


@contextlib.contextmanager
def raw_server(api: ModularApi) -> Generator[int]:
    """A real uvicorn server, so the path reaches the app exactly as a deployment would see it."""
    server = uvicorn.Server(
        uvicorn.Config(api.build(), host="127.0.0.1", port=0, log_level="warning")
    )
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


def raw_request(port: int, method: str, path: str) -> tuple[int, str]:
    """Sends the path byte for byte: no client-side normalization of `//`, case or percent-encoding."""
    connection = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    try:
        connection.request(method, path)
        response = connection.getresponse()
        return response.status, response.read().decode("utf-8", errors="replace")
    finally:
        connection.close()


def is_documentation(body: str) -> bool:
    """True when the body carries the docs page or an OpenAPI document.

    The markers are content only those endpoints produce; a 404 page may echo the requested path,
    so the path itself (e.g. `swagger-ui.css`) is not a marker.
    """
    return (
        "DocsUI.init" in body
        or '"openapi":"3' in body
        or '"openapi": "3' in body
        or "openapi: 3" in body
    )


DOC_PATH_VARIANTS = [
    "/api/docs",
    "/api/docs/",
    "/api/DOCS",
    "/api/Docs",
    "/api//docs",
    "//api/docs",
    "/api/docs/index.html",
    "/api/docs/swagger-ui.css",
    "/api/docs?x=1",
    "/api/openapi.json",
    "/api/openapi.json/",
    "/api/OPENAPI.JSON",
    "/api//openapi.json",
    "/api/openapi.yaml",
    "/api/openapi.yaml/",
    "/api/OpenAPI.yaml",
    "/api%2Fdocs",
    "/api/%2Fdocs",
    "/api%2Fopenapi.json",
    "/api%252Fdocs",
    "/api/%252Fopenapi.json",
    "/docs",
    "/openapi.json",
]


@pytest.fixture(autouse=True)
def _quiet() -> Iterator[None]:
    # Unset options warn by design; the tests that look at warnings capture them themselves.
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", FutureWarning)
        yield


def test_docs_false_never_serves_documentation_on_any_path_variant() -> None:
    api = make_api(docs=False, health=HealthOptions(details="never"))
    with raw_server(api) as port:
        for method in ("GET", "HEAD"):
            for path in DOC_PATH_VARIANTS:
                status, body = raw_request(port, method, path)
                assert (method, path, status) == (method, path, 404)
                assert not is_documentation(body), f"{method} {path}"


def test_docs_false_still_serves_health() -> None:
    api = make_api(docs=False, health=HealthOptions(details="never"))
    with TestClient(api.build()) as client:
        assert client.get("/api/health").status_code == 200


def test_docs_false_keeps_the_spec_capability_for_other_plugins() -> None:
    seen: list[Capability] = []

    class Consumer(Plugin):
        manifest = PluginManifest(
            id="test.consumer",
            display_name="Consumer",
            version="1.0.0",
            host_api_version=">=0.1.0 <0.2.0",
            requires=[PluginRequirement(type="plugin", id="modular_api.openapi")],
        )

        def setup(self, host: PluginHost) -> None:
            seen.append(host.require_capability("modular_api.openapi.spec"))

    make_api(docs=False, health=HealthOptions(details="never")).plugin(Consumer()).build()
    assert seen
    assert seen[0].value.spec["openapi"] == "3.0.0"


def test_public_docs_serves_the_ui_the_json_and_the_yaml() -> None:
    api = make_api(docs=DocsExposure(), health=HealthOptions(details="never"))
    with TestClient(api.build()) as client:
        docs = client.get("/api/docs")
        assert docs.status_code == 200
        assert "/api/openapi.json" in docs.text
        assert client.get("/api/openapi.json").status_code == 200
        assert client.get("/api/openapi.yaml").status_code == 200


def test_ui_false_serves_the_json_and_the_yaml_but_not_the_ui() -> None:
    api = make_api(docs=DocsExposure(ui=False), health=HealthOptions(details="never"))
    with TestClient(api.build()) as client:
        docs = client.get("/api/docs")
        assert docs.status_code == 404
        assert not is_documentation(docs.text)
        json_response = client.get("/api/openapi.json")
        assert json_response.status_code == 200
        assert json_response.json()["openapi"] == "3.0.0"
        assert "openapi: 3.0.0" in client.get("/api/openapi.yaml").text


def test_health_details_never_returns_only_status_when_healthy() -> None:
    api = make_api(docs=False, health=HealthOptions(details="never"))
    with TestClient(api.build()) as client:
        res = client.get("/api/health")
        assert res.status_code == 200
        assert res.json() == {"status": "pass"}


def test_health_details_never_hides_a_failing_check() -> None:
    api = make_api(docs=False, health=HealthOptions(details="never"))
    api.add_health_check(FailingCheck())
    with TestClient(api.build()) as client:
        res = client.get("/api/health")
        assert res.status_code == 503
        assert res.json() == {"status": "fail"}
        assert res.text.replace(" ", "") == '{"status":"fail"}'
        assert "ECONNREFUSED" not in res.text
        assert "database" not in res.text
        assert "1.2.3" not in res.text


def test_health_details_always_returns_the_full_document() -> None:
    api = make_api(docs=False, health=HealthOptions(details="always"))
    api.add_health_check(FailingCheck())
    with TestClient(api.build()) as client:
        res = client.get("/api/health")
        assert res.status_code == 503
        body = res.json()
        assert body["version"] == "1.2.3"
        assert "releaseId" in body
        assert "ECONNREFUSED" in json.dumps(body["checks"])


def test_unset_options_keep_today_behavior_and_warn_about_each() -> None:
    with warnings.catch_warnings(record=True) as caught:
        warnings.simplefilter("always")
        api = make_api()
        with TestClient(api.build()) as client:
            assert client.get("/api/docs").status_code == 200
            assert client.get("/api/openapi.json").status_code == 200
            assert client.get("/api/health").json()["version"] == "1.2.3"
    messages = [str(w.message) for w in caught]
    assert DOCS_DEFAULT_WARNING in messages
    assert HEALTH_DETAILS_DEFAULT_WARNING in messages


def test_no_warning_when_both_options_are_set() -> None:
    with warnings.catch_warnings(record=True) as caught:
        warnings.simplefilter("always")
        make_api(docs=False, health=HealthOptions(details="never")).build()
    messages = [str(w.message) for w in caught]
    assert DOCS_DEFAULT_WARNING not in messages
    assert HEALTH_DETAILS_DEFAULT_WARNING not in messages


def test_warning_texts_use_python_names() -> None:
    # Same text as TypeScript and Dart, with the option written the way Python spells it.
    assert DOCS_DEFAULT_WARNING == (
        "[modular_api] `docs` is not set, so /docs, /openapi.json and /openapi.yaml are public. "
        "From 0.9.0 the default is `docs=False`. Set `docs` explicitly to keep the current behavior (issue #90)."
    )
    assert HEALTH_DETAILS_DEFAULT_WARNING == (
        "[modular_api] `health.details` is not set, so /health returns the version, the release id and every check "
        "with its output. From 0.9.0 the default is 'never'. Set `health.details` explicitly to keep the current "
        "behavior (issue #90)."
    )


def test_startup_log_reports_the_exposure_and_omits_unregistered_urls() -> None:
    output = "\n".join(
        make_api(docs=False, health=HealthOptions(details="never")).startup_lines(port=8080)
    )
    assert "Operational endpoints: docs=off health.details=never metrics=off" in output
    assert "/api/health" in output
    assert "/api/docs" not in output
    assert "/api/openapi.json" not in output
    assert "/api/openapi.yaml" not in output


def test_startup_log_reports_spec_only_docs_and_enabled_metrics() -> None:
    output = "\n".join(
        make_api(
            docs=DocsExposure(ui=False),
            health=HealthOptions(details="always"),
            metrics_enabled=True,
        ).startup_lines(port=8080)
    )
    assert (
        "Operational endpoints: docs=public(spec only) health.details=always metrics=public"
        in output
    )
    assert "/api/docs" not in output
    assert "/api/openapi.json" in output
    assert "/api/metrics" in output


def test_serve_prints_the_startup_log(
    monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    monkeypatch.setattr(uvicorn, "run", lambda *args, **kwargs: None)  # pyright: ignore[reportUnknownLambdaType]
    make_api(docs=DocsExposure(), health=HealthOptions(details="never")).serve(port=8123)
    out = capsys.readouterr().out
    assert "Operational endpoints: docs=public health.details=never metrics=off" in out
    assert "http://localhost:8123/api/docs" in out


@pytest.mark.parametrize(
    ("name", "options"),
    [
        ("docs=True", {"docs": True}),
        ("docs as dict", {"docs": {"access": "public"}}),
        ("docs protected", {"docs": DocsExposure(access="protected")}),  # pyright: ignore[reportArgumentType]
        ("docs.ui not bool", {"docs": DocsExposure(ui="no")}),  # pyright: ignore[reportArgumentType]
        ("health.details unknown", {"health": HealthOptions(details="when-authorized")}),  # pyright: ignore[reportArgumentType]
        ("health as string", {"health": "never"}),
        ("health as dict", {"health": {"details": "never"}}),
    ],
)
def test_invalid_options_fail_closed_in_the_constructor(name: str, options: dict[str, Any]) -> None:
    with pytest.raises(ValueError, match=r"^\[modular_api\] Invalid"):
        ModularApi(**options)
