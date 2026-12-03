"""Exporting the OpenAPI document without starting the server (issue #91)."""

from __future__ import annotations

import json
from collections.abc import Iterator
from dataclasses import dataclass
from typing import Any

import pytest
import uvicorn
from starlette.responses import JSONResponse
from starlette.testclient import TestClient

from modular_api import (
    DocsExposure,
    HealthOptions,
    MetricsExposure,
    ModularApi,
    Plugin,
    PluginHost,
    PluginManifest,
    PluginRoute,
)
from modular_api.core.plugin import PluginRequestContext, PluginValidationResult
from modular_api.core.registry import api_registry
from modular_api.core.usecase import Input, Output, UseCase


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


@dataclass
class _Probe:
    setups: int = 0
    validations: int = 0
    shutdowns: int = 0


class _ContractPlugin(Plugin):
    """A documented route, an operational route, and a validate() that would need a database."""

    manifest = PluginManifest(
        id="test.contract",
        display_name="Contract",
        version="1.0.0",
        host_api_version=">=0.1.0 <0.2.0",
    )

    def __init__(self, probe: _Probe) -> None:
        self._probe = probe

    def setup(self, host: PluginHost) -> None:
        self._probe.setups += 1

        def handler(_: PluginRequestContext) -> JSONResponse:
            return JSONResponse({"ok": True})

        host.register_route(
            PluginRoute(
                id="reports.get",
                method="GET",
                path="/reports/monthly",
                visibility="custom",
                handler=handler,
                openapi={"summary": "Monthly report", "responses": {"200": {"description": "The report"}}},
            )
        )
        host.register_route(
            PluginRoute(
                id="ops.status",
                method="GET",
                path="/ops/status",
                visibility="operational",
                handler=handler,
                openapi={"summary": "Must not be documented", "responses": {"200": {"description": "ok"}}},
            )
        )

    def validate(self, host: PluginHost) -> list[PluginValidationResult]:
        self._probe.validations += 1
        return []

    async def shutdown(self) -> None:
        self._probe.shutdowns += 1


@pytest.fixture(autouse=True)
def _clean_registry() -> Iterator[None]:
    api_registry.clear()
    yield
    api_registry.clear()


def _build(**options: Any) -> tuple[ModularApi, _Probe]:
    api = ModularApi(base_path="/api", title="Export", version="2.1.0", **options)
    api.module("billing", lambda m: m.usecase("ping", _PingUseCase.from_json))
    probe = _Probe()
    api.plugin(_ContractPlugin(probe))
    return api, probe


def test_returns_the_same_document_openapi_json_and_yaml_serve_plugin_routes_included() -> None:
    servers = [{"url": "https://api.example.com", "description": "Production"}]
    exported, _ = _build(servers=servers)
    exported_json = exported.export_openapi()
    exported_yaml = exported.export_openapi("yaml")
    api_registry.clear()

    served, _ = _build(servers=servers, docs=DocsExposure())
    with TestClient(served.build()) as client:
        assert json.loads(exported_json) == client.get("/api/openapi.json").json()
        assert exported_yaml == client.get("/api/openapi.yaml").text

    spec = json.loads(exported_json)
    assert "/api/billing/ping" in spec["paths"]
    assert spec["paths"]["/api/reports/monthly"]["get"]["summary"] == "Monthly report"
    assert spec["servers"] == servers


def test_json_is_indented_with_a_trailing_newline() -> None:
    api, _ = _build()
    text = api.export_openapi()
    assert text.endswith("}\n")
    assert text == json.dumps(json.loads(text), indent=2) + "\n"


def test_excludes_operational_routes() -> None:
    api, _ = _build(docs=DocsExposure(), health=HealthOptions(details="always"), metrics=MetricsExposure())
    paths = list(json.loads(api.export_openapi())["paths"])
    assert paths == ["/api/billing/ping", "/api/reports/monthly"]


def test_opens_no_port_and_does_not_require_docs(monkeypatch: pytest.MonkeyPatch) -> None:
    def forbidden(*_: Any, **__: Any) -> None:
        raise AssertionError("exporting must not open a port")

    monkeypatch.setattr(uvicorn, "run", forbidden)
    monkeypatch.setattr(uvicorn.Server, "serve", forbidden)
    api, _ = _build(docs=False)
    spec = json.loads(api.export_openapi())
    assert spec["openapi"] == "3.0.0"
    assert spec["info"] == {"title": "Export", "version": "2.1.0", "description": "Auto-generated by modular_api"}


def test_has_no_servers_entry_unless_configured_and_the_argument_overrides_the_constructor() -> None:
    plain, _ = _build()
    assert "servers" not in json.loads(plain.export_openapi())
    api_registry.clear()

    configured, _ = _build(servers=[{"url": "https://a.example"}])
    override = [{"url": "https://b.example"}]
    assert json.loads(configured.export_openapi(servers=override))["servers"] == override
    assert "https://b.example" in configured.export_openapi("yaml", servers=override)


def test_a_served_spec_still_defaults_to_the_local_port() -> None:
    api, _ = _build(docs=DocsExposure())
    with TestClient(api.build(port=9123)) as client:
        servers = client.get("/api/openapi.json").json()["servers"]
    assert servers == [{"url": "http://localhost:9123", "description": "Local"}]


def test_runs_plugin_setup_and_shutdown_but_not_validate() -> None:
    api, probe = _build()
    api.export_openapi()
    assert (probe.setups, probe.validations, probe.shutdowns) == (1, 0, 1)


def test_does_not_change_what_the_served_health_evaluates() -> None:
    api, _ = _build(health=HealthOptions(details="always"))
    api.export_openapi()
    api.export_openapi()
    with TestClient(api.build()) as client:
        checks = client.get("/api/health").json()["checks"]
    # Only the GraphQL runtime check from build() itself, not one per export.
    assert len(checks) == 1


def test_rejects_an_unknown_format() -> None:
    api, _ = _build()
    with pytest.raises(ValueError, match="Invalid export_openapi format"):
        api.export_openapi("xml")  # pyright: ignore[reportArgumentType]
