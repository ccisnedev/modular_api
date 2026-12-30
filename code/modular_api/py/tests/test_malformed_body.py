"""A body that cannot become the use case input is a client error: 400, not 500 (#44)."""

from __future__ import annotations

import json
from typing import Any

import pytest
from starlette.applications import Starlette
from starlette.routing import Route
from starlette.testclient import TestClient

from modular_api.core.use_case_exception import UseCaseException
from modular_api.core.usecase import Input, Output, UseCase
from modular_api.core.usecase_handler import usecase_handler


class CountInput(Input):
    count: int = 0


class CountOutput(Output):
    count: int = 0

    @property
    def status_code(self) -> int:
        return 200


class LEAKMARK123Error(Exception):
    """A class whose name carries the marker: a class name is not a safe source for error_type."""


class LEAKMARK123TypeError(TypeError):
    """A subclass of a recognized class whose name carries the marker."""


def _reject_by_command(raw: object) -> None:
    """Commands a test puts in ``count`` to make from_json raise, each quoting the value it got
    the way real mapping code does. The TypeScript and Dart suites have the same commands."""
    if not isinstance(raw, str) or ":" not in raw:
        return
    command, value = raw.split(":", 1)
    if command == "reject":
        raise UseCaseException(
            status_code=400,
            message=f"Rejected count {value}",
            error_code="REJECTED",
            details={"count": value},
        )
    if command == "unavailable":
        raise UseCaseException(status_code=503, message=f"No counter for {value}", error_code="UNAVAILABLE")
    if command == "crash":
        # A class the handler does not recognize.
        raise AttributeError(f"cannot count {value}")
    if command == "hostile":
        raise LEAKMARK123Error(f"cannot count {value}")
    if command == "hostile-shape":
        raise LEAKMARK123TypeError(f"cannot count {value}")
    if command == "unserializable":
        # json.dumps cannot serialize an object(), so the error response itself fails.
        raise UseCaseException(
            status_code=400,
            message=f"Rejected count {value}",
            error_code="REJECTED",
            details={"count": object()},
        )


class CountUseCase(UseCase[CountInput, CountOutput]):
    """A hand-written from_json that trusts the shape of the body, as fromJson code often does."""

    def __init__(self, data: dict[str, Any]) -> None:
        raw = data["count"]  # KeyError when missing
        if raw == "boom":
            raise UseCaseException(status_code=422, message="No boom", error_code="BOOM")
        _reject_by_command(raw)
        self._input = CountInput(count=int(raw))  # ValueError / TypeError on a bad shape

    @property
    def input(self) -> CountInput:
        return self._input

    def validate(self) -> str | None:
        return None

    async def execute(self) -> CountOutput:
        return CountOutput(count=self._input.count)


class _SpyLogger:
    def __init__(self) -> None:
        self.calls: list[tuple[str, str, dict[str, object] | None]] = []

    def __getattr__(self, level: str) -> Any:
        def log(msg: str, *, fields: dict[str, object] | None = None) -> None:
            self.calls.append((level, msg, fields))

        return log


def _client(logger: _SpyLogger | None = None, body_limit: int | None = None) -> TestClient:
    async def with_logger(request: Any) -> Any:
        if logger is not None:
            request.state.modular_logger = logger
        return await usecase_handler(CountUseCase, body_limit=body_limit)(request)

    app = Starlette(routes=[Route("/count", with_logger, methods=["POST"])])
    return TestClient(app, raise_server_exceptions=False)


def _post(client: TestClient, body: str | bytes) -> Any:
    return client.post("/count", content=body, headers={"content-type": "application/json"})


@pytest.mark.parametrize("body", ["{not json", "", "{", "nul"])
def test_unparseable_body_returns_400(body: str) -> None:
    resp = _post(_client(), body)
    assert resp.status_code == 400
    assert resp.json() == {"error": "Invalid JSON in request body"}


@pytest.mark.parametrize("body", ["[1, 2]", '"text"', "42", "null", "true"])
def test_json_that_is_not_an_object_returns_400(body: str) -> None:
    resp = _post(_client(), body)
    assert resp.status_code == 400
    assert resp.json() == {"error": "Request body must be a JSON object"}


@pytest.mark.parametrize(
    "payload",
    [
        {},  # KeyError: missing field
        {"count": "abc"},  # ValueError: int("abc")
        {"count": [1]},  # TypeError: int([1])
    ],
)
def test_error_inside_from_json_returns_400_without_details(payload: dict[str, Any]) -> None:
    logger = _SpyLogger()
    resp = _post(_client(logger), json.dumps(payload))

    assert resp.status_code == 400
    assert resp.json() == {"error": "Invalid request body"}
    levels = [level for level, _, _ in logger.calls]
    assert "warning" in levels
    assert "error" not in levels


def test_use_case_exception_inside_from_json_keeps_its_status() -> None:
    resp = _post(_client(), json.dumps({"count": "boom"}))
    assert resp.status_code == 422
    assert resp.json()["error"] == "BOOM"


def test_well_formed_body_still_succeeds() -> None:
    resp = _post(_client(), json.dumps({"count": "7"}))
    assert resp.status_code == 200
    assert resp.json() == {"count": 7}


# ── What a rejected body leaves in the log ──────────────────────────
#
# The exception behind a rejected body describes the input, and some quote it: ``int("x")``
# prints the value. A body can carry a credential, so the log keeps only the status and the
# exception class. The same cases, with the same expectations, are in the TypeScript and Dart
# suites.

_MARK = "LEAKMARK123"
# A truncated quote still leaks, so the check looks for a prefix of the marker.
_MARK_PREFIX = "LEAKMARK"


