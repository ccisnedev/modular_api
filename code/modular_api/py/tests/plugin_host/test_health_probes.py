"""Liveness and readiness probes: /health/live and /health/ready (issue #92)."""

from __future__ import annotations

import asyncio
import time
from typing import Any

import pytest
from starlette.testclient import TestClient

from modular_api import (
    GuardResult,
    HealthCheck,
    HealthCheckResult,
    HealthOptions,
    HealthStatus,
    MetricsExposure,
    ModularApi,
    OperationalRequest,
    ProtectedAccess,
)


def make_api(checks: list[HealthCheck] | None = None, **kwargs: Any) -> ModularApi:
    options: dict[str, Any] = {"base_path": "/api", "title": "Probes", "version": "3.0.0"}
    options.update(kwargs)
    api = ModularApi(**options)
    for check in checks or []:
        api.add_health_check(check)
    return api


class FixedCheck(HealthCheck):
    def __init__(self, name: str, status: HealthStatus) -> None:
        self._name = name
        self._status = status
        self.calls = 0

    @property
    def name(self) -> str:
        return self._name

    async def check(self) -> HealthCheckResult:
        self.calls += 1
        return HealthCheckResult(status=self._status, output=f"{self._name} output")


class HangingCheck(HealthCheck):
    """A dependency that never answers: only its timeout ends the evaluation."""

    def __init__(self) -> None:
        self.calls = 0

    @property
    def name(self) -> str:
        return "hanging"

    @property
    def timeout(self) -> float:
        return 10.0

    async def check(self) -> HealthCheckResult:
        self.calls += 1
        await asyncio.sleep(3600)
        return HealthCheckResult(status=HealthStatus.PASS)


def test_registers_neither_route_by_default() -> None:
    with TestClient(make_api().build()) as client:
        assert client.get("/api/health/live").status_code == 404
        assert client.get("/api/health/ready").status_code == 404
        assert client.get("/api/health").status_code == 200


def test_live_never_runs_the_checks_while_a_check_fails_or_hangs() -> None:
    failing = FixedCheck("database", HealthStatus.FAIL)
    hanging = HangingCheck()
    api = make_api([failing, hanging], health=HealthOptions(probes=True))
    with TestClient(api.build()) as client:
        started = time.monotonic()
        live = client.get("/api/health/live")
        assert time.monotonic() - started < 2
        assert live.status_code == 200
        assert live.headers["content-type"].startswith("application/health+json")
        assert live.json() == {"status": "pass"}
        assert failing.calls == 0
        assert hanging.calls == 0


def test_ready_answers_503_when_a_check_fails_and_200_otherwise_like_health() -> None:
    api = make_api([FixedCheck("database", HealthStatus.FAIL)], health=HealthOptions(probes=True))
    with TestClient(api.build()) as client:
        ready = client.get("/api/health/ready")
        assert ready.status_code == 503
        assert ready.json() == {"status": "fail"}
        assert client.get("/api/health").status_code == 503
    api = make_api([FixedCheck("cache", HealthStatus.WARN)], health=HealthOptions(probes=True))
    with TestClient(api.build()) as client:
        ready = client.get("/api/health/ready")
        assert ready.status_code == 200
        assert ready.json() == {"status": "warn"}


def test_follows_details_always() -> None:
    api = make_api(
        [FixedCheck("database", HealthStatus.FAIL)],
        health=HealthOptions(probes=True, details="always"),
    )
    with TestClient(api.build()) as client:
        assert client.get("/api/health/live").json() == {
            "status": "pass",
            "version": "3.0.0",
            "releaseId": "3.0.0-debug",
        }
        ready = client.get("/api/health/ready").json()
        assert ready["version"] == "3.0.0"
        assert "database output" in str(ready["checks"])


def test_follows_details_never() -> None:
    api = make_api(
        [FixedCheck("database", HealthStatus.FAIL)],
        health=HealthOptions(probes=True, details="never"),
    )
    with TestClient(api.build()) as client:
        ready = client.get("/api/health/ready")
        assert "database" not in ready.text
        assert "3.0.0" not in ready.text
        assert "3.0.0" not in client.get("/api/health/live").text


def test_protected_details_keep_probes_public_and_the_guard_only_decides_the_detail() -> None:
    def authorize(request: OperationalRequest) -> GuardResult:
        if request.headers.get("x-ops-key") == "k":
            return GuardResult.allow()
        return GuardResult.forbidden()

    api = make_api(
        [FixedCheck("database", HealthStatus.PASS)],
        health=HealthOptions(probes=True, details=ProtectedAccess(authorize=authorize)),
    )
    with TestClient(api.build()) as client:
        for path in ("/api/health/live", "/api/health/ready"):
            anonymous = client.get(path)
            assert anonymous.status_code == 200
            assert anonymous.json() == {"status": "pass"}
            assert anonymous.headers["cache-control"] == "no-store"

            allowed = client.get(path, headers={"x-ops-key": "k"})
            assert allowed.status_code == 200
            assert allowed.json()["version"] == "3.0.0"
            assert allowed.headers["cache-control"] == "no-store"


def test_startup_lines_list_the_probe_urls_and_metrics_exclude_them() -> None:
    api = make_api(health=HealthOptions(probes=True), metrics=MetricsExposure(access="public"))
    lines = "\n".join(api.startup_lines(port=8000))
    assert "Liveness -> http://localhost:8000/api/health/live" in lines
    assert "Readiness -> http://localhost:8000/api/health/ready" in lines
    with TestClient(api.build()) as client:
        client.get("/api/health/live")
        client.get("/api/health/ready")
        metrics = client.get("/api/metrics").text
        assert "/health/live" not in metrics
        assert "/health/ready" not in metrics

    off = "\n".join(make_api().startup_lines(port=8000))
    assert "Liveness" not in off
    assert "Readiness" not in off


@pytest.mark.parametrize("value", ["yes", 1, 0, "true"])
def test_rejects_a_non_boolean_probes_option_at_construction(value: Any) -> None:
    with pytest.raises(ValueError, match=r"\[modular_api\] Invalid `health.probes` option"):
        ModularApi(health=HealthOptions(probes=value))