def _warning(msg: str, fields: dict[str, object]) -> tuple[str, str, dict[str, object]]:
    return ("warning", msg, fields)


def _error(msg: str, fields: dict[str, object]) -> tuple[str, str, dict[str, object]]:
    return ("error", msg, fields)


def _expect_no_leak(
    body: str | bytes,
    status: int,
    response: dict[str, object],
    record: tuple[str, str, dict[str, object]],
    limit: int | None = None,
) -> None:
    """The response is unchanged; the one log record is exactly ``record``; no part of the marker
    is logged."""
    logger = _SpyLogger()
    resp = _post(_client(logger, body_limit=limit), body)

    assert resp.status_code == status
    assert resp.json() == response
    assert logger.calls == [record]
    assert _MARK_PREFIX not in repr(logger.calls)


@pytest.mark.parametrize(
    ("body", "limit", "status", "response", "record"),
    [
        pytest.param(
            '{"refreshToken": ' + _MARK + "}",
            None,
            400,
            {"error": "Invalid JSON in request body"},
            _warning("Invalid JSON in request body", {"status": 400, "error_type": "JSONDecodeError"}),
            id="invalid JSON",
        ),
        pytest.param(
            '{"refreshToken": ' + _MARK + "}",
            1024,
            400,
            {"error": "Invalid JSON in request body"},
            _warning("Invalid JSON in request body", {"status": 400, "error_type": "JSONDecodeError"}),
            id="invalid JSON under a body limit",
        ),
        pytest.param(
            '["' + _MARK + '"]',
            None,
            400,
            {"error": "Request body must be a JSON object"},
            _warning("Request body must be a JSON object", {"status": 400}),
            id="not an object",
        ),
        pytest.param(
            '{"count": "' + _MARK + '"}',
            None,
            400,
            {"error": "Invalid request body"},
            _warning("Invalid request body", {"status": 400, "error_type": "ValueError"}),
            id="wrong shape for from_json",
        ),
        pytest.param(
            '{"count": "reject:' + _MARK + '"}',
            None,
            400,
            {"error": "REJECTED", "message": f"Rejected count {_MARK}", "details": {"count": _MARK}},
            _warning("UseCaseException", {"status": 400, "error_type": "UseCaseException"}),
            id="UseCaseException 4xx from from_json",
        ),
        pytest.param(
            '{"count": "unavailable:' + _MARK + '"}',
            None,
            503,
            {"error": "UNAVAILABLE", "message": f"No counter for {_MARK}"},
            _error("UseCaseException", {"status": 503, "error_type": "UseCaseException"}),
            id="UseCaseException 5xx from from_json",
        ),
        pytest.param(
            '{"count": "crash:' + _MARK + '"}',
            None,
            500,
            {"error": "Internal server error"},
            _error("Unexpected error in use case handler", {"status": 500, "error_type": "unrecognized"}),
            id="unexpected exception from from_json",
        ),
        pytest.param(
            '{"count": "hostile:' + _MARK + '"}',
            None,
            500,
            {"error": "Internal server error"},
            _error("Unexpected error in use case handler", {"status": 500, "error_type": "unrecognized"}),
            id="unrecognized class whose name carries the marker",
        ),
        pytest.param(
            '{"count": "hostile-shape:' + _MARK + '"}',
            None,
            400,
            {"error": "Invalid request body"},
            _warning("Invalid request body", {"status": 400, "error_type": "TypeError"}),
            id="subclass of a recognized class whose name carries the marker",
        ),
    ],
)
def test_rejected_body_leaves_no_request_content_in_the_log(
    body: str,
    limit: int | None,
    status: int,
    response: dict[str, object],
    record: tuple[str, str, dict[str, object]],
) -> None:
    _expect_no_leak(body, status, response, record, limit)


# error_type is a constant for each class the handler recognizes.
_INVALID_UTF8 = b'{"count": "' + _MARK.encode() + b'\xff"}'


@pytest.mark.parametrize(
    ("body", "limit", "record"),
    [
        pytest.param(
            '{"token": "' + _MARK + '"}',
            None,
            _warning("Invalid request body", {"status": 400, "error_type": "KeyError"}),
            id="KeyError",
        ),
        pytest.param(
            '{"count": ["' + _MARK + '"]}',
            None,
            _warning("Invalid request body", {"status": 400, "error_type": "TypeError"}),
            id="TypeError",
        ),
        pytest.param(
            _INVALID_UTF8,
            None,
            _warning("Invalid JSON in request body", {"status": 400, "error_type": "UnicodeDecodeError"}),
            id="UnicodeDecodeError",
        ),
        pytest.param(
            _INVALID_UTF8,
            1024,
            _warning("Invalid JSON in request body", {"status": 400, "error_type": "UnicodeDecodeError"}),
            id="UnicodeDecodeError under a body limit",
        ),
    ],
)
def test_error_type_names_the_recognized_class(
    body: str | bytes, limit: int | None, record: tuple[str, str, dict[str, object]]
) -> None:
    _expect_no_leak(body, 400, {"error": record[1]}, record, limit)


def test_use_case_exception_whose_response_cannot_be_serialized_fails_as_before() -> None:
    """The sanitized log must not move the catch boundaries: when the error response itself cannot
    be serialized, the request fails exactly as it did before, outside the handler's catch."""
    logger = _SpyLogger()
    resp = _post(_client(logger), '{"count": "unserializable:' + _MARK + '"}')

    # Starlette's own server-error middleware answers.
    assert resp.status_code == 500
    assert resp.headers["content-type"].startswith("text/plain")
    assert resp.text == "Internal Server Error"
    assert logger.calls == [_warning("UseCaseException", {"status": 400, "error_type": "UseCaseException"})]
    assert _MARK_PREFIX not in repr(logger.calls)
